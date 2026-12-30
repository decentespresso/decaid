import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:reaprime/src/models/device/ble_service_identifier.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/calibration_codec.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/transport/logical_endpoint.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/serial_response_correlator.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_est_sample.dart'
    show bengleEstSampleBytes;
import 'package:rxdart/rxdart.dart';

const _defaultShotSettingsFrame = <int>[
  0x00, // steamSetting
  0x96, // targetSteamTemp (150)
  0x1e, // targetSteamDuration (30)
  0x4b, // targetHotWaterTemp (75)
  0x32, // targetHotWaterVolume (50)
  0x1e, // targetHotWaterDuration (30)
  0x24, // targetShotVolume (36)
  0x5e, // groupTemp (94.0)
  0x00,
];

const _firmwareMapPollReadTimeout = Duration(seconds: 2);

class UnifiedDe1Transport {
  final DataTransport _transport;
  final TransportType transportType;
  final Logger _log;
  final void Function(Endpoint, Uint8List)? onNotification;
  final void Function(ByteData)? onStateInfoIngress;
  final void Function(int token)? onSessionRecoveryStarted;
  final void Function(int token)? onSessionRecovered;
  final void Function()? onSessionInvalidated;
  int _notificationGeneration = 0;
  int _recoveryToken = 0;
  int? _rawStateInfoStateByte;
  int _rawStateInfoGeneration = -1;
  int _rawStateInfoSequence = 0;

  StreamSubscription<String>? _transportSubscription;
  StreamSubscription<device.ConnectionState>? _connectionStateSubscription;
  final _serialResponses = SerialResponseCorrelator();
  bool _cacheCleared = false;

  bool _recovering = false;
  bool _firmwareMapReadUnavailable = false;

  Stream<device.ConnectionState> get connectionState => _transport
      .connectionState
      .where((s) => !(_recovering && s == device.ConnectionState.disconnected));

  String get id => _transport.id;
  int get connectionGeneration => _notificationGeneration;
  bool get supportsGuardedDispatch =>
      transportType == TransportType.ble ||
      (transportType == TransportType.serial &&
          _transport is GuardedSerialTransport);

  BehaviorSubject<ByteData?> _stateSubject = BehaviorSubject();
  BehaviorSubject<ByteData?> _shotSampleSubject = BehaviorSubject();
  BehaviorSubject<ByteData?> _shotSettingsSubject = BehaviorSubject();
  BehaviorSubject<ByteData?> _waterLevelsSubject = BehaviorSubject();
  final PublishSubject<(int, ByteData)> _mmrSubject = PublishSubject();
  int _mmrIngressSequence = 0;
  BehaviorSubject<ByteData?> _fwMapRequestSubject = BehaviorSubject();
  ReplaySubject<ByteData?> _bengleShotSampleSubject = ReplaySubject(maxSize: 1);
  PublishSubject<ByteData> _calibrationSubject = PublishSubject();
  bool _bengleShotSampleEnabled = false;
  bool _estimatorFoundOnLink = false;

  Stream<ByteData> get state => _stateSubject.stream.whereType<ByteData>();
  ByteData? get latestStateInfo => _stateSubject.valueOrNull;
  bool get rawStateInfoIsRawIdle =>
      _rawStateInfoStateByte == De1StateEnum.idle.hexValue &&
      _rawStateInfoGeneration == _notificationGeneration;

  bool get hasRawStateInfoEvidence =>
      _rawStateInfoStateByte != null &&
      _rawStateInfoGeneration == _notificationGeneration;

  void clearRawStateInfoEvidence() {
    _rawStateInfoStateByte = null;
    _rawStateInfoGeneration = -1;
    ++_rawStateInfoSequence;
  }

  Future<void> refreshRawStateInfo() async {
    final transport = _transport;
    final sequence = _rawStateInfoSequence;
    try {
      if (transport is BLETransport) {
        final reply = await transport.read(
          de1ServiceUUID,
          Endpoint.stateInfo.uuid,
          timeout: _stateInfoRefreshTimeout,
        );
        if (sequence != _rawStateInfoSequence) return;
        _stateNotification(ByteData.sublistView(Uint8List.fromList(reply)));
      } else if (transport is SerialTransport) {
        await transport.writeCommand('<+${Endpoint.stateInfo.representation}>');
      }
    } catch (error, stackTrace) {
      _log.warning('StateInfo refresh failed: $error', error, stackTrace);
    }
  }

  Stream<ByteData> get shotSample =>
      _shotSampleSubject.stream.whereType<ByteData>();
  Stream<ByteData> get shotSettings =>
      _shotSettingsSubject.stream.whereType<ByteData>();
  Stream<ByteData> get waterLevels =>
      _waterLevelsSubject.stream.whereType<ByteData>();

  @visibleForTesting
  bool get debugHasWaterLevelsListener => _waterLevelsSubject.hasListener;
  @visibleForTesting
  bool get debugHasShotSettingsListener => _shotSettingsSubject.hasListener;
  bool get debugHasCalibrationListener => _calibrationSubject.hasListener;
  Stream<ByteData> get mmr => _mmrSubject.stream.map((event) => event.$2);
  Stream<(int, ByteData)> get mmrIngress => _mmrSubject.stream;
  int get mmrIngressSequence => _mmrIngressSequence;
  Stream<ByteData> get fwMapRequest =>
      _fwMapRequestSubject.stream.whereType<ByteData>();
  Stream<ByteData> get bengleShotSample =>
      _bengleShotSampleSubject.stream.whereType<ByteData>();
  Stream<ByteData> get calibration => _calibrationSubject.stream;
  // Bengle 0xA014 fused puck-estimator sample (16 bytes, +5-byte Rev-2 tail).
  // Fed by the `[T]` dispatch on serial (subscribed via the `<+T>` in
  // `_serialConnect`) and by [subscribeEstimator] on BLE. Seeded with a ZERO-LENGTH frame on
  // purpose: `parseBengleEstSample` drops anything under 16 bytes, so before
  // any real `[T]` arrives the snapshot merge sees "no estimator data" and
  // every fused key stays absent. A 16-zero seed would instead decode to fused
  // fields pinned at 0.0.
  BehaviorSubject<ByteData> _estimatorSubject = BehaviorSubject.seeded(
    ByteData(0),
  );

  // 0xA014 fused puck-estimator frames (serial `[T]` or BLE).
  Stream<ByteData> get estimator => _estimatorSubject.asBroadcastStream();

  final BehaviorSubject<bool> _estimatorAvailableSubject = BehaviorSubject();

  Stream<bool> get estimatorAvailable => _estimatorAvailableSubject.stream;

  void _setEstimatorAvailable(bool available) {
    if (_estimatorAvailableSubject.isClosed) return;
    if (_estimatorAvailableSubject.valueOrNull == available) return;
    _estimatorAvailableSubject.add(available);
  }

  String _currentBuffer = "";

  // Serial machines never push K (shot settings) on their own: a DE1
  // transmits the frame only when settings change on the machine, and
  // hardware verification showed no retransmit on subscribe, re-arm or
  // write. The app therefore owns the frame on serial: it seeds the subject
  // at connect from this mirror (firmware defaults initially) and updates
  // it from live frames and from every local write.
  Uint8List _localShotSettings = Uint8List.fromList(_defaultShotSettingsFrame);

  UnifiedDe1Transport({
    required DataTransport transport,
    this.onNotification,
    this.onStateInfoIngress,
    this.onSessionRecoveryStarted,
    this.onSessionRecovered,
    this.onSessionInvalidated,
  }) : _transport = transport,
       transportType = transport.transportType,
       _log = Logger("UnifiedDe1Transport-${transport.id}");
  Future<void> connect() async {
    final wasConnected =
        transportType == TransportType.ble &&
        await _transport.connectionState.first ==
            device.ConnectionState.connected;

    if (wasConnected) {
      final bleTransport = _transport as BLETransport;
      bool linkIsLive = false;
      try {
        final osState = await bleTransport.getConnectionState().timeout(
          const Duration(seconds: 2),
        );
        linkIsLive = osState == device.ConnectionState.connected;
      } catch (e) {
        _log.fine('Stale-link probe inconclusive: $e');
      }

      if (linkIsLive) {
        _log.info(
          'Transport reports connected and OS probe confirms live link; '
          'skipping stale-link teardown',
        );
      } else {
        _log.info(
          'Transport reports connected but OS probe says link is dead; '
          'tearing down stale link before reconnect',
        );
        await _transport.disconnect();
      }
    }

    await _transport.connect();
    _cacheCleared = false;
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = _transport.connectionState.listen((state) {
      if (state == device.ConnectionState.disconnected && !_recovering) {
        _serialResponses.failAll(
          StateError(
            transportType == TransportType.serial
                ? 'Serial transport disconnected'
                : 'BLE transport disconnected',
          ),
        );
        _resetCachedState();
      }
    });

    switch (transportType) {
      case TransportType.ble:
        await _bleConnect();
        break;
      case TransportType.serial:
        await _serialConnect();
        break;
      default:
        throw StateError('Unknown transport type: $transportType');
    }
  }

  Future<void> _bleConnect() async {
    if (_transport is! BLETransport) {
      throw "wrong transport type";
    }
    _notificationGeneration++;
    _firmwareMapReadUnavailable = false;
    clearRawStateInfoEvidence();
    final services = await _transport.discoverServices();
    final de1Service = BleServiceIdentifier.parse(de1ServiceUUID);
    if (!de1Service.matchesAny(services)) {
      throw Exception(
        'Expected DE1 service ${de1Service.long} not found. '
        'Discovered services: $services',
      );
    }

    final initialStateGeneration = _notificationGeneration;
    final initialState = ByteData.sublistView(
      await _transport.read(de1ServiceUUID, Endpoint.stateInfo.uuid),
    );
    if (initialStateGeneration == _notificationGeneration) {
      _stateNotification(initialState);
    }

    _shotSettingsNotification(
      ByteData.sublistView(
        await _transport.read(de1ServiceUUID, Endpoint.shotSettings.uuid),
      ),
    );

    await _subscribeNotification(Endpoint.stateInfo, _stateNotification);
    await _subscribeNotification(Endpoint.shotSample, _shotSampleNotification);
    await _subscribeNotification(
      Endpoint.waterLevels,
      _waterLevelsNotification,
    );
    await _subscribeNotification(
      Endpoint.shotSettings,
      _shotSettingsNotification,
    );
    await _subscribeNotification(Endpoint.readFromMMR, _mmrNotification);
    final firmwareMapGeneration = _notificationGeneration;
    await _transport.subscribe(de1ServiceUUID, Endpoint.fwMapRequest.uuid, (d) {
      if (firmwareMapGeneration != _notificationGeneration) return;
      _fwMapNotification(ByteData.sublistView(Uint8List.fromList(d)));
    });
    final calibrationGeneration = _notificationGeneration;
    await _transport.subscribe(de1ServiceUUID, Endpoint.calibration.uuid, (
      data,
    ) {
      if (calibrationGeneration != _notificationGeneration) return;
      _calibrationNotification(ByteData.sublistView(Uint8List.fromList(data)));
    });
  }

  Future<void> _subscribeNotification(
    Endpoint endpoint,
    void Function(ByteData) receive,
  ) {
    final generation = _notificationGeneration;
    return (_transport as BLETransport).subscribe(
      de1ServiceUUID,
      endpoint.uuid,
      (data) {
        if (generation != _notificationGeneration) return;
        final bytes = Uint8List.fromList(data);
        receive(ByteData.sublistView(bytes));
        onNotification?.call(endpoint, bytes);
      },
    );
  }

  /// Subscribe the BengleEstSample stream, when the machine actually offers it.
  ///
  /// On BLE this is CONDITIONAL and must stay that way. Firmware predating the
  /// characteristic's GATT registration does not expose it, and a CCCD write
  /// against a characteristic the peripheral never registered stalls the
  /// command queue — so the presence check is a safety gate, not an
  /// optimisation. A transport that cannot enumerate characteristics returns an
  /// empty list and we skip, which is the fail-closed outcome.
  ///
  /// On serial nothing to do: `_serialConnect` already sends the unconditional
  /// `<+T>`, where no such stall hazard exists and a machine without the
  /// observer simply never emits a frame.
  Future<bool> subscribeEstimator() async {
    if (transportType != TransportType.ble) {
      _setEstimatorAvailable(true);
      return true;
    }
    final generation = _notificationGeneration;
    final t = _transport;
    if (t is! BLETransport) {
      _setEstimatorAvailable(false);
      return false;
    }

    // Normalise BOTH sides: this is a safety gate, so it must not depend on a
    // transport honouring a casing convention.
    final present = await t.discoverCharacteristics(de1ServiceUUID);
    final wanted = BleServiceIdentifier.parse(Endpoint.estimator.uuid);
    if (!wanted.matchesAny(present)) {
      if (generation == _notificationGeneration) _setEstimatorAvailable(false);
      _log.info(
        'BengleEstSample characteristic not present on this machine; '
        'skipping the estimator subscribe (firmware predates it, or the '
        'transport cannot enumerate characteristics)',
      );
      return false;
    }

    await t.subscribe(de1ServiceUUID, Endpoint.estimator.uuid, (data) {
      if (generation != _notificationGeneration) return;
      _estimatorNotification(ByteData.sublistView(Uint8List.fromList(data)));
    });
    if (generation == _notificationGeneration) {
      _estimatorFoundOnLink = true;
      _setEstimatorAvailable(true);
    }
    return true;
  }

  Future<void> subscribeBengleShotSample() async {
    switch (transportType) {
      case TransportType.ble:
        if (_transport is! BLETransport) {
          throw StateError('Expected BLE transport');
        }
        await _subscribeNotification(
          Endpoint.bengleShotSample,
          _bengleShotSampleNotification,
        );
      case TransportType.serial:
        if (_transport is! SerialTransport) {
          throw StateError('Expected serial transport');
        }
        await _transport.writeCommand(
          '<+${Endpoint.bengleShotSample.representation}>',
        );
        _bengleShotSampleEnabled = true;
        await _transport.writeCommand(
          '<-${Endpoint.shotSample.representation}>',
        );
        return;
      case TransportType.unknown:
      case TransportType.wifi:
        throw StateError('Unsupported transport type: $transportType');
    }
    _bengleShotSampleEnabled = true;
  }

  Future<void> _serialConnect() async {
    if (_transport is! SerialTransport) {
      throw "Wrong transport type";
    }
    await _transportSubscription?.cancel();

    final generation = ++_notificationGeneration;
    clearRawStateInfoEvidence();
    _transportSubscription = _transport.readStream.listen((input) {
      if (generation == _notificationGeneration) _processSerialInput(input);
    });

    await _transport.writeCommand("<+${Endpoint.stateInfo.representation}>");
    await _transport.writeCommand("<+${Endpoint.shotSample.representation}>");
    await _transport.writeCommand("<+${Endpoint.waterLevels.representation}>");
    await _transport.writeCommand("<+${Endpoint.shotSettings.representation}>");
    await _transport.writeCommand("<+${Endpoint.readFromMMR.representation}>");
    await _transport.writeCommand("<+${Endpoint.fwMapRequest.representation}>");
    await _transport.writeCommand("<+${Endpoint.calibration.representation}>");
    // Bengle 0xA014 estimator stream. Serial-only and unconditional: the
    // serial parser has no missing-characteristic stall hazard, and a plain
    // DE1 or an older Bengle firmware simply never emits `[T]`. Deliberately
    // NOT subscribed over BLE. (0xA013 `<+S>` is no longer subscribed here --
    // upstream moved it into the gated subscribeBengleShotSample path.)
    await _transport.writeCommand("<+${Endpoint.estimator.representation}>");

    await _transport.writeCommand("<B>02");

    // Seed the subject from the local mirror so reads succeed without any
    // machine cooperation; live frames and local writes refresh the mirror.
    _shotSettingsSubject.add(
      ByteData.sublistView(Uint8List.fromList(_localShotSettings)),
    );
  }

  Future<void> dispose() async {
    _notificationGeneration++;
    _serialResponses.failAll(StateError('Serial transport disposed'));
    await _transportSubscription?.cancel();
    _transportSubscription = null;
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = null;

    if (!_stateSubject.isClosed) _stateSubject.close();
    if (!_shotSampleSubject.isClosed) _shotSampleSubject.close();
    if (!_shotSettingsSubject.isClosed) _shotSettingsSubject.close();
    if (!_waterLevelsSubject.isClosed) _waterLevelsSubject.close();
    if (!_mmrSubject.isClosed) _mmrSubject.close();
    if (!_fwMapRequestSubject.isClosed) _fwMapRequestSubject.close();
    if (!_bengleShotSampleSubject.isClosed) {
      _bengleShotSampleSubject.close();
    }
    if (!_calibrationSubject.isClosed) _calibrationSubject.close();
    if (!_estimatorSubject.isClosed) _estimatorSubject.close();
    if (!_estimatorAvailableSubject.isClosed) {
      _estimatorAvailableSubject.close();
    }

    await _transport.dispose();
  }

  Future<void> disconnect() async {
    _notificationGeneration++;
    _serialResponses.failAll(StateError('Serial transport disconnected'));
    _log.warning('disconnect() called by app code', null, StackTrace.current);
    switch (transportType) {
      case TransportType.serial:
        if (_transport is! SerialTransport) {
          throw "Wrong transport type";
        }
        await _transportSubscription?.cancel();
        _transportSubscription = null;
        await _connectionStateSubscription?.cancel();
        _connectionStateSubscription = null;
        await _transport.writeCommand(
          "<-${Endpoint.stateInfo.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.shotSample.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.waterLevels.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.shotSettings.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.readFromMMR.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.fwMapRequest.representation}>",
        );
        await _transport.writeCommand(
          "<-${Endpoint.calibration.representation}>",
        );
        if (_bengleShotSampleEnabled) {
          await _transport.writeCommand(
            '<-${Endpoint.bengleShotSample.representation}>',
          );
        }
        await _transport.writeCommand(
          "<-${Endpoint.estimator.representation}>",
        );
        break;
      case TransportType.ble:
        break;
      case TransportType.unknown:
        throw StateError('Unknown transport type: $transportType');
      case TransportType.wifi:
        throw StateError(
          'WiFi transport not supported for DE1: $transportType',
        );
    }

    await _transport.disconnect();
    _resetCachedState();
  }

  void _resetCachedState() {
    if (_cacheCleared) return;
    _cacheCleared = true;
    _notificationGeneration++;
    clearRawStateInfoEvidence();
    onSessionInvalidated?.call();
    _currentBuffer = '';
    _stateSubject.close();
    _shotSampleSubject.close();
    _shotSettingsSubject.close();
    _waterLevelsSubject.close();
    _fwMapRequestSubject.close();
    _bengleShotSampleSubject.close();
    _calibrationSubject.close();
    _stateSubject = BehaviorSubject();
    _shotSampleSubject = BehaviorSubject();
    _shotSettingsSubject = BehaviorSubject();
    _waterLevelsSubject = BehaviorSubject();
    _fwMapRequestSubject = BehaviorSubject();
    _bengleShotSampleSubject = ReplaySubject(maxSize: 1);
    _calibrationSubject = PublishSubject();
    _bengleShotSampleEnabled = false;
    _estimatorFoundOnLink = false;
    _setEstimatorAvailable(false);
    _estimatorSubject.close();
    _estimatorSubject = BehaviorSubject.seeded(ByteData(0));
  }

  static final _messagePattern = RegExp(
    r'(\[[A-Z]\][0-9A-Fa-f\s]*?|\[N\][^\[\n]*?)(?=\[|\n)',
  );
  static final _serialHexOnly = RegExp(r'^[0-9A-Fa-f]*$');

  static String _sampleForLog(String s, int max) {
    final head = s.length <= max ? s : '${s.substring(0, max)}…';
    final escaped = head
        .replaceAll('\\', r'\\')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t')
        .replaceAllMapped(
          RegExp(r'[^\x20-\x7e]'),
          (m) => '\\x${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(2, '0')}',
        );
    return '"$escaped"';
  }

  void _processSerialInput(String input) {
    _currentBuffer += input;

    final firstBracket = _currentBuffer.indexOf('[');
    if (firstBracket < 0) {
      _currentBuffer = '';
      return;
    }
    if (firstBracket > 0) {
      _log.finest(
        "Discarding non-message data: '${_currentBuffer.substring(0, firstBracket)}'",
      );
      _currentBuffer = _currentBuffer.substring(firstBracket);
    }

    final matches = _messagePattern.allMatches(_currentBuffer).toList();

    if (matches.isEmpty) {
      if (_currentBuffer.length > 4096) {
        _log.warning(
          'Serial buffer overflow (${_currentBuffer.length} bytes), discarding. '
          'Head sample: ${_sampleForLog(_currentBuffer, 200)}',
        );
        _currentBuffer = '';
      }
      return;
    }

    final completeCount = matches.length;

    for (int i = 0; i < completeCount; i++) {
      final message = matches[i].group(1)!.trim();
      if (message.isNotEmpty) {
        _log.finest("received complete response: $message");
        _processDe1Response(message);
      }
    }

    if (completeCount > 0) {
      _currentBuffer = _currentBuffer.substring(matches[completeCount - 1].end);
      _currentBuffer = _currentBuffer.replaceAll(RegExp(r'^\n+'), '');
    }
  }

  void _processDe1Response(String input) {
    _log.finest("processing input: $input");
    final representation = input.length > 1 ? input[1] : '';
    if (representation == "N" &&
        !_serialHexOnly.hasMatch(
          input.substring(3).replaceAll(RegExp(r'\s+'), ''),
        )) {
      clearRawStateInfoEvidence();
      _log.warning("malformed serial StateInfo, discarding: '$input'");
      return;
    }
    try {
      final Uint8List payload = hexToBytes(input.substring(3));
      final ByteData data = ByteData.sublistView(payload);
      switch (representation) {
        case "M":
          _shotSampleNotification(data);
          onNotification?.call(Endpoint.shotSample, payload);
        case "N":
          _stateNotification(data);
          onNotification?.call(Endpoint.stateInfo, payload);
        case "Q":
          _waterLevelsNotification(data);
          onNotification?.call(Endpoint.waterLevels, payload);
        case "K":
          _shotSettingsNotification(data);
          onNotification?.call(Endpoint.shotSettings, payload);
        case "E":
          _mmrNotification(data);
          onNotification?.call(Endpoint.readFromMMR, payload);
        case "I":
          _fwMapNotification(data);
        case "R":
          _calibrationNotification(data);
        case "S":
          _bengleShotSampleNotification(data);
          onNotification?.call(Endpoint.bengleShotSample, payload);
        case "T":
          _estimatorNotification(data);
        default:
          if (!_serialResponses.complete(representation, data)) {
            _log.warning("unhandled de1 message: $input");
          }
          break;
      }
    } on FormatException catch (e) {
      if (representation == "N") {
        clearRawStateInfoEvidence();
        _log.warning("malformed serial StateInfo, discarding: '$input' ($e)");
      } else {
        _log.warning("malformed serial message, skipping: '$input' ($e)");
      }
    }
  }

  Uint8List hexToBytes(String hex) {
    hex = hex.replaceAll(RegExp(r'\s+'), '');
    if (hex.length.isOdd) {
      throw FormatException('Invalid input length, must be even', hex);
    }
    final result = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < hex.length; i += 2) {
      final byteStr = hex.substring(i, i + 2);
      result[i ~/ 2] = int.parse(byteStr, radix: 16);
    }
    return result;
  }

  static const _stateInfoRefreshTimeout = Duration(seconds: 2);
  static const _minShotSampleBytes = 19;
  static const _minStateBytes = 2;
  static const _minCalibrationBytes = De1CalibrationCodec.packetLength;

  void _shotSampleNotification(ByteData d) {
    if (d.lengthInBytes < _minShotSampleBytes) {
      _log.warning(
        'Dropping short shotSample frame '
        '(${d.lengthInBytes} < $_minShotSampleBytes bytes)',
      );
      return;
    }
    _shotSampleSubject.add(d);
  }

  void _bengleShotSampleNotification(ByteData data) {
    if (data.lengthInBytes < bengleShotSampleLength) {
      _log.warning(
        'Dropping short Bengle shot sample frame '
        '(${data.lengthInBytes} < $bengleShotSampleLength bytes)',
      );
      return;
    }
    _bengleShotSampleSubject.add(data);
  }

  // Route a 0xA014 `[T]` estimator frame to the subject, dropping a truncated
  // frame (< 16 bytes) so the downstream decoder never hits a RangeError.
  void _estimatorNotification(ByteData d) {
    if (d.lengthInBytes < bengleEstSampleBytes) {
      _log.warning(
        'Dropping short estimator frame '
        '(${d.lengthInBytes} < $bengleEstSampleBytes bytes)',
      );
      return;
    }
    _estimatorSubject.add(d);
  }

  void _clearEstimatorSample() {
    if (!_estimatorSubject.isClosed) _estimatorSubject.add(ByteData(0));
  }

  /// Test seam behind [UnifiedDe1.debugInjectEstimator]: push a raw 0xA014
  /// frame into the pipeline exactly as the serial `[T]` dispatch would.
  /// Production only ever feeds this subject over serial; the snapshot-merge
  /// pipeline test runs a Bengle over BLE (where identity gating is
  /// straightforward) and injects estimator frames without a live serial link.
  void debugInjectEstimator(ByteData frame) => _estimatorNotification(frame);

  void _stateNotification(ByteData d) {
    if (d.lengthInBytes < _minStateBytes) {
      _log.warning(
        'Dropping short state frame '
        '(${d.lengthInBytes} < $_minStateBytes bytes)',
      );
      clearRawStateInfoEvidence();
      return;
    }
    ++_rawStateInfoSequence;
    _rawStateInfoStateByte = d.getUint8(0);
    _rawStateInfoGeneration = _notificationGeneration;
    onStateInfoIngress?.call(d);
    _stateSubject.add(d);
  }

  void _waterLevelsNotification(ByteData d) {
    _waterLevelsSubject.add(d);
  }

  void _shotSettingsNotification(ByteData d) {
    _localShotSettings = Uint8List.fromList(d.buffer.asUint8List());
    _shotSettingsSubject.add(d);
  }

  void _fwMapNotification(ByteData d) {
    _fwMapRequestSubject.add(d);
  }

  void _calibrationNotification(ByteData d) {
    if (d.lengthInBytes < _minCalibrationBytes) {
      _log.warning(
        'Dropping short calibration frame '
        '(${d.lengthInBytes} < $_minCalibrationBytes bytes)',
      );
      return;
    }
    _calibrationSubject.add(d);
  }

  void _mmrNotification(ByteData d) {
    _mmrSubject.add((++_mmrIngressSequence, d));
  }

  Future<ByteData> read(LogicalEndpoint endpoint, {Duration? timeout}) async {
    if (await _transport.connectionState.first !=
        device.ConnectionState.connected) {
      throw const DeviceNotConnectedException.machine();
    }

    try {
      switch (transportType) {
        case TransportType.ble:
          if (endpoint.uuid == null) {
            throw StateError(
              'UnifiedDe1Transport.read: endpoint ${endpoint.name} has no BLE wire support',
            );
          }
          return await _bleRead(endpoint, timeout: timeout);
        case TransportType.serial:
          if (endpoint is! Endpoint) {
            throw StateError(
              'UnifiedDe1Transport.read: endpoint ${endpoint.name} is not a DE1 Endpoint, serial read not supported',
            );
          }
          // ignore: unnecessary_null_comparison, dead_code
          if (endpoint.representation == null) {
            // ignore: dead_code
            throw StateError(
              'UnifiedDe1Transport.read: endpoint ${endpoint.name} has no serial wire support',
            );
          }
          return await _serialRead(
            endpoint,
            timeout ?? const Duration(seconds: 4),
          );
        default:
          throw ("Unknown transport type: $transportType");
      }
    } catch (e, st) {
      if (_isBleTimeout(e)) {
        if (await _handleBleTimeout(e, st)) {
          _log.info('Retrying read of ${endpoint.name} after reconnect');
          return read(endpoint, timeout: timeout);
        }
      }
      if (e is TimeoutException) {
        _log.warning('read of ${endpoint.name} timed out', e, st);
      } else {
        _log.severe("failed to read", e, st);
      }
      rethrow;
    }
  }

  Future<ByteData> _bleRead(LogicalEndpoint e, {Duration? timeout}) async {
    if (_transport is! BLETransport) {
      throw "Invalid transport type, expected BLE";
    }
    var data = await _transport.read(de1ServiceUUID, e.uuid!, timeout: timeout);
    ByteData response = ByteData.sublistView(Uint8List.fromList(data));
    return response;
  }

  Future<ByteData> _serialRead(Endpoint e, Duration timeout) async {
    if (transportType != TransportType.serial) {
      throw "Invalid transport type, expected Serial";
    }

    switch (e) {
      case Endpoint.versions:
      case Endpoint.temperatures:
        return _serialOneShotRead(e, timeout);
      case Endpoint.requestedState:
        throw UnsupportedError(
          'Endpoint ${e.name} has no serial response frame',
        );
      case Endpoint.setTime:
      case Endpoint.shotDirectory:
        throw UnsupportedError('Endpoint ${e.name} has no serial read path');
      case Endpoint.readFromMMR:
        throw UnsupportedError('MMR reads require address correlation');
      case Endpoint.writeToMMR:
        throw UnsupportedError('Endpoint ${e.name} is write-only');
      case Endpoint.shotMapRequest:
      case Endpoint.deleteShotRange:
        throw UnsupportedError('Endpoint ${e.name} has no serial read path');
      case Endpoint.fwMapRequest:
        return _latestSerialFrame(e, fwMapRequest, timeout);
      case Endpoint.shotSettings:
        return _latestSerialFrame(e, shotSettings, timeout);
      case Endpoint.deprecatedShotDesc:
        throw UnsupportedError('Endpoint ${e.name} has no serial read path');
      case Endpoint.shotSample:
        return _latestSerialFrame(e, shotSample, timeout);
      case Endpoint.bengleShotSample:
        return _latestSerialFrame(e, bengleShotSample, timeout);
      case Endpoint.estimator:
        return _latestSerialFrame(e, _estimatorSubject, timeout);
      case Endpoint.stateInfo:
        return _latestSerialFrame(e, state, timeout);
      case Endpoint.calibration:
        return _latestSerialFrame(e, _calibrationSubject, timeout);
      case Endpoint.headerWrite:
      case Endpoint.frameWrite:
        throw UnsupportedError('Endpoint ${e.name} is write-only');
      case Endpoint.waterLevels:
        return _latestSerialFrame(e, waterLevels, timeout);
    }
  }

  Future<ByteData> _latestSerialFrame(
    Endpoint endpoint,
    Stream<ByteData> frames,
    Duration timeout,
  ) async {
    final response = StreamIterator(frames);
    try {
      final received = await response.moveNext().timeout(
        timeout,
        onTimeout: () =>
            throw EndpointUnavailableException(endpoint.name, timeout),
      );
      if (!received) throw StateError('No element');
      return response.current;
    } finally {
      await response.cancel();
    }
  }

  void recordLocalShotSettings(ByteData data) {
    _localShotSettings = Uint8List.fromList(data.buffer.asUint8List());
    _shotSettingsSubject.add(data);
  }

  Future<ByteData> _serialOneShotRead(
    Endpoint endpoint,
    Duration timeout,
  ) async {
    final representation = endpoint.representation;
    final stopwatch = Stopwatch()..start();
    Duration remainingBudget() {
      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException(
          'Serial $representation response timed out',
          timeout,
        );
      }
      return remaining;
    }

    final response = _serialResponses.register(representation, timeout);
    Object? failure;
    try {
      await (_transport as SerialTransport)
          .writeCommand('<+$representation>')
          .timeout(remainingBudget());
      return await response;
    } catch (error, stackTrace) {
      failure = error;
      _serialResponses.fail(representation, error, stackTrace);
      try {
        await response;
      } catch (_) {}
      rethrow;
    } finally {
      _serialResponses.remove(representation);
      final cleanup = (_transport as SerialTransport).writeCommand(
        '<-$representation>',
      );
      try {
        await cleanup.timeout(remainingBudget());
      } catch (error, stackTrace) {
        if (error is TimeoutException && stopwatch.elapsed >= timeout) {
          unawaited(
            cleanup.catchError((Object cleanupError, StackTrace cleanupStack) {
              _log.warning(
                'Failed to unsubscribe from serial $representation',
                cleanupError,
                cleanupStack,
              );
            }),
          );
        }
        if (failure == null) {
          Error.throwWithStackTrace(error, stackTrace);
        }
        _log.warning(
          'Failed to unsubscribe from serial $representation',
          error,
          stackTrace,
        );
      }
    }
  }

  /// Rationale and transport constraints: `doc/AI_BLE_NOTES.md`, "Firmware
  /// Update: Erase/Verify Poll Fallback".
  Future<ByteData> readFwMapRequestFresh() async {
    final t = _transport;
    if (transportType == TransportType.serial && t is SerialTransport) {
      // The subject replays its current value, so skip one - but only when it
      // holds one, or the first poll of a connection swallows the frame it
      // provoked.
      final source = _fwMapRequestSubject.valueOrNull != null
          ? fwMapRequest.skip(1)
          : fwMapRequest;
      final next = source.first.timeout(_firmwareMapPollReadTimeout);
      next.ignore();
      await t.writeCommand('<+${Endpoint.fwMapRequest.representation}>');
      return next;
    }
    if (transportType == TransportType.ble) {
      if (_firmwareMapReadUnavailable) {
        throw const GattAttributeUnavailableException(
          operation: 'read',
          path: 'fwMapRequest',
        );
      }
      try {
        return await _bleRead(
          Endpoint.fwMapRequest,
          timeout: _firmwareMapPollReadTimeout,
        );
      } on GattAttributeUnavailableException {
        _firmwareMapReadUnavailable = true;
        rethrow;
      }
    }
    return read(Endpoint.fwMapRequest);
  }

  Future<void> write(
    LogicalEndpoint endpoint,
    Uint8List data, {
    bool retryOnTimeout = true,
  }) async {
    if (await _transport.connectionState.first !=
        device.ConnectionState.connected) {
      throw const DeviceNotConnectedException.machine();
    }
    var retried = false;
    while (true) {
      try {
        _log.fine('about to write to ${endpoint.name}');
        _log.fine(
          'payload: ${data.map((el) => el.toRadixString(16).padLeft(2, '0')).join(' ')}',
        );

        switch (transportType) {
          case TransportType.ble:
            if (endpoint.uuid == null) {
              throw StateError(
                'UnifiedDe1Transport.write: endpoint ${endpoint.name} has no BLE wire support',
              );
            }
            await _bleWrite(endpoint, data, false);
            break;
          case TransportType.serial:
            if (endpoint.representation == null) {
              throw StateError(
                'UnifiedDe1Transport.write: endpoint ${endpoint.name} has no serial wire support',
              );
            }
            await _serialWrite(endpoint, data);
            break;
          default:
            throw ("Unknown transport type: $transportType");
        }
        return;
      } catch (e, st) {
        if (_isBleTimeout(e) && retryOnTimeout && !retried) {
          retried = true;
          if (await _handleBleTimeout(e, st)) {
            _log.info('Retrying write to ${endpoint.name} after reconnect');
            continue;
          }
        }
        if (e is TimeoutException) {
          _log.warning('write to ${endpoint.name} timed out', e, st);
        } else {
          _log.severe("failed to write", e, st);
        }
        rethrow;
      }
    }
  }

  Future<void> writeWithResponse(
    LogicalEndpoint endpoint,
    Uint8List data, {
    void Function()? beforeDispatch,
    void Function()? beforeSerialEnqueue,
    bool retryOnTimeout = true,
    bool Function()? shouldRetryAfterRecovery,
  }) async {
    if (await _transport.connectionState.first !=
        device.ConnectionState.connected) {
      throw const DeviceNotConnectedException.machine();
    }
    var retried = false;
    while (true) {
      try {
        _log.fine('about to write to ${endpoint.name}');
        if (endpoint != Endpoint.writeToMMR) {
          _log.fine(
            'payload: ${data.map((el) => el.toRadixString(16).padLeft(2, '0')).join(' ')}',
          );
        }
        switch (transportType) {
          case TransportType.ble:
            if (endpoint.uuid == null) {
              throw StateError(
                'UnifiedDe1Transport.writeWithResponse: endpoint ${endpoint.name} has no BLE wire support',
              );
            }
            if (beforeDispatch != null) {
              await _bleWriteGuarded(endpoint, data, beforeDispatch);
            } else {
              await _bleWrite(endpoint, data, true);
            }
            break;
          case TransportType.serial:
            if (endpoint.representation == null) {
              throw StateError(
                'UnifiedDe1Transport.writeWithResponse: endpoint ${endpoint.name} has no serial wire support',
              );
            }
            beforeSerialEnqueue?.call();
            if (beforeDispatch != null) {
              await _serialWriteGuarded(endpoint, data, beforeDispatch);
            } else {
              await _serialWrite(endpoint, data);
            }
            break;
          default:
            throw ("Unknown transport type: $transportType");
        }
        return;
      } catch (e, st) {
        if (_isBleTimeout(e) && retryOnTimeout && !retried) {
          retried = true;
          if (await _handleBleTimeout(e, st)) {
            if (shouldRetryAfterRecovery != null &&
                !shouldRetryAfterRecovery()) {
              _log.warning(
                'Not retrying write to ${endpoint.name} after reconnect: '
                'session changed',
              );
              rethrow;
            }
            _log.info('Retrying write to ${endpoint.name} after reconnect');
            continue;
          }
        }
        if (e is TimeoutException) {
          _log.warning(
            'writeWithResponse to ${endpoint.name} timed out',
            e,
            st,
          );
        } else {
          _log.severe("failed to write", e, st);
        }
        rethrow;
      }
    }
  }

  bool _isBleTimeout(Object error) {
    return transportType == TransportType.ble && error is BleTimeoutException;
  }

  Future<bool> _handleBleTimeout(Object error, StackTrace st) async {
    _log.warning('BLE write timed out, attempting reconnect');
    _recovering = true;
    final token = ++_recoveryToken;
    onSessionRecoveryStarted?.call(token);
    final restoreBengleShotSample = _bengleShotSampleEnabled;
    final restoreEstimator = _estimatorFoundOnLink;
    try {
      _notificationGeneration++;
      clearRawStateInfoEvidence();
      for (final subject in [
        _stateSubject,
        _shotSampleSubject,
        _shotSettingsSubject,
        _waterLevelsSubject,
        _fwMapRequestSubject,
        _bengleShotSampleSubject,
      ]) {
        if (!subject.isClosed) subject.add(null);
      }
      _clearEstimatorSample();
      await _transport.disconnect();
      await _transport.connect();
      await _bleConnect();
      if (restoreBengleShotSample) {
        await subscribeBengleShotSample();
      }
      if (restoreEstimator) {
        final estimatorLive = await subscribeEstimator();
        if (!estimatorLive) _clearEstimatorSample();
      }
      _log.info('BLE reconnect successful after timeout');
      onSessionRecovered?.call(token);
      return true;
    } catch (reconnectError) {
      _log.severe('BLE reconnect failed, disconnecting', reconnectError);
      _recovering = false;
      _setEstimatorAvailable(false);
      try {
        _transport.disconnect();
      } catch (e, st) {
        _log.fine('transport.disconnect() during BLE recovery failed', e, st);
      }
      return false;
    } finally {
      _recovering = false;
    }
  }

  String _serialCommand(LogicalEndpoint e, Uint8List data) {
    if (e == Endpoint.writeToMMR && data.length > 20) {
      throw ArgumentError.value(
        data.length,
        'data.length',
        'must not exceed 20',
      );
    }
    final frame = e == Endpoint.writeToMMR && data.length < 20
        ? (Uint8List(20)..setAll(0, data))
        : data;
    final payload = frame
        .map((e) => e.toRadixString(16).padLeft(2, '0'))
        .join('');
    return '<${e.representation!}>$payload';
  }

  Future<void> _serialWrite(LogicalEndpoint e, Uint8List data) async {
    if (_transport is! SerialTransport) {
      throw "Invalid transport type, expected Serial";
    }
    await _transport.writeCommand(_serialCommand(e, data));
  }

  Future<void> _serialWriteGuarded(
    LogicalEndpoint e,
    Uint8List data,
    void Function() beforeDispatch,
  ) async {
    final transport = _transport;
    if (transport is! SerialTransport) {
      throw "Invalid transport type, expected Serial";
    }
    if (transport is! GuardedSerialTransport) {
      throw UnsupportedError(
        'Transport does not support guarded serial writes',
      );
    }
    await transport.writeCommandGuarded(
      _serialCommand(e, data),
      beforeDispatch: beforeDispatch,
    );
  }

  Future<void> _bleWrite(
    LogicalEndpoint e,
    Uint8List data,
    bool withResponse,
  ) async {
    if (_transport is! BLETransport) {
      throw "Invalid transport type, expected BLE";
    }

    await _transport.write(
      de1ServiceUUID,
      e.uuid!,
      data,
      withResponse: withResponse,
    );
  }

  Future<void> _bleWriteGuarded(
    LogicalEndpoint e,
    Uint8List data,
    void Function() beforeDispatch,
  ) async {
    if (_transport is! BLETransport) {
      throw "Invalid transport type, expected BLE";
    }

    await _transport.writeGuarded(
      de1ServiceUUID,
      e.uuid!,
      data,
      beforeDispatch: beforeDispatch,
    );
  }
}
