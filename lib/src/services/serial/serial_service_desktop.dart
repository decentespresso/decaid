import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/scan_filter.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/impl/decent_scale/scale_serial.dart';
import 'package:reaprime/src/models/device/impl/sensor/bengle_debug_port.dart';
import 'package:reaprime/src/models/device/impl/sensor/debug_port.dart';
import 'package:reaprime/src/models/device/impl/sensor/sensor_basket.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/remembered_device.dart';

import 'mmr_codec.dart';
import 'serial_read_session.dart';
import 'serial_reconcile.dart';
import 'serial_writer.dart';
import 'usb_ids.dart';
import 'utils.dart';

import 'package:rxdart/subjects.dart';

// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';

enum _BengleRole { unknown, machine, tap, auxiliary }

const _ffiLoadDiagnostic = 'Failed to load dynamic library';
const _ffiLookupDiagnostic = 'Failed to lookup symbol';
const _ffiResolveDiagnostic = "Couldn't resolve native function";
final _libSerialPortSymbol = RegExp(r'\bsp_[a-z0-9_]+');

bool _isPermanentNativeSerialFailure(Object error) {
  if (error is! ArgumentError) return false;
  final message = error.message;
  if (message is! String) return false;
  final namesSerialLibrary = message.toLowerCase().contains('serialport');
  if (message.contains(_ffiLoadDiagnostic)) return namesSerialLibrary;
  if (message.contains(_ffiLookupDiagnostic) ||
      message.contains(_ffiResolveDiagnostic)) {
    return namesSerialLibrary || _libSerialPortSymbol.hasMatch(message);
  }
  return false;
}

class SerialServiceDesktop implements DeviceDiscoveryService {
  final _log = Logger("Serial service");

  List<Device> _devices = [];

  final Map<String, String> _portPathToDeviceId = {};

  final Map<String, _DesktopSerialPort> _portPathToTransport = {};

  final Map<String, Device> _portPathToDevice = {};

  final Map<String, SerialPortMetadata> _portPathToMetadata = {};

  Set<String> _lastEmittedIds = {};

  final Set<String> _selfDisconnectedPaths = {};
  final Set<String> _roleRevokedPaths = {};

  final Set<String> _hdsPaths = {};

  final Set<String> _nonDecentPorts = {};
  int _livenessTick = 0;
  static const int _livenessEveryNReconciles = 3;

  bool _forceEmitOnNextScan = false;

  bool _isScanning = false;
  Future<void>? _currentScan;
  bool _discoveryUnavailable = false;

  bool get discoveryAvailable => !_discoveryUnavailable;

  final Duration _reconcileInterval;
  Timer? _reconcileTimer;

  final Future<List<String>> Function() _listPorts;
  final SerialPort Function(String) _createPort;
  final Future<bool> Function(int) _closePort;
  final bool _guardNativeSerialFailures;

  SerialServiceDesktop({
    this._reconcileInterval = const Duration(seconds: 8),
    this._listPorts = _nativePorts,
    this._createPort = SerialPort.new,
    this._closePort = _DesktopSerialPort._closeNativePort,
    bool? guardNativeSerialFailures,
  }) : _guardNativeSerialFailures =
           guardNativeSerialFailures ?? Platform.isMacOS;

  static Future<List<String>> _nativePorts() => SerialPort.availablePorts;

  final BehaviorSubject<List<Device>> _machineSubject = BehaviorSubject.seeded(
    <Device>[],
  );
  @override
  Stream<List<Device>> get devices => _machineSubject.stream;

  @override
  Future<void> initialize() async {
    if (_discoveryUnavailable) {
      _log.info("Serial discovery unavailable; not initializing");
      return;
    }
    final List<String> list;
    try {
      list = await _listPorts();
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'initialization')) return;
      rethrow;
    }
    _log.info("Initializing");
    _log.info("found ports: $list");
    _startReconcileTimer();
  }

  void _startReconcileTimer() {
    if (_discoveryUnavailable) return;
    _reconcileTimer ??= Timer.periodic(_reconcileInterval, (_) {
      if (!_guardNativeSerialFailures) {
        unawaited(_runScan());
        return;
      }
      unawaited(_periodicScan());
    });
  }

  Future<void> _periodicScan() async {
    try {
      await _runScan();
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'periodic scan')) return;
      _log.severe("Periodic serial scan failed", e, st);
    }
  }

  bool _disableOnNativeFailure(
    Object error,
    StackTrace stackTrace,
    String source,
  ) {
    if (!_guardNativeSerialFailures) return false;
    if (!_isPermanentNativeSerialFailure(error)) return false;
    if (_discoveryUnavailable) return true;
    _discoveryUnavailable = true;
    _reconcileTimer?.cancel();
    _reconcileTimer = null;
    _log.severe(
      "Serial discovery unavailable for this process ($source): "
      "native serial dependency failed to load or resolve",
      error,
      stackTrace,
    );
    return true;
  }

  Future<void> dispose() async {
    _reconcileTimer?.cancel();
    _reconcileTimer = null;
    for (final path in _portPathToTransport.keys.toList()) {
      try {
        await _disposeTransport(path);
      } catch (e, st) {
        _log.warning("dispose failed for $path", e, st);
      }
    }
    _portPathToDevice.clear();
    _portPathToDeviceId.clear();
    _portPathToMetadata.clear();
    _selfDisconnectedPaths.clear();
    _roleRevokedPaths.clear();
    _hdsPaths.clear();
    _nonDecentPorts.clear();
    if (!_machineSubject.isClosed) await _machineSubject.close();
    if (_portPathToTransport.isNotEmpty) {
      throw StateError('Serial transports still await disposal');
    }
  }

  @override
  void stopScan() {}

  @visibleForTesting
  SerialTransport? transportForPath(String path) => _portPathToTransport[path];

  @visibleForTesting
  bool nonDecentPortForTesting(String path) => _nonDecentPorts.contains(path);

  @visibleForTesting
  Future<void> reconcileForTesting() => _runScan(forceEmit: false);

  @override
  Future<Device?> tryQuickConnect(RememberedDevice remembered) async {
    final impl = remembered.implementation;
    final tt = remembered.transportType;
    if (impl == null || tt == null || tt != TransportType.serial) {
      return null;
    }

    if (_discoveryUnavailable) return null;
    final Set<String> ports;
    try {
      ports = (await _listPorts()).toSet();
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'quick connect')) return null;
      rethrow;
    }
    final metadata = _readPortsMetadata(ports, 'quick connect');
    if (metadata == null) return null;
    final candidates = dedupeSerialCandidates(metadata);
    for (final candidate in candidates) {
      if (serialCandidateShouldSkipKnownAuxiliary(candidate, metadata)) {
        _log.warning(
          'Skipping known auxiliary alias ${candidate.path} with missing '
          'product metadata',
        );
        continue;
      }
      final hasConflictingAlias = metadata.any(
        (other) =>
            other.path != candidate.path &&
            other.acceptedIds.contains(remembered.id) &&
            serialCandidatesConflict(candidate, other),
      );
      if (!candidate.acceptedIds.contains(remembered.id) ||
          (hasConflictingAlias &&
              !serialLegacyIdMatchesOwnPath(remembered.id, candidate.path))) {
        continue;
      }

      _log.info(
        'Quick-connect: found port ${candidate.path} for ${remembered.id}',
      );
      if (_portPathToTransport.containsKey(candidate.path)) {
        _log.warning(
          'Quick-connect: retained transport already owns ${candidate.path}',
        );
        continue;
      }
      Device? device;
      try {
        device = await _detectDevice(candidate);
      } catch (e, st) {
        if (_disableOnNativeFailure(e, st, 'quick connect')) return null;
        _log.warning(
          'Quick-connect: _detectDevice failed for ${candidate.path}',
          e,
          st,
        );
        continue;
      }
      final detectedTransport = _portPathToTransport[candidate.path];
      if (device == null || device.implementation != impl) {
        _log.info(
          'Quick-connect: device mismatch on ${candidate.path}'
          ' (expected $impl, got ${device?.implementation})',
        );
        try {
          await device?.disconnect();
        } catch (_) {}
        if (detectedTransport != null) {
          try {
            await _disposeTransport(candidate.path, detectedTransport);
            if (!_portPathToTransport.containsKey(candidate.path) &&
                _portPathToMetadata[candidate.path]?.canonicalId ==
                    detectedTransport.id) {
              _portPathToMetadata.remove(candidate.path);
              _portPathToDeviceId.remove(candidate.path);
            }
          } catch (e, st) {
            _log.warning(
              'Quick-connect disposal failed for ${candidate.path}',
              e,
              st,
            );
          }
        }
        continue;
      }
      final connectedDevice = device;
      try {
        await connectedDevice.onConnect().timeout(const Duration(seconds: 10));
        if (detectedTransport == null ||
            !identical(
              _portPathToTransport[candidate.path],
              detectedTransport,
            ) ||
            detectedTransport._machineAdmissionRevoked) {
          throw StateError('Serial machine admission revoked');
        }
        _roleRevokedPaths.remove(candidate.path);
        _portPathToDevice[candidate.path] = connectedDevice;
        _portPathToDeviceId[candidate.path] = connectedDevice.deviceId;
        late final StreamSubscription<ConnectionState> stateSub;
        stateSub = connectedDevice.connectionState.listen((state) {
          if (state == ConnectionState.disconnected) {
            unawaited(
              _handleQuickConnectedDisconnect(
                candidate.path,
                connectedDevice,
                stateSub,
              ),
            );
          }
        });
        _devices = _inventoryDevices();
        _lastEmittedIds = _devices.map((d) => d.deviceId).toSet();
        _machineSubject.add(_devices);
        _log.info('Quick-connect succeeded for ${remembered.id}');
        return connectedDevice;
      } catch (e, st) {
        final nativeFailure = _isGuardedPermanentNativeSerialFailure(e);
        if (!nativeFailure) {
          _log.warning(
            'Quick-connect: onConnect failed for ${candidate.path}',
            e,
            st,
          );
        }
        try {
          await device.disconnect();
        } catch (_) {}
        if (detectedTransport != null) {
          try {
            await _disposeTransport(candidate.path, detectedTransport);
            if (!_portPathToTransport.containsKey(candidate.path) &&
                _portPathToMetadata[candidate.path]?.canonicalId ==
                    detectedTransport.id) {
              _portPathToMetadata.remove(candidate.path);
              if (_portPathToDeviceId[candidate.path] ==
                  connectedDevice.deviceId) {
                _portPathToDeviceId.remove(candidate.path);
              }
            }
          } catch (e, st) {
            _log.warning(
              'Quick-connect disposal failed for ${candidate.path}',
              e,
              st,
            );
          }
        }
        if (nativeFailure) {
          _disableOnNativeFailure(e, st, 'quick connect');
          return null;
        }
      }
    }
    return null;
  }

  @override
  Future<void> scanForDevices({ScanFilter? filter}) =>
      _runScan(forceEmit: true);

  Future<void> _runScan({bool forceEmit = false}) async {
    if (forceEmit) _forceEmitOnNextScan = true;
    if (_isScanning) {
      await _currentScan;
      return;
    }
    _isScanning = true;
    _currentScan = _performScanWithNativeFailureContainment();
    try {
      await _currentScan;
    } finally {
      _isScanning = false;
      _currentScan = null;
    }
  }

  Future<void> _performScanWithNativeFailureContainment() async {
    try {
      await _performScan();
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'scan')) {
        _publishUnavailableInventory();
        return;
      }
      rethrow;
    }
  }

  Future<void> _performScan() async {
    if (_discoveryUnavailable) {
      if (_forceEmitOnNextScan) _publishUnavailableInventory();
      return;
    }
    final explicitScan = _forceEmitOnNextScan;
    if (explicitScan) _selfDisconnectedPaths.clear();

    await _retryOrphanedDisposals();
    if (_abortUnavailableScan()) return;
    final Set<String> ports;
    try {
      ports = (await _listPorts()).toSet();
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'scan')) {
        _publishUnavailableInventory();
        return;
      }
      rethrow;
    }
    _log.fine("Found ports: $ports");
    if (_abortUnavailableScan()) return;

    _nonDecentPorts.removeWhere((p) => !ports.contains(p));

    final tracked = <TrackedPortSnapshot>[];
    for (final path in _portPathToDevice.keys.toList()) {
      final device = _portPathToDevice[path]!;
      tracked.add(
        TrackedPortSnapshot(
          path: path,
          isHdsSerial: device is HDSSerial,
          present: ports.contains(path),
          state: await device.connectionState.first,
        ),
      );
    }
    if (_abortUnavailableScan()) return;

    final plan = planSerialReconcile(
      explicitScan: explicitScan,
      livenessTick: explicitScan ? _livenessTick : ++_livenessTick,
      livenessEveryN: _livenessEveryNReconciles,
      tracked: tracked,
      hdsPaths: _hdsPaths,
    );

    for (final path in plan.release) {
      await _dropAndDispose(path, reap: false);
      if (_abortUnavailableScan()) return;
    }
    for (final path in plan.reap) {
      _log.warning(
        "Reaping $path (reason="
        "${ports.contains(path) ? 'device disconnected' : 'port vanished'})"
        " — disposing",
      );
      await _dropAndDispose(path, reap: true);
      if (_abortUnavailableScan()) return;
    }
    _selfDisconnectedPaths.removeAll(plan.suppressRemove);
    _selfDisconnectedPaths.addAll(plan.suppressAdd);
    _hdsPaths.removeAll(plan.hdsForget);

    final portMetadata = _readPortsMetadata(ports, 'scan');
    if (portMetadata == null) {
      _publishUnavailableInventory();
      return;
    }
    final metadataByPath = <String, SerialPortMetadata>{
      for (final metadata in portMetadata) metadata.path: metadata,
    };

    for (final path in <String>{..._portPathToTransport.keys}) {
      final candidate = metadataByPath[path];
      if (candidate == null) continue;
      await _reconcileTrackedRole(path, candidate, metadataByPath.values);
      if (_abortUnavailableScan()) return;
    }

    final trackedStableIds = _portPathToDevice.values
        .map((d) => d.deviceId)
        .toSet();
    final trackedIdentities = trackedSerialIdentities(
      trackedIds: trackedStableIds,
      trackedPaths: _portPathToDevice.keys,
    );

    for (final metadata in metadataByPath.values) {
      if (_roleRevokedPaths.contains(metadata.path)) {
        _selfDisconnectedPaths.remove(metadata.path);
      }
    }
    final metadataForCanonicalSelection = metadataByPath.values.where((
      metadata,
    ) {
      final path = metadata.path;
      if (_selfDisconnectedPaths.contains(path) ||
          _nonDecentPorts.contains(path)) {
        return false;
      }
      if (serialPortMatchesCandidate(
        name: metadata.name,
        transport: metadata.transport,
        productName: metadata.productName,
      )) {
        return true;
      }
      return _portPathToDevice.containsKey(path) &&
          (_portPathToMetadata[path]?.productName == 'Bengle' ||
              metadata.productName == 'Bengle');
    }).toList();
    final allCandidates = dedupeSerialCandidates(metadataForCanonicalSelection);
    for (final candidate in allCandidates) {
      if (_portPathToDevice.containsKey(candidate.path)) {
        _refreshTrackedMetadata(candidate);
      }
    }
    final candidates = allCandidates.where((metadata) {
      final path = metadata.path;
      if (_portPathToDevice.containsKey(path)) return false;
      if (_selfDisconnectedPaths.contains(path)) return false;
      if (_nonDecentPorts.contains(path)) return false;
      if (serialCandidateShouldSkipKnownAuxiliary(
        metadata,
        metadataByPath.values,
      )) {
        _log.warning(
          'Skipping known auxiliary alias $path with missing product metadata',
        );
        return false;
      }
      final replacement = _replacementOwnerFor(metadata);
      if (replacement != null) return true;
      if (metadata.acceptedIds.any(trackedIdentities.contains) &&
          !_conflictsWithTracked(metadata)) {
        return false;
      }
      return serialPortMatchesCandidate(
        name: metadata.name,
        transport: metadata.transport,
        productName: metadata.productName,
      );
    }).toList();

    final candidatesToDetect = <SerialPortMetadata>[];
    for (final candidate in candidates) {
      final ownerPath = _replacementOwnerFor(candidate);
      if (ownerPath == null) {
        candidatesToDetect.add(candidate);
        continue;
      }
      if (await _replaceIdleTransport(ownerPath)) {
        candidatesToDetect.add(candidate);
      }
      if (_abortUnavailableScan()) return;
    }

    if (candidates.isNotEmpty) {
      _log.info(
        "Probing ${candidates.length} USB serial ports: "
        "${candidates.map((candidate) => candidate.path).toList()}",
      );
    }

    final detectedDevices = await Future.wait(
      candidatesToDetect.map((candidate) async {
        if (_discoveryUnavailable) return null;
        try {
          return await _detectDevice(candidate);
        } catch (e, st) {
          if (_disableOnNativeFailure(e, st, 'scan')) return null;
          _log.warning("Error detecting device on ${candidate.path}", e, st);
          return null;
        }
      }),
    );
    for (var i = 0; i < candidatesToDetect.length; i++) {
      final device = detectedDevices[i];
      if (device != null) {
        _roleRevokedPaths.remove(candidatesToDetect[i].path);
        _portPathToDevice[candidatesToDetect[i].path] = device;
        _portPathToMetadata[candidatesToDetect[i].path] = candidatesToDetect[i];
      }
    }

    if (plan.livenessPass) {
      _selfDisconnectedPaths.addAll(
        hdsResuppressionPaths(
          hdsPaths: _hdsPaths,
          presentPorts: ports,
          trackedPaths: _portPathToDevice.keys.toSet(),
        ),
      );
    }

    _publishInventory();
  }

  bool _abortUnavailableScan() {
    if (!_discoveryUnavailable) return false;
    _publishUnavailableInventory();
    return true;
  }

  void _publishUnavailableInventory() {
    if (_portPathToDevice.isEmpty && _lastEmittedIds.isEmpty) {
      _forceEmitOnNextScan = false;
      return;
    }
    _publishInventory();
  }

  void _publishInventory() {
    final previousDevices = Set<Device>.identity()..addAll(_devices);
    _devices = _inventoryDevices();
    final ids = _devices.map((d) => d.deviceId).toSet();
    final instancesChanged =
        previousDevices.length != _devices.length ||
        _devices.any((device) => !previousDevices.contains(device));
    if (instancesChanged ||
        _forceEmitOnNextScan ||
        serialDevicesChanged(ids, _lastEmittedIds)) {
      _forceEmitOnNextScan = false;
      _lastEmittedIds = ids;
      _machineSubject.add(_devices);
      _log.info("Devices: $_devices");
    }
  }

  Future<void> _handleQuickConnectedDisconnect(
    String path,
    Device owner,
    StreamSubscription<ConnectionState> sub,
  ) async {
    try {
      if (!identical(_portPathToDevice[path], owner)) {
        await sub.cancel();
        return;
      }
      await sub.cancel();
      if (!identical(_portPathToDevice[path], owner)) return;
      await _dropAndDispose(path, reap: false, owner: owner);

      _devices = _inventoryDevices();
      _lastEmittedIds = _devices.map((d) => d.deviceId).toSet();
      if (!_machineSubject.isClosed) {
        _machineSubject.add(List.unmodifiable(_devices));
      }
    } catch (e, st) {
      _log.warning('Quick-connect disconnect cleanup failed for $path', e, st);
    }
  }

  Future<bool> _replaceIdleTransport(String path) async {
    final transport = _portPathToTransport[path];
    if (transport == null || !transport._reserveDisposeIfIdle()) {
      _log.warning('Deferring replacement for $path while transport is active');
      return false;
    }
    try {
      await _disposeTransport(path, transport);
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'replacement disposal')) return false;
      _log.warning('Replacement disposal failed for $path', e, st);
      return false;
    }
    if (_portPathToTransport.containsKey(path)) return false;
    _portPathToDevice.remove(path);
    _portPathToDeviceId.remove(path);
    _portPathToMetadata.remove(path);
    return true;
  }

  Future<bool> _dropAndDispose(
    String path, {
    required bool reap,
    Device? owner,
  }) async {
    if (owner != null && !identical(_portPathToDevice[path], owner)) {
      return false;
    }
    final transport = _portPathToTransport[path];
    final device = _portPathToDevice[path];
    final deviceId = _portPathToDeviceId[path];
    final metadata = _portPathToMetadata[path];
    if (identical(_portPathToDevice[path], device)) {
      _portPathToDevice.remove(path);
    }
    if (_portPathToDeviceId[path] == deviceId) {
      _portPathToDeviceId.remove(path);
    }
    if (identical(_portPathToMetadata[path], metadata)) {
      _portPathToMetadata.remove(path);
    }
    try {
      await _disposeTransport(path, transport);
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'reconciliation disposal')) {
        return false;
      }
      if (reap) {
        _log.warning("dispose failed for $path", e, st);
      } else {
        _log.fine("liveness release: dispose failed for $path", e, st);
      }
      return false;
    }
    return true;
  }

  Future<void> _retryOrphanedDisposals() async {
    for (final entry in _portPathToTransport.entries.toList()) {
      if (!entry.value._disposed) continue;
      try {
        await _disposeTransport(entry.key, entry.value);
        if (_portPathToTransport[entry.key] == null) {
          _portPathToDevice.remove(entry.key);
          _portPathToDeviceId.remove(entry.key);
          _portPathToMetadata.remove(entry.key);
        }
      } catch (e, st) {
        if (_disableOnNativeFailure(e, st, 'orphan disposal retry')) return;
        _log.warning('Disposal retry failed for ${entry.key}', e, st);
      }
    }
  }

  Future<void> _disposeTransport(
    String path, [
    _DesktopSerialPort? owner,
  ]) async {
    final transport = owner ?? _portPathToTransport[path];
    if (transport == null) return;
    await transport.dispose();
    if (identical(_portPathToTransport[path], transport)) {
      _portPathToTransport.remove(path);
    }
  }

  List<Device> _inventoryDevices() => [
    for (final entry in _portPathToDevice.entries)
      if (!(_portPathToTransport[entry.key]?._machineAdmissionRevoked ??
              false) &&
          !(_discoveryUnavailable &&
              (_portPathToTransport[entry.key]?._disposed ?? false)))
        entry.value,
  ];

  Future<void> _reconcileTrackedRole(
    String path,
    SerialPortMetadata candidate,
    Iterable<SerialPortMetadata> allCandidates,
  ) async {
    final existingMetadata = _portPathToMetadata[path];
    if (existingMetadata == null) return;
    final existingRole = _trackedRole(existingMetadata);
    final currentRole = _effectiveBengleRole(candidate, allCandidates);
    final revoked =
        _portPathToTransport[path]?._machineAdmissionRevoked ?? false;
    if (!revoked &&
        (currentRole == _BengleRole.unknown || existingRole == currentRole)) {
      _refreshTrackedMetadata(candidate);
      return;
    }

    final transport = _portPathToTransport[path];
    if (transport == null) {
      _refreshTrackedMetadata(candidate);
      return;
    }
    transport._revokeMachineAdmission();
    _roleRevokedPaths.add(path);
    if (!transport._reserveDisposeIfIdle()) {
      _log.warning(
        'Deferring role reconciliation for $path while transport is active',
      );
      return;
    }
    try {
      await _disposeTransport(path, transport);
    } catch (e, st) {
      if (_disableOnNativeFailure(e, st, 'role reconciliation')) return;
      _log.warning('Role reconciliation disposal failed for $path', e, st);
      return;
    }
    if (_portPathToTransport.containsKey(path)) return;
    _portPathToDevice.remove(path);
    _portPathToDeviceId.remove(path);
    _portPathToMetadata.remove(path);
  }

  _BengleRole _effectiveBengleRole(
    SerialPortMetadata candidate,
    Iterable<SerialPortMetadata> allCandidates,
  ) {
    final mergedCandidate = mergeCompatibleSerialMetadata(
      candidate,
      allCandidates,
      allowUnrelatedProducts: false,
    );
    if (serialCandidateShouldSkipKnownAuxiliary(
      mergedCandidate,
      allCandidates,
    )) {
      return _BengleRole.auxiliary;
    }
    return _bengleRole(mergedCandidate);
  }

  _BengleRole _trackedRole(SerialPortMetadata metadata) {
    final role = _bengleRole(metadata);
    return role == _BengleRole.unknown ? _BengleRole.machine : role;
  }

  _BengleRole _bengleRole(SerialPortMetadata metadata) {
    if (metadata.productName != 'Bengle') return _BengleRole.unknown;
    final interfaceNumber = metadata.interfaceNumber;
    if (interfaceNumber == 0) return _BengleRole.machine;
    if (interfaceNumber == null || interfaceNumber < 0) {
      return _BengleRole.unknown;
    }
    if (isBengleEbusTap(
      vid: metadata.vid,
      pid: metadata.pid,
      interfaceNumber: interfaceNumber,
      productName: metadata.productName,
    )) {
      return _BengleRole.tap;
    }
    return _BengleRole.auxiliary;
  }

  void _refreshTrackedMetadata(SerialPortMetadata candidate) {
    final path = candidate.path;
    final existingMetadata = _portPathToMetadata[path];
    final existingDeviceId = _portPathToDeviceId[path];
    if (existingMetadata == null || existingDeviceId == null) return;
    if (candidate.canonicalId != existingDeviceId) return;
    _portPathToMetadata[path] = candidate;
  }

  String? _replacementOwnerFor(SerialPortMetadata candidate) {
    for (final entry in _portPathToMetadata.entries) {
      if (entry.value.canonicalId == candidate.canonicalId &&
          serialCandidateShouldReplace(entry.value, candidate)) {
        return entry.key;
      }
    }
    return null;
  }

  bool _conflictsWithTracked(SerialPortMetadata candidate) {
    for (final entry in _portPathToMetadata.entries) {
      if (serialCandidatesConflict(entry.value, candidate)) return true;
    }
    return false;
  }

  bool _isGuardedPermanentNativeSerialFailure(Object error) =>
      _guardNativeSerialFailures && _isPermanentNativeSerialFailure(error);

  T? _readPortField<T>(T? Function() read) {
    try {
      return read();
    } catch (e, st) {
      if (!_isGuardedPermanentNativeSerialFailure(e)) return null;
      Error.throwWithStackTrace(e, st);
    }
  }

  List<SerialPortMetadata>? _readPortsMetadata(
    Set<String> ports,
    String source,
  ) {
    final metadata = <SerialPortMetadata>[];
    for (final path in ports) {
      try {
        metadata.add(_readPortMetadataFor(path));
      } catch (e, st) {
        if (_disableOnNativeFailure(e, st, source)) return null;
        rethrow;
      }
    }
    return metadata;
  }

  SerialPortMetadata _readPortMetadataFor(String path) {
    final port = _createPort(path);
    late final SerialPortMetadata metadata;
    try {
      metadata = _readPortMetadata(path, port);
    } catch (e, st) {
      final preserve = _isGuardedPermanentNativeSerialFailure(e);
      try {
        port.dispose();
      } catch (_) {
        if (!preserve) rethrow;
      }
      if (!preserve) rethrow;
      Error.throwWithStackTrace(e, st);
    }
    port.dispose();
    return metadata;
  }

  SerialPortMetadata _readPortMetadata(String path, SerialPort port) {
    return SerialPortMetadata(
      path: path,
      name: _readPortField<String>(() => port.name) ?? path,
      transport:
          _readPortField<String>(() => port.transport.toTransport()) ??
          'Unknown',
      productName: _readPortField<String>(() => port.productName),
      vid: _readPortField<int>(() => port.vendorId),
      pid: _readPortField<int>(() => port.productId),
      serial: _readPortField<String>(() => port.serialNumber),
      interfaceNumber: _readPortField<int>(() => port.interfaceNumber),
    );
  }

  _DesktopSerialPort _registerTransport(
    SerialPort port,
    SerialPortMetadata candidate, {
    bool dtrOn = false,
    bool decodeUtf8Text = true,
  }) {
    try {
      final transport = _DesktopSerialPort(
        port: port,
        closePort: _closePort,
        canonicalId: candidate.canonicalId,
        dtrOn: dtrOn,
        decodeUtf8Text: decodeUtf8Text,
        preserveFailureThroughCleanup: _isGuardedPermanentNativeSerialFailure,
      );
      _portPathToTransport[candidate.path] = transport;
      _portPathToMetadata[candidate.path] = candidate;
      return transport;
    } catch (_) {
      try {
        port.dispose();
      } catch (_) {}
      rethrow;
    }
  }

  Future<Device?> _detectDevice(SerialPortMetadata candidate) async {
    final id = candidate.path;
    _log.info(
      "detecting: ${candidate.name} ; ${candidate.productName} ; ${candidate.transport}",
    );
    if (candidate.transport == "Bluetooth") return null;
    final existingTransport = _portPathToTransport[id];
    if (existingTransport != null) return null;

    final vid = candidate.vid;
    final pid = candidate.pid;
    final interfaceNumber = candidate.interfaceNumber;
    final productName = candidate.productName;
    if (isBengleEbusTap(
      vid: vid,
      pid: pid,
      interfaceNumber: interfaceNumber,
      productName: productName,
    )) {
      _log.info(
        "Bengle EBus tap on interface $interfaceNumber ($id)"
        " — no protocol probe",
      );
      final port = _createPort(candidate.path);
      final transport = _registerTransport(
        port,
        candidate,
        dtrOn: true,
        decodeUtf8Text: false,
      );
      final device = BengleDebugPort(transport: transport);
      _portPathToDeviceId[candidate.path] = device.deviceId;
      return device;
    }

    if (productName == "Bengle" &&
        interfaceNumber != null &&
        interfaceNumber > 0) {
      if (interfaceNumber == 4) {
        _log.warning(
          "Ignoring Bengle Microprint interface 4 ($id)"
          " — metadata identifies a debug endpoint",
        );
      } else {
        _log.warning(
          "Ignoring Bengle auxiliary interface $interfaceNumber ($id)"
          " — metadata identifies a non-machine endpoint",
        );
      }
      return null;
    }
    if (productName == "Bengle" &&
        (interfaceNumber == null || interfaceNumber < 0)) {
      _log.warning(
        "Bengle interface metadata is ambiguous for $id"
        " (interface=$interfaceNumber); using the legacy machine fallback",
      );
    }

    final port = _createPort(candidate.path);
    final transport = _registerTransport(port, candidate);
    if (productName == "DE1") {
      final device = UnifiedDe1(transport: transport);
      _portPathToDeviceId[candidate.path] = device.deviceId;
      return device;
    }

    if (productName == "Bengle") {
      final device = Bengle(transport: transport);
      _portPathToDeviceId[candidate.path] = device.deviceId;
      return device;
    }

    if (productName == "Half Decent Scale") {
      final device = HDSSerial(transport: transport);
      _portPathToDeviceId[candidate.path] = device.deviceId;
      _hdsPaths.add(candidate.path);
      return device;
    }

    final usbModel = matchUsbDevice(usbDeviceTable, vid: vid, pid: pid);
    if (usbModel != null) {
      final device = UnifiedDe1(transport: transport);
      _portPathToDeviceId[candidate.path] = device.deviceId;
      return device;
    }

    final rawData = <Uint8List>[];
    const readDuration = Duration(milliseconds: 1800);
    _log.fine("Inspecting: ${candidate.name}, ${candidate.productName}");

    try {
      await transport.connect().timeout(Duration(milliseconds: 300));

      final subscription = transport.rawStream.listen(rawData.add);

      await subscription.asFuture<void>().timeout(
        readDuration,
        onTimeout: () async {
          await subscription.cancel();
        },
      );

      final combined = rawData.expand((e) => e).toList();
      List<String> strings = [];
      try {
        strings = decodeSerialDiscoveryText(rawData);
      } catch (e) {
        _log.warning("failed to decode:", e);
      }
      _log.info(
        "Collected serial data: ${combined.map((e) => e.toRadixString(16).padLeft(2, '0'))}",
      );
      _log.info("parsed into strings: $strings");
      if (combined.isEmpty && strings.isEmpty) {
        throw ('no data collected');
      }
      if (strings.any((s) => s.startsWith('R '))) {
        final device = DebugPort(transport: transport);
        _portPathToDeviceId[candidate.path] = device.deviceId;
        return device;
      } else if (isDecentScale(strings, rawData)) {
        _log.info(
          "Detected: Decent Scale — releasing port until user connects",
        );
        final device = HDSSerial(transport: transport);
        _portPathToDeviceId[candidate.path] = device.deviceId;
        _hdsPaths.add(candidate.path);
        await transport.disconnect();
        return device;
      } else if (isSensorBasket(strings)) {
        _log.info("Detected: Sensor Basket");
        final device = SensorBasket(transport: transport);
        _portPathToDeviceId[candidate.path] = device.deviceId;
        return device;
      } else {
        final messages = <String>[];
        final stateSubscription = transport.readStream.listen(messages.add);

        await transport.writeCommand('<+M>');
        await transport.writeCommand('<+E>');

        final req = buildMmrReadRequest(address: 0x0080000C, length: 0);
        final reqHex = req
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        try {
          await transport.writeCommand('<E>$reqHex');
        } catch (e) {
          _log.fine('MMR read request failed during probe', e);
        }

        try {
          await stateSubscription.asFuture<void>().timeout(
            readDuration,
            onTimeout: () async {
              await stateSubscription.cancel();
            },
          );
        } finally {
          await transport.writeCommand('<-M>');
          await transport.writeCommand('<-E>');
        }

        if (isDE1(messages.join().split('\n'), combined)) {
          int? v13Model;
          for (final line in messages.join().split('\n')) {
            final v = decodeMmrInt32Response(
              line.trim(),
              expectedAddr: (0x80, 0x00, 0x0C),
            );
            if (v != null) {
              v13Model = v;
              break;
            }
          }

          final isBengle = v13Model != null && isBengleModelValue(v13Model);
          _log.info(
            "Detected: ${isBengle ? 'Bengle' : 'DE1'} (v13Model=$v13Model)",
          );
          final device = isBengle
              ? Bengle(transport: transport)
              : UnifiedDe1(transport: transport);
          _portPathToDeviceId[candidate.path] = device.deviceId;
          return device;
        }
      }

      _log.warning("Unknown device on port $id");
      _nonDecentPorts.add(candidate.path);
    } catch (e, st) {
      if (_isGuardedPermanentNativeSerialFailure(e)) {
        await _releaseDetectedTransport(
          candidate.path,
          transport,
          preserveFailure: true,
        );
        Error.throwWithStackTrace(e, st);
      }
      _log.warning("Port $id is probably not a device we want", e, st);
      _nonDecentPorts.add(candidate.path);
    }
    await _releaseDetectedTransport(candidate.path, transport);
    return null;
  }

  Future<void> _releaseDetectedTransport(
    String path,
    _DesktopSerialPort transport, {
    bool preserveFailure = false,
  }) async {
    try {
      await _disposeTransport(path, transport);
    } catch (e, st) {
      if (!preserveFailure) rethrow;
      _log.warning(
        'Releasing $path after a native serial failure failed',
        e,
        st,
      );
    }
    if (!_portPathToTransport.containsKey(path) &&
        _portPathToMetadata[path]?.canonicalId == transport.id) {
      _portPathToMetadata.remove(path);
      _portPathToDeviceId.remove(path);
    }
  }
}

@visibleForTesting
SerialTransport createDesktopSerialPortForTest(
  SerialPort port, {
  Future<bool> Function(int) closePort = _DesktopSerialPort._closeNativePort,
  SerialWriter Function(SerialPort)? writerFactory,
  SerialPortReader Function(SerialPort)? readerFactory,
  SerialPortConfig Function()? configFactory,
}) => _DesktopSerialPort(
  port: port,
  canonicalId: 'test-serial',
  closePort: closePort,
  writerFactory: writerFactory,
  readerFactory: readerFactory,
  configFactory: configFactory,
);

class _DesktopSerialPort implements SerialTransport, GuardedSerialTransport {
  final SerialPort _port;
  final Future<bool> Function(int) _closePort;
  final SerialWriter Function(SerialPort) _writerFactory;
  final SerialPortReader Function(SerialPort) _readerFactory;
  final SerialPortConfig Function() _configFactory;
  final bool _dtrOn;
  final bool _decodeUtf8Text;
  final bool Function(Object error)? _preserveFailureThroughCleanup;
  bool _machineAdmissionRevoked = false;
  late Logger _log;
  final BehaviorSubject<ConnectionState> _open = BehaviorSubject.seeded(
    ConnectionState.discovered,
  );

  @override
  Stream<ConnectionState> get connectionState => _open.asBroadcastStream();

  final String _id;
  late final String _cachedName = _safePortName() ?? "Unknown port";

  _DesktopSerialPort({
    required this._port,
    this._closePort = _closeNativePort,
    SerialWriter Function(SerialPort)? writerFactory,
    SerialPortReader Function(SerialPort)? readerFactory,
    SerialPortConfig Function()? configFactory,
    required String canonicalId,
    this._dtrOn = false,
    this._decodeUtf8Text = true,
    this._preserveFailureThroughCleanup,
  }) : _writerFactory = writerFactory ?? _defaultWriterFactory,
       _readerFactory = readerFactory ?? _defaultReaderFactory,
       _configFactory = configFactory ?? SerialPortConfig.new,
       _id = canonicalId {
    _log = Logger("SerialPort:${_safePortName() ?? 'unknown'}");
    _cachedName;
  }

  static SerialWriter _defaultWriterFactory(SerialPort port) =>
      SerialWriter(port);
  static SerialPortReader _defaultReaderFactory(SerialPort port) =>
      SerialPortReader(port);

  bool _preservesFailure(Object error) =>
      _preserveFailureThroughCleanup?.call(error) ?? false;

  String _lastNativeError() {
    try {
      return '${SerialPort.lastError}';
    } catch (_) {
      return 'unknown native error';
    }
  }

  String? _safePortName() {
    try {
      return _port.name;
    } catch (_) {
      return null;
    }
  }

  bool _disposed = false;
  int _disconnectRequests = 0;

  bool _reserveDisposeIfIdle() {
    if (_disposed || _disconnectRequests > 0 || _port.isOpen) return false;
    final state = _open.value;
    if (state != ConnectionState.discovered &&
        state != ConnectionState.disconnected) {
      return false;
    }
    _disposed = true;
    return true;
  }

  Future<void> _lifecycle = Future<void>.value();
  Future<void>? _disposeFuture;
  Future<void>? _joiningWorkers;
  SerialPortReader? _reader;
  SerialReadSession? _readSession;
  SerialWriter? _writer;

  Future<void> _serialize(Future<void> Function() operation) async {
    final previous = _lifecycle;
    final done = Completer<void>();
    _lifecycle = done.future;
    await previous;
    try {
      await operation();
    } finally {
      done.complete();
    }
  }

  @override
  Future<void> disconnect() {
    if (_disposed) return dispose();
    _disconnectRequests++;
    return _serialize(() async {
      try {
        await _disconnect();
      } finally {
        _disconnectRequests--;
      }
    });
  }

  Future<void> _disconnect() async {
    await _stopWorkersAndClose();
    if (!_open.isClosed) _open.add(ConnectionState.disconnected);
  }

  Future<void> _stopWorkersAndClose() async {
    if (_open.value == ConnectionState.connected) {
      _open.add(ConnectionState.disconnecting);
    }
    await (_joiningWorkers ??= _joinWorkers());
    _joiningWorkers = null;
    if (_port.isOpen && !await _closePort(_port.address)) {
      throw StateError('Native serial close failed (id=$id)');
    }
  }

  Future<void> _joinWorkers() async {
    final reader = _reader;
    final writer = _writer;
    final subscription = _portSubscription;
    _reader = null;
    _readSession?.close();
    _readSession = null;
    _writer = null;
    _portSubscription = null;
    await Future.wait([
      if (reader != null) reader.close(),
      if (writer != null) writer.close(),
      if (subscription != null) subscription.cancel(),
    ]);
  }

  static Future<bool> _closeNativePort(int address) => Isolate.run(() {
    final port = SerialPort.fromAddress(address);
    port.flush(SerialPortBuffer.output);
    return port.close();
  });

  @override
  Future<void> dispose() {
    _disposed = true;
    return _disposeFuture ??= _serialize(() async {
      try {
        await _disconnect();
      } catch (_) {
        _disposeFuture = null;
        rethrow;
      }
      try {
        _port.dispose();
      } catch (_) {
        _disposeFuture = null;
        rethrow;
      }
      await _rawStreamController.close();
      await _readController.close();
      await _open.close();
    });
  }

  @override
  String get id => _id;

  @override
  String get name => _cachedName;

  @override
  TransportType get transportType => TransportType.serial;

  StreamSubscription<Uint8List>? _portSubscription;

  final StreamController<Uint8List> _rawStreamController =
      StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get rawStream => _rawStreamController.stream;

  void _revokeMachineAdmission() {
    _machineAdmissionRevoked = true;
  }

  @override
  Future<void> connect() {
    if (_machineAdmissionRevoked) {
      return Future.error(StateError('Serial machine admission revoked'));
    }
    if (_disposed) {
      return Future.error(StateError('Serial transport is disposed'));
    }
    if (_open.value == ConnectionState.discovered ||
        _open.value == ConnectionState.disconnected) {
      _open.add(ConnectionState.connecting);
    }
    return _serialize(() async {
      if (_machineAdmissionRevoked) {
        throw StateError('Serial machine admission revoked');
      }
      if (_disposed) throw StateError('Serial transport is disposed');
      if (_joiningWorkers != null || _port.isOpen) {
        if (_reader != null && _writer != null && _portSubscription != null) {
          return;
        }
        await _stopWorkersAndClose();
      }
      try {
        await _connect();
      } catch (e, st) {
        final preserve = _preservesFailure(e);
        try {
          await _disconnect();
        } catch (_) {
          if (!preserve) rethrow;
        }
        Error.throwWithStackTrace(e, st);
      }
    });
  }

  Future<void> _connect() async {
    final instanceTag = "instance=${identityHashCode(this).toRadixString(16)}";
    String? description;
    String? manufacturer;
    try {
      description = _port.description;
    } catch (e, st) {
      if (_preservesFailure(e)) Error.throwWithStackTrace(e, st);
    }
    try {
      manufacturer = _port.manufacturer;
    } catch (e, st) {
      if (_preservesFailure(e)) Error.throwWithStackTrace(e, st);
    }
    _log.info(
      "connect() name=${_port.name} id=$id $instanceTag "
      "description=$description manufacturer=$manufacturer isOpen=${_port.isOpen}",
    );

    await Future.microtask(() async {
      if (_disposed) {
        throw StateError("serial transport disposed (id=$id) during open");
      }
      if (await _port.open(mode: 3) == false) {
        _log.warning("could not open port");
        throw "failed to open port: ${_lastNativeError()}";
      }
      final SerialPortConfig cfg = _configFactory();
      cfg.baudRate = 115200;
      cfg.bits = 8;
      cfg.parity = 0;
      cfg.stopBits = 1;
      cfg.rts = 0;
      cfg.cts = 0;
      cfg.dtr = _dtrOn ? 1 : 0;
      cfg.dsr = 0;
      cfg.xonXoff = 0;
      cfg.setFlowControl(0);
      await _port.setConfig(cfg);
      _log.finest("current config: ${_port.config.bits}");
      _log.finest("current config: ${_port.config.parity}");
      _log.finest("current config: ${_port.config.stopBits}");
      _log.finest("current config: ${_port.config.baudRate}");

      _log.fine("port opened");
      if (_disposed || _disconnectRequests > 0) {
        throw StateError('Serial connection cancelled');
      }
      final reader = _readerFactory(_port);
      _reader = reader;
      _writer = _writerFactory(_port);
      final session = SerialReadSession(
        onRaw: _rawStreamController.add,
        onText: (input) {
          _log.finest("received serial input: $input");
          _readController.add(input);
        },
        decodeUtf8Text: _decodeUtf8Text,
      );
      _readSession = session;
      final readerTag = "reader=${identityHashCode(reader).toRadixString(16)}";
      _log.info("subscribing reader (id=$id $instanceTag $readerTag)");
      _portSubscription = reader.stream.listen(
        (data) {
          if (!identical(_reader, reader) ||
              _disposed ||
              _disconnectRequests > 0) {
            return;
          }
          session.add(data);
        },
        onError: (error) {
          if (!identical(_reader, reader) ||
              _disposed ||
              _disconnectRequests > 0) {
            return;
          }
          _log.severe("port error (id=$id $instanceTag $readerTag): $error");
          _readController.addError(error);
          _disconnectAfterReaderExit();
        },
        onDone: () {
          if (!identical(_reader, reader) ||
              _disposed ||
              _disconnectRequests > 0) {
            return;
          }
          _log.warning(
            "serial stream closed (onDone) — cable unplug or reader isolate "
            "death. id=$id $instanceTag $readerTag",
          );
          _disconnectAfterReaderExit();
        },
      );
      _log.fine("port subscribed: $_portSubscription ($readerTag)");
    });
    _open.add(ConnectionState.connected);
  }

  void _disconnectAfterReaderExit() {
    unawaited(
      disconnect().catchError((Object error, StackTrace stack) {
        _log.warning(
          'Serial disconnect after reader exit failed',
          error,
          stack,
        );
      }),
    );
  }

  final StreamController<String> _readController =
      StreamController<String>.broadcast();
  @override
  Stream<String> get readStream => _readController.stream;

  @override
  Future<void> writeCommand(String command) async {
    await _write(utf8.encode("$command\n"));
    _log.fine("wrote: $command");
  }

  @override
  Future<void> writeCommandGuarded(
    String command, {
    required void Function() beforeDispatch,
  }) async {
    if (_machineAdmissionRevoked) {
      throw const SerialGuardedWriteCancelledException(
        'Serial machine admission revoked',
      );
    }
    final writer = _writer;
    if (_machineAdmissionRevoked ||
        _disposed ||
        _disconnectRequests > 0 ||
        writer == null) {
      throw const SerialGuardedWriteCancelledException(
        'serial transport is not connected',
      );
    }
    bool lifetimeCurrent() =>
        !_machineAdmissionRevoked &&
        !_disposed &&
        _disconnectRequests == 0 &&
        identical(_writer, writer);
    var guardRejected = false;
    try {
      await writer.writeGuarded(
        utf8.encode("$command\n"),
        beforeDispatch: () {
          if (!lifetimeCurrent()) {
            guardRejected = true;
            throw const SerialGuardedWriteCancelledException(
              'serial transport session changed before dispatch',
            );
          }
          try {
            beforeDispatch();
          } catch (_) {
            guardRejected = true;
            rethrow;
          }
          if (!lifetimeCurrent()) {
            guardRejected = true;
            throw const SerialGuardedWriteCancelledException(
              'serial transport session changed before dispatch',
            );
          }
        },
      );
      if (!lifetimeCurrent()) {
        throw const SerialGuardedWriteCancelledException(
          'serial transport session changed before acknowledgement',
        );
      }
      _log.fine("wrote: $command");
    } catch (e) {
      if (guardRejected || e is SerialGuardedWriteException) {
        _log.fine("Serial guarded write rejected", e);
        rethrow;
      }
      _log.warning("Serial write error, disconnecting", e);
      if (identical(_writer, writer)) await disconnect();
      rethrow;
    }
  }

  @override
  Future<void> writeHexCommand(Uint8List command) async {
    await _write(command);
  }

  Future<void> _write(Uint8List command) async {
    if (_machineAdmissionRevoked) {
      throw StateError('Serial machine admission revoked');
    }
    final writer = _writer;
    if (_disposed || _disconnectRequests > 0 || writer == null) {
      throw StateError(
        "serial transport is not connected (id=$id) — cannot write",
      );
    }
    try {
      await writer.write(command);
      _log.fine("wrote: ${command.map((e) => e.toRadixString(16))}");
    } catch (e) {
      _log.warning("Serial write error, disconnecting", e);
      if (identical(_writer, writer)) await disconnect();
      rethrow;
    }
  }
}

extension IntToString on int {
  String toHex() => '0x${toRadixString(16)}';
  String toPadded([int width = 3]) => toString().padLeft(width, '0');
  String toTransport() {
    switch (this) {
      case SerialPortTransport.usb:
        return 'USB';
      case SerialPortTransport.bluetooth:
        return 'Bluetooth';
      case SerialPortTransport.native:
        return 'Native';
      default:
        return 'Unknown';
    }
  }
}
