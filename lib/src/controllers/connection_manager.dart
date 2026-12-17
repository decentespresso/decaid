import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:collection/collection.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/connection/attach_reconnect_coordinator.dart';
import 'package:reaprime/src/controllers/connection/connection_attempt_policy.dart';
import 'package:reaprime/src/controllers/connection/connection_selection_session.dart';
import 'package:reaprime/src/controllers/connection/disconnect_expectations.dart';
import 'package:reaprime/src/controllers/connection/disconnect_supervisor.dart';
import 'package:reaprime/src/controllers/connection/policy_resolver.dart';
import 'package:reaprime/src/controllers/connection/scale_watch.dart';
import 'package:reaprime/src/controllers/connection/scan_orchestrator.dart';
import 'package:reaprime/src/controllers/connection/scan_report_builder.dart';
import 'package:reaprime/src/controllers/connection/status_publisher.dart';
import 'package:reaprime/src/controllers/connection_error.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/grinder_controller.dart';
import 'package:reaprime/src/controllers/remembered_devices_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/transport/ble_connect_exception.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_virtual_scale.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/adapter_state.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_identity.dart';
import 'package:reaprime/src/models/device/device_attach_notifier.dart';
import 'package:reaprime/src/models/device/device_scanner.dart';
import 'package:reaprime/src/models/device/grinder_device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/scale_preference.dart';
import 'package:reaprime/src/models/device/scan_filter.dart';
import 'package:reaprime/src/models/device/simulated_device.dart';
import 'package:reaprime/src/models/device/usb_attach_probe.dart';
import 'package:reaprime/src/models/scan_report.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:rxdart/rxdart.dart';

enum ConnectionPhase {
  idle,
  scanning,
  connectingMachine,
  connectingScale,
  ready,
}

enum AmbiguityReason { machinePicker, scalePicker }

enum ConnectionIntent {
  automatic,
  explicitDiscovery,
  adapterRecovery,
  scaleRecovery,
}

class TransportCondition {
  final TransportType transportType;
  final Set<DeviceType> affectedDeviceTypes;
  final ConnectionError connectionError;

  const TransportCondition({
    required this.transportType,
    required this.affectedDeviceTypes,
    required this.connectionError,
  });
}

class _MachineConnectAttempt {
  _MachineConnectAttempt({
    required this.machine,
    required this.session,
    required this.scanOwned,
  });

  final De1Interface machine;
  final ConnectionSelectionSession? session;
  final bool scanOwned;
  bool invalidated = false;
  bool sourcePending = true;
  bool cleanupHandled = false;
  bool linkRetired = false;
  final List<_MachineConnectAttempt> deferredRetirements = [];

  TransportType get transportType => machine.transportType;
}

class _ScaleConnectAttempt {
  _ScaleConnectAttempt({
    required this.scale,
    required this.session,
    required this.scanOwned,
  });

  final Scale scale;
  final ConnectionSelectionSession? session;
  final bool scanOwned;
  bool invalidated = false;
  bool sourcePending = true;
  bool cleanupHandled = false;
  bool linkRetired = false;
  final List<_ScaleConnectAttempt> deferredRetirements = [];

  String get deviceId => scale.deviceId;

  TransportType get transportType => scale.transportType;
}

class ConnectionStatus {
  final ConnectionPhase phase;
  final List<De1Interface> foundMachines;
  final List<Scale> foundScales;
  final AmbiguityReason? pendingAmbiguity;
  final ConnectionError? error;
  final ConnectionIntent intent;
  final TransportType? activeTargetTransport;
  final List<TransportCondition> conditions;

  const ConnectionStatus({
    this.phase = ConnectionPhase.idle,
    this.foundMachines = const [],
    this.foundScales = const [],
    this.pendingAmbiguity,
    this.error,
    this.intent = ConnectionIntent.automatic,
    this.activeTargetTransport,
    this.conditions = const [],
  });

  ConnectionStatus copyWith({
    ConnectionPhase? phase,
    List<De1Interface>? foundMachines,
    List<Scale>? foundScales,
    AmbiguityReason? Function()? pendingAmbiguity,
    ConnectionError? Function()? error,
    ConnectionIntent? intent,
    TransportType? Function()? activeTargetTransport,
    List<TransportCondition>? conditions,
  }) {
    return ConnectionStatus(
      phase: phase ?? this.phase,
      foundMachines: foundMachines ?? this.foundMachines,
      foundScales: foundScales ?? this.foundScales,
      pendingAmbiguity: pendingAmbiguity != null
          ? pendingAmbiguity()
          : this.pendingAmbiguity,
      error: error != null ? error() : this.error,
      intent: intent ?? this.intent,
      activeTargetTransport: activeTargetTransport != null
          ? activeTargetTransport()
          : this.activeTargetTransport,
      conditions: conditions ?? this.conditions,
    );
  }
}

class ConnectionManager {
  final DeviceScanner deviceScanner;
  final De1Controller de1Controller;
  final ScaleController scaleController;
  final GrinderController grinderController;
  final AuxiliaryScaleRegistry auxiliaryScaleRegistry;
  final SettingsController settingsController;

  final RememberedDevicesController? rememberedDevices;

  final _log = Logger('ConnectionManager');

  final StatusPublisher _statusPublisher = StatusPublisher();

  final BehaviorSubject<ScanReport> _scanReportSubject = BehaviorSubject();

  Stream<ConnectionStatus> get status => _statusPublisher.stream;
  ConnectionStatus get currentStatus => _statusPublisher.current;

  ScanReport? get lastScanReport => _scanReportSubject.valueOrNull;

  Stream<ScanReport> get scanReportStream => _scanReportSubject.stream;

  bool _isConnecting = false;
  bool _isConnectingMachine = false;
  bool _isConnectingScale = false;
  _MachineConnectAttempt? _machineAttempt;
  _ScaleConnectAttempt? _scaleAttempt;
  final List<_MachineConnectAttempt> _quarantinedMachineAttempts = [];
  final List<_ScaleConnectAttempt> _quarantinedScaleAttempts = [];

  void _invalidateMachineAttempt([_MachineConnectAttempt? expected]) {
    final current = _machineAttempt;
    if (current == null ||
        current.invalidated ||
        (expected != null && !identical(current, expected))) {
      return;
    }
    current.invalidated = true;
    if (current.sourcePending) {
      de1Controller.invalidatePendingConnectionAttempt();
    }
    _machineAttempt = null;
    _isConnectingMachine = false;
  }

  void _invalidateScaleAttempt([_ScaleConnectAttempt? expected]) {
    final current = _scaleAttempt;
    if (current == null ||
        current.invalidated ||
        (expected != null && !identical(current, expected))) {
      return;
    }
    current.invalidated = true;
    if (current.sourcePending) {
      scaleController.invalidatePendingConnectionAttempt();
    }
    _scaleAttempt = null;
    _isConnectingScale = false;
  }

  void _releaseMachineAttempt(_MachineConnectAttempt attempt) {
    if (!identical(_machineAttempt, attempt)) return;
    _machineAttempt = null;
    _isConnectingMachine = false;
  }

  void _releaseScaleAttempt(_ScaleConnectAttempt attempt) {
    if (identical(_scaleAttempt, attempt)) {
      _scaleAttempt = null;
      _isConnectingScale = false;
    }
    if (identical(_primaryScaleClaims[attempt.deviceId], attempt)) {
      _primaryScaleClaims.remove(attempt.deviceId);
    }
  }

  Future<void> _retireInvalidatedMachine(_MachineConnectAttempt attempt) async {
    if (!attempt.invalidated ||
        attempt.sourcePending ||
        attempt.cleanupHandled) {
      return;
    }
    attempt.cleanupHandled = true;
    if (!await _retireMachine(attempt) &&
        !_quarantinedMachineAttempts.contains(attempt)) {
      _quarantinedMachineAttempts.add(attempt);
    }
  }

  Future<void> _retireInvalidatedScale(_ScaleConnectAttempt attempt) async {
    if (!attempt.invalidated ||
        attempt.sourcePending ||
        attempt.cleanupHandled) {
      return;
    }
    attempt.cleanupHandled = true;
    if (!await _retireScale(attempt) &&
        !_quarantinedScaleAttempts.contains(attempt)) {
      _quarantinedScaleAttempts.add(attempt);
    }
  }

  Future<void> _resolveDeferredMachine(_MachineConnectAttempt attempt) async {
    if (attempt.sourcePending || attempt.deferredRetirements.isEmpty) return;
    final deferredRetirements = List.of(attempt.deferredRetirements);
    attempt.deferredRetirements.clear();
    final adopted = await de1Controller.de1.first;
    var resolvedLink =
        attempt.linkRetired ||
        (!attempt.invalidated && identical(adopted, attempt.machine));
    for (final deferred in deferredRetirements) {
      if (resolvedLink) continue;
      if (await _retireMachine(deferred)) {
        resolvedLink = deferred.linkRetired;
      } else if (!_quarantinedMachineAttempts.contains(deferred)) {
        _quarantinedMachineAttempts.add(deferred);
      }
    }
  }

  Future<void> _resolveDeferredScale(_ScaleConnectAttempt attempt) async {
    if (attempt.sourcePending || attempt.deferredRetirements.isEmpty) return;
    final deferredRetirements = List.of(attempt.deferredRetirements);
    attempt.deferredRetirements.clear();
    Scale? adopted;
    try {
      adopted = scaleController.connectedScale();
    } catch (_) {}
    var resolvedLink =
        attempt.linkRetired ||
        (!attempt.invalidated && identical(adopted, attempt.scale));
    for (final deferred in deferredRetirements) {
      if (resolvedLink) continue;
      if (await _retireScale(deferred)) {
        resolvedLink = deferred.linkRetired;
      } else if (!_quarantinedScaleAttempts.contains(deferred)) {
        _quarantinedScaleAttempts.add(deferred);
      }
    }
  }

  Future<void> _retryQuarantinedRetirements() async {
    for (final attempt in List.of(_quarantinedMachineAttempts)) {
      if (await _retireMachine(attempt)) {
        _quarantinedMachineAttempts.remove(attempt);
      }
    }
    for (final attempt in List.of(_quarantinedScaleAttempts)) {
      if (await _retireScale(attempt)) {
        _quarantinedScaleAttempts.remove(attempt);
      }
    }
  }

  Future<bool> _retireMachine(_MachineConnectAttempt attempt) async {
    final machine = attempt.machine;
    try {
      final adopted = await de1Controller.de1.first;
      final replacement = _machineAttempt;
      final sameLinkReplacement =
          replacement != null &&
          !identical(replacement, attempt) &&
          machine.transportType == TransportType.ble &&
          replacement.transportType == machine.transportType &&
          replacement.machine.deviceId == machine.deviceId;
      final sameLinkAdopted =
          adopted != null &&
          !identical(adopted, machine) &&
          adopted.deviceId == machine.deviceId &&
          adopted.transportType == machine.transportType;
      if (sameLinkReplacement || sameLinkAdopted) {
        if (sameLinkReplacement && !sameLinkAdopted) {
          replacement.deferredRetirements.add(attempt);
        }
        _log.info(
          'Deferred retirement (same-link replacement): ${machine.deviceId}',
        );
        return true;
      }
      markExpectingDisconnect(machine.deviceId);
      await machine.disconnect();
      attempt.linkRetired = true;
      de1Controller.retireConnectedDevice(machine);
      return true;
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to retire stale machine ${machine.deviceId}',
        error,
        stackTrace,
      );
      _emit(
        _buildConnectError(
          kind: ConnectionErrorKind.machineConnectFailed,
          deviceId: machine.deviceId,
          deviceName: machine.name,
          message: 'Failed to retire stale machine ${machine.name}.',
          exception: error,
        ),
      );
      return false;
    }
  }

  Future<bool> _retireScale(_ScaleConnectAttempt attempt) async {
    final scale = attempt.scale;
    try {
      final replacement = _scaleAttempt;
      Scale? adopted;
      try {
        adopted = scaleController.connectedScale();
      } catch (_) {}
      final sameLinkReplacement =
          replacement != null &&
          !identical(replacement, attempt) &&
          scale.transportType == TransportType.ble &&
          replacement.transportType == scale.transportType &&
          replacement.deviceId == scale.deviceId;
      final sameLinkAdopted =
          adopted != null &&
          !identical(adopted, scale) &&
          adopted.deviceId == scale.deviceId &&
          adopted.transportType == scale.transportType;
      if (sameLinkReplacement || sameLinkAdopted) {
        if (sameLinkReplacement && !sameLinkAdopted) {
          replacement.deferredRetirements.add(attempt);
        }
        _log.info(
          'Deferred retirement (same-link replacement): ${scale.deviceId}',
        );
        return true;
      }
      await _disconnectPrimaryScale(scale);
      attempt.linkRetired = true;
      scaleController.retireConnectedScale(scale);
      return true;
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to retire stale scale ${scale.deviceId}',
        error,
        stackTrace,
      );
      _emit(
        _buildConnectError(
          kind: ConnectionErrorKind.scaleConnectFailed,
          deviceId: scale.deviceId,
          deviceName: scale.name,
          message: 'Failed to retire stale scale ${scale.name}.',
          exception: error,
        ),
      );
      return false;
    }
  }

  Future<void> _connectMachineSource(_MachineConnectAttempt attempt) async {
    try {
      await de1Controller.connectToDe1(attempt.machine);
    } finally {
      attempt.sourcePending = false;
      await _retireInvalidatedMachine(attempt);
      if (attempt.invalidated) await _resolveDeferredMachine(attempt);
    }
  }

  Future<void> _connectScaleSource(_ScaleConnectAttempt attempt) async {
    try {
      await scaleController.connectToScale(attempt.scale);
    } finally {
      attempt.sourcePending = false;
      await _retireInvalidatedScale(attempt);
      if (attempt.invalidated) {
        _releaseScaleAttempt(attempt);
        await _resolveDeferredScale(attempt);
      }
    }
  }

  final Map<String, _ScaleConnectAttempt> _primaryScaleClaims = {};
  bool _activeScaleOnlyScan = false;
  bool _shuttingDown = false;
  Future<void>? _shutdownFuture;
  int _activeConnectionWork = 0;
  Completer<void>? _connectionWorkDone;
  final DeviceOperationAdmission? _admission;
  ConnectionSelectionSession? _selectionSession;
  List<GrinderDevice> _pendingPreferredGrinders = const [];

  int _explicitScanGeneration = 0;

  final Duration _connectTimeout;

  bool get _machineConnected => _disconnectSupervisor.isMachineConnected;
  bool get _scaleConnected => _disconnectSupervisor.isScaleConnected;
  bool _scaleSleepRequested = false;
  bool _scaleScanTeardownUnconfirmed = false;
  bool get _scaleReconnectBlockedByPowerMode =>
      _scaleSleepRequested ||
      (settingsController.scalePowerMode == ScalePowerMode.disconnect &&
          _latestMachineState == MachineState.sleeping);

  void markScaleSleeping(String deviceId) {
    _scaleSleepRequested = true;
    markExpectingDisconnect(deviceId);
    _pauseScaleReconnectForPowerMode();
  }

  late final DisconnectSupervisor _disconnectSupervisor;
  late final ScanOrchestrator _scanOrchestrator;
  late final ScaleWatch _scaleWatch;
  String? _observedPreferredScaleId;
  Future<void>? _scalePreferenceRefresh;

  StreamSubscription<AdapterState>? _adapterSub;
  AttachReconnectCoordinator? _attachReconnectCoordinator;

  bool _usbAttachLatched = false;
  bool _automaticMachineAttemptSuperseded = false;
  bool _resumeAutomaticAfterUsbAttach = false;

  bool get _activeAutomaticMachineAttempt =>
      _isConnecting &&
      !_activeScaleOnlyScan &&
      !_attachProbeInFlight &&
      (currentStatus.intent == ConnectionIntent.automatic ||
          currentStatus.intent == ConnectionIntent.adapterRecovery);

  final DisconnectExpectations _disconnectExpectations =
      DisconnectExpectations();

  Completer<void>? _queuedScaleOnly;
  bool _queuedScaleOnlyWakeRecovery = false;

  Completer<void>? _queuedExplicitScan;
  Timer? _postWakeScaleLease;
  Future<void> Function()? _queuedScanOnly;
  ConnectionAttemptPolicy _queuedExplicitPolicy =
      ConnectionAttemptPolicy.explicitScan;
  bool _adapterRecoveryQueued = false;
  bool _adapterRecoveryNeeded = false;
  int _adapterRecoveryEpoch = 0;
  AdapterState? _lastAdapterState;
  Timer? _adapterRecoveryTimer;

  @visibleForTesting
  Duration adapterRecoveryDebounce = const Duration(seconds: 1);

  Timer? _deferredScaleScan;

  Timer? _preferredScaleReconnect;

  int _scaleReconnectFailures = 0;

  Duration _scaleReconnectBackoff(int failures) {
    final multiplier = (1 << failures).clamp(1, 12);
    final delay = scaleReconnectBaseDelay * multiplier;
    const cap = Duration(seconds: 60);
    return delay > cap ? cap : delay;
  }

  @visibleForTesting
  Duration scaleReconnectBaseDelay = const Duration(seconds: 5);

  bool _machineRecoveryActive = false;
  Timer? _machineReconnect;
  int _machineReconnectFailures = 0;

  @visibleForTesting
  Duration machineReconnectBaseDelay = const Duration(seconds: 5);

  Duration get _machineReconnectBackoff {
    final multiplier = (1 << _machineReconnectFailures).clamp(1, 12);
    final delay = machineReconnectBaseDelay * multiplier;
    const cap = Duration(seconds: 60);
    return delay > cap ? cap : delay;
  }

  MachineState? _latestMachineState;
  StreamSubscription<MachineSnapshot>? _machineSnapshotSub;

  @visibleForTesting
  Duration snapshotStalenessTimeout = const Duration(seconds: 10);

  Timer? _stateWatchdog;
  int _watchdogGeneration = 0;

  @visibleForTesting
  int snapshotStalenessReconnects = 0;

  bool _earlyStopFired = false;

  @visibleForTesting
  Duration deferredScaleScanDelay = const Duration(seconds: 3);

  bool get supportsBackgroundScaleWatch {
    if (!deviceScanner.supportsBackgroundWatch) return false;
    final preferredScaleId = settingsController.preferredScaleId;
    if (preferredScaleId == usbHdsScalePreference) return false;
    if (preferredScaleId == null) return true;
    final discoveredScale = deviceScanner.devices
        .whereType<Scale>()
        .firstWhereOrNull((scale) => scale.deviceId == preferredScaleId);
    final transportType =
        discoveredScale?.transportType ??
        rememberedDevices?.remembered
            .where((device) => device.id == preferredScaleId)
            .firstOrNull
            ?.transportType;
    return transportType != TransportType.serial &&
        transportType != TransportType.wifi;
  }

  bool get shouldRetryPreferredScale => _shouldRetryPreferredScale();
  bool get scaleReconnectBlockedByPowerMode =>
      _scaleReconnectBlockedByPowerMode;
  int get scaleReconnectFailures => _scaleReconnectFailures;
  bool get scaleReconnectScheduled => _preferredScaleReconnect != null;
  Map<String, Object?> get scaleWatchDiagnostics => _scaleWatch.diagnostics;
  bool get stateWatchdogActive => _stateWatchdog != null;
  int get diagnosticSnapshotStalenessReconnects => snapshotStalenessReconnects;
  DeviceOperationAdmission? get admission => _admission;

  ConnectionManager({
    required this.deviceScanner,
    required this.de1Controller,
    required this.scaleController,
    GrinderController? grinderController,
    AuxiliaryScaleRegistry? auxiliaryScaleRegistry,
    required this.settingsController,
    this.rememberedDevices,
    this._admission,
    Duration deviceAttachSettleDelay = const Duration(milliseconds: 500),
    Duration? connectTimeout,
  }) : grinderController = grinderController ?? GrinderController(),
       auxiliaryScaleRegistry =
           auxiliaryScaleRegistry ?? AuxiliaryScaleRegistry(),
       _connectTimeout =
           connectTimeout ??
           (Platform.isLinux
               ? const Duration(seconds: 60)
               : const Duration(seconds: 30)) {
    _disconnectSupervisor = DisconnectSupervisor(
      machineStream: de1Controller.de1,
      scaleStream: scaleController.connectionState,
      statusPublisher: _statusPublisher,
      expectations: _disconnectExpectations,
      isConnectingMachine: () => _isConnectingMachine,
      isConnectingScale: () => _isConnectingScale,
      scaleLastConnectedId: () => scaleController.lastConnectedDeviceId,
      preferredScaleId: () => settingsController.preferredScaleId,
      onMachineConnected: _handleMachineConnected,
      onMachineDisconnected: _handleMachineDisconnected,
      onUnexpectedMachineDisconnect: _startMachineRecovery,
      onScaleConnected: _cancelScaleReacquisition,
      onScaleDisconnected: _handleScaleDisconnected,
    );
    _scaleWatch = ScaleWatch(
      scanner: deviceScanner,
      shouldWatch: () =>
          supportsBackgroundScaleWatch &&
          _scalePreferenceRefresh == null &&
          !_isConnecting &&
          _shouldRetryPreferredScale() &&
          _disconnectSupervisor.latestMachine is! BengleInterface,
      preferredScaleId: () => settingsController.preferredScaleId,
      connectScale: _connectScaleFromWatch,
      onWatchUnavailable: _maybeSchedulePreferredScaleReconnect,
    );
    _observedPreferredScaleId = settingsController.preferredScaleId;
    settingsController.addListener(_onSettingsChanged);
    _scanOrchestrator = ScanOrchestrator(
      scanner: deviceScanner,
      statusPublisher: _statusPublisher,
      connectMachineTracked: _connectMachineTracked,
      connectScaleTracked: _connectScaleTrackedGated,
      isMachineConnected: () => _machineConnected,
      isScaleConnected: () => _scaleConnected,
    );
    _listenForAdapter();
    final attachNotifier = deviceScanner is DeviceAttachNotifier
        ? deviceScanner as DeviceAttachNotifier
        : null;
    _attachReconnectCoordinator = attachNotifier == null
        ? null
        : AttachReconnectCoordinator(
            attachEvents: attachNotifier.deviceAttached,
            settleDelay: deviceAttachSettleDelay,
            shouldAttempt: _shouldAttemptAttachReconnect,
            attempt: _attemptAttachReconnect,
            recover: _ensureMachineRecoveryArmed,
            onLatched: _onUsbAttachLatched,
            onSettled: _onUsbAttachSettled,
          );
  }

  bool _shouldAttemptAttachReconnect() {
    if (_shuttingDown) return false;
    if (_machineConnected && !_automaticMachineAttemptSuperseded) return false;
    if (_attachProbe != null) return true;
    final preferredMachineId = settingsController.preferredMachineId;
    return preferredMachineId != null && preferredMachineId.isNotEmpty;
  }

  UsbAttachProbe? get _attachProbe =>
      deviceScanner is UsbAttachProbe ? deviceScanner as UsbAttachProbe : null;

  bool _pendingAttachAttempt = false;
  DeviceAttachedEvent? _pendingAttachEvent;
  bool _attachProbeInFlight = false;

  void _onUsbAttachLatched() {
    _usbAttachLatched = true;
    // Preserve an already-recorded replay obligation: a second attach may
    // latch while the first attach's probe is in flight, when the ambient
    // automatic state is false, and must not clear the interrupted
    // automatic attempt's right to resume.
    _resumeAutomaticAfterUsbAttach =
        _resumeAutomaticAfterUsbAttach ||
        _machineRecoveryActive ||
        _machineReconnect != null ||
        _activeAutomaticMachineAttempt;
    if (_machineReconnect != null) {
      _machineReconnect?.cancel();
      _machineReconnect = null;
      if (_machineReconnectFailures > 0) {
        // A pending timer already counted its backoff tier; no attempt ran,
        // so undo the tier so the rescheduled attempt keeps the same delay.
        _machineReconnectFailures--;
      }
    }
    if (_activeAutomaticMachineAttempt) {
      _automaticMachineAttemptSuperseded = true;
      _explicitScanGeneration++;
      deviceScanner.stopScan();
    }
  }

  void _onUsbAttachSettled() {
    unawaited(_completeUsbAttachLifecycle());
  }

  Future<void> _completeUsbAttachLifecycle() async {
    if (_pendingAttachAttempt) return;
    _usbAttachLatched = false;
    _automaticMachineAttemptSuperseded = false;
    if (_machineConnected) {
      _resumeAutomaticAfterUsbAttach = false;
      return;
    }
    if (_machineRecoveryActive) {
      // Recovery may have been armed during the probe (e.g. a failed attach
      // machine) while scheduling was gated by the latch, or suspended at
      // latch time; either way the timer must be (re)armed now that the
      // latch gate is gone.
      _resumeAutomaticAfterUsbAttach = false;
      _maybeScheduleMachineReconnect();
      return;
    }
    if (!_resumeAutomaticAfterUsbAttach) return;
    _resumeAutomaticAfterUsbAttach = false;
    _log.info(
      'USB attach resolved without adoption; resuming automatic '
      'machine selection',
    );
    await _attemptAutomaticConnect();
  }

  Future<bool> _releaseSupersededAutomaticMachine() async {
    if (!_automaticMachineAttemptSuperseded) return false;
    _automaticMachineAttemptSuperseded = false;
    if (!_machineConnected) return false;
    _log.info(
      'USB attach superseded automatic machine connect; releasing '
      '${_disconnectSupervisor.latestMachine?.deviceId}',
    );
    await disconnectMachine();
    return true;
  }

  Future<bool> _attemptAttachReconnect(DeviceAttachedEvent event) async {
    if (_shuttingDown) return true;
    if (_machineConnected && !_automaticMachineAttemptSuperseded) return true;
    if (_attachProbe == null) {
      _completeUsbAttachLifecycle();
      return _attemptAutomaticConnect();
    }
    if (_isConnecting) {
      _pendingAttachEvent = event;
      _pendingAttachAttempt = true;
      final intent = currentStatus.intent;
      if (intent == ConnectionIntent.automatic ||
          intent == ConnectionIntent.adapterRecovery) {
        _explicitScanGeneration++;
        deviceScanner.stopScan();
      }
      return true;
    }
    final handled = await _runConnect(
      scaleOnly: false,
      policy: ConnectionAttemptPolicy.automatic,
      attachEvent: event,
    );
    if (!handled && settingsController.preferredMachineId != null) {
      _resumeAutomaticAfterUsbAttach = false;
      unawaited(_completeUsbAttachLifecycle());
      return _attemptAutomaticConnect();
    }
    // Do not await the resume replay here: the coordinator releases its
    // in-flight guard when this attempt returns, so a second USB attach
    // during the resumed scan must be able to latch again.
    unawaited(_completeUsbAttachLifecycle());
    return true;
  }

  Future<bool> _attemptAutomaticConnect() async {
    _machineReconnect?.cancel();
    _machineReconnect = null;
    _machineReconnectFailures = 0;
    try {
      await connect();
    } catch (e, st) {
      _log.fine('Attach-triggered connect failed', e, st);
    }
    return _machineConnected;
  }

  Future<bool> _executeAttachProbe(DeviceAttachedEvent event) async {
    if (_machineConnected) return true;
    _isConnecting = true;
    _attachProbeInFlight = true;
    var adopted = false;
    // Preserve the interrupted picker so a probe that does not adopt a
    // machine can restore it instead of dropping the user into the generic
    // results view.
    final interruptedAmbiguity = currentStatus.pendingAmbiguity;
    try {
      final probe = _attachProbe;
      if (probe == null) return false;
      // The probe is committed to connecting the attached machine; publish
      // the public progress phase before the (potentially slow) USB
      // open/handshake so the discovery UI shows the connection in
      // progress instead of a stale idle/error state. The concrete
      // transport is not known until the probe result is available.
      _publishStatus(
        currentStatus.copyWith(
          phase: ConnectionPhase.connectingMachine,
          pendingAmbiguity: () => null,
          activeTargetTransport: () => null,
        ),
      );
      final AttachProbeResult result;
      try {
        result = await probe.connectAttachedMachine(event);
      } catch (e, st) {
        // An exceptional probe must not leave the latch set forever: treat
        // it as unavailable so the fallback path completes the lifecycle
        // and recovery/replay scheduling stays ungated.
        _log.warning('Attach probe raised an exception', e, st);
        return false;
      }
      switch (result) {
        case AttachProbeConnected(machine: final machine):
          _log.info(
            'Attach probe: machine ${machine.name} (${machine.deviceId}) '
            'connected, adopting',
          );
          try {
            await _adoptAttachedMachine(machine);
          } catch (e, st) {
            // A failed adoption (e.g. preference persistence) must not
            // leave the latch set forever; fall back like an unavailable
            // probe so the lifecycle completes and recovery/replay
            // scheduling stays ungated.
            _log.warning('Adopting the attached machine failed', e, st);
            return false;
          }
          adopted = true;
          return true;
        case AttachProbeUnsupported():
          _log.fine(
            'Attach probe: no supported machine on the attached device',
          );
          return true;
        case AttachProbeUnavailable():
          return false;
        case AttachProbeFailed(deviceId: final id, deviceName: final name):
          if (settingsController.preferredMachineId != null) {
            _log.info(
              'Attach probe: attached machine ${name ?? id} failed to '
              'connect; returning to preferred-machine recovery',
            );
            _ensureMachineRecoveryArmed();
            return true;
          }
          _log.info(
            'Attach probe: attached machine ${name ?? id} failed to connect',
          );
          _emit(
            ConnectionError(
              kind: ConnectionErrorKind.machineConnectFailed,
              severity: ConnectionErrorSeverity.error,
              timestamp: DateTime.now().toUtc(),
              deviceId: id,
              deviceName: name,
              message:
                  'Attached machine ${name ?? id ?? 'device'} failed to '
                  'connect.',
              suggestion:
                  'Make sure the machine is powered on and the USB '
                  'cable is seated, then try again.',
            ),
          );
          return true;
      }
    } finally {
      _attachProbeInFlight = false;
      _isConnecting = false;
      // If the probe published connectingMachine but did not hand off to an
      // adopted machine (unsupported/failed/unavailable/exception/adoption
      // failure), leave that transient phase unless a newer status already
      // replaced it.
      if (!adopted &&
          currentStatus.phase == ConnectionPhase.connectingMachine) {
        if (_machineConnected) {
          // The machine connected even though a later adoption step (e.g.
          // preference persistence) failed; surface the connected state
          // rather than dropping it, so onboarding/discovery advances.
          _publishStatus(currentStatus.copyWith(phase: ConnectionPhase.ready));
        } else {
          _publishStatus(
            currentStatus.copyWith(
              phase: ConnectionPhase.idle,
              pendingAmbiguity: () => interruptedAmbiguity,
            ),
          );
        }
      }
    }
  }

  Future<void> _adoptAttachedMachine(De1Interface machine) async {
    _publishStatus(
      currentStatus.copyWith(
        phase: ConnectionPhase.connectingMachine,
        activeTargetTransport: () => machine.transportType,
      ),
    );
    de1Controller.adoptDevice(machine);
    await de1Controller.de1.firstWhere(
      (connected) => connected == machine,
      orElse: () => machine,
    );
    if (!isEphemeralDeviceIdentity(machine.deviceId)) {
      await settingsController.setPreferredMachineId(machine.deviceId);
    }
    _log.info('Attach probe: machine adopted (${machine.deviceId})');
    if (machine is BengleInterface) {
      await _attachBengleVirtualScale(machine);
    } else if (!_scaleConnected) {
      if (settingsController.preferredScaleId != null) {
        _ensureScaleReacquisition();
      } else {
        _armDeferredScaleScan();
      }
    }
    _publishStatus(currentStatus.copyWith(phase: ConnectionPhase.ready));
  }

  void _ensureMachineRecoveryArmed() {
    if (_shuttingDown) return;
    if (!_shouldAttemptAttachReconnect()) return;
    if (!_machineRecoveryActive) {
      _machineRecoveryActive = true;
    }
    _maybeScheduleMachineReconnect();
  }

  void _listenForAdapter() {
    _adapterSub = deviceScanner.adapterStateStream.listen((state) {
      if (_shuttingDown) return;
      if (state == _lastAdapterState) return;
      final previous = _lastAdapterState;
      _lastAdapterState = state;
      if (state == AdapterState.poweredOn) {
        if (_adapterRecoveryNeeded) {
          final epoch = _adapterRecoveryEpoch;
          _adapterRecoveryTimer?.cancel();
          _adapterRecoveryTimer = Timer(adapterRecoveryDebounce, () {
            if (epoch != _adapterRecoveryEpoch ||
                !_adapterRecoveryNeeded ||
                _lastAdapterState != AdapterState.poweredOn) {
              return;
            }
            _adapterRecoveryNeeded = false;
            _queueAdapterRecovery();
          });
        }
      } else {
        if (_machineAttempt?.transportType == TransportType.ble) {
          _invalidateMachineAttempt();
        }
        if (_scaleAttempt?.transportType == TransportType.ble) {
          _invalidateScaleAttempt();
        }
        _adapterRecoveryEpoch++;
        _adapterRecoveryNeeded = true;
        _adapterRecoveryTimer?.cancel();
        _adapterRecoveryTimer = null;
        if (previous == AdapterState.poweredOn) {
          deviceScanner.stopScan();
        }
      }
      if (state == AdapterState.poweredOff) {
        final error = ConnectionError(
          kind: ConnectionErrorKind.adapterOff,
          severity: ConnectionErrorSeverity.error,
          timestamp: DateTime.now().toUtc(),
          message: 'Bluetooth is turned off.',
          suggestion: 'Turn Bluetooth on to scan for Bluetooth devices.',
        );
        _setTransportCondition(error);
        _emit(error);
      } else if (state == AdapterState.unauthorized) {
        final error = ConnectionError(
          kind: ConnectionErrorKind.bluetoothPermissionDenied,
          severity: ConnectionErrorSeverity.error,
          timestamp: DateTime.now().toUtc(),
          message: 'Bluetooth permission was denied.',
          suggestion:
              'Go to Settings > Privacy & Security > Bluetooth and enable '
              'permission for Decaid.',
        );
        _setTransportCondition(error);
        _emit(error);
      } else if (state == AdapterState.poweredOn) {
        _clearTransportCondition(TransportType.ble);

        if (currentStatus.error?.kind == ConnectionErrorKind.adapterOff ||
            currentStatus.error?.kind ==
                ConnectionErrorKind.bluetoothPermissionDenied) {
          _clearError();
        }
      }
    });
  }

  void _setTransportCondition(ConnectionError error) {
    final condition = TransportCondition(
      transportType: TransportType.ble,
      affectedDeviceTypes: const {DeviceType.machine, DeviceType.scale},
      connectionError: error,
    );
    _publishStatus(
      currentStatus.copyWith(
        conditions: [
          ...currentStatus.conditions.where(
            (existing) => existing.transportType != TransportType.ble,
          ),
          condition,
        ],
      ),
    );
  }

  void _clearTransportCondition(TransportType transportType) {
    _publishStatus(
      currentStatus.copyWith(
        conditions: currentStatus.conditions
            .where((condition) => condition.transportType != transportType)
            .toList(),
      ),
    );
  }

  void _emit(ConnectionError err) => _statusPublisher.emitError(err);

  void reportError(ConnectionError err) => _emit(err);

  void clearErrorOfKind(String kind) {
    if (currentStatus.error?.kind == kind) {
      _clearError();
    }
  }

  ConnectionError _buildConnectError({
    required String kind,
    required String deviceId,
    required String deviceName,
    required String message,
    String? suggestion,
    required Object exception,
  }) {
    Map<String, dynamic>? details;
    if (exception is BleConnectException) {
      final map = <String, dynamic>{
        if (exception.code != null) 'ble_code': exception.code,
        if (exception.description != null)
          'ble_description': exception.description,
        if (exception.function != null) 'ble_function': exception.function,
      };
      details = map.isEmpty ? null : map;
    } else {
      details = {'exception': exception.toString()};
    }
    return ConnectionError(
      kind: kind,
      severity: ConnectionErrorSeverity.error,
      timestamp: DateTime.now().toUtc(),
      deviceId: deviceId,
      deviceName: deviceName,
      message: message,
      suggestion: suggestion,
      details: details,
    );
  }

  void _clearError() => _statusPublisher.clearError();

  void _publishStatus(ConnectionStatus next) => _statusPublisher.publish(next);

  @visibleForTesting
  void debugEmitError({
    required String kind,
    required String severity,
    required String message,
    String? deviceId,
    String? deviceName,
    String? suggestion,
    Map<String, dynamic>? details,
    DateTime? timestamp,
  }) {
    _emit(
      ConnectionError(
        kind: kind,
        severity: severity,
        timestamp: (timestamp ?? DateTime.now()).toUtc(),
        message: message,
        deviceId: deviceId,
        deviceName: deviceName,
        suggestion: suggestion,
        details: details,
      ),
    );
  }

  @visibleForTesting
  void debugSetPhase(ConnectionPhase phase) {
    _statusPublisher.publish(currentStatus.copyWith(phase: phase));
  }

  void markExpectingDisconnect(String deviceId) {
    _disconnectExpectations.mark(deviceId);
    final scaleId = scaleController.lastConnectedDeviceId;
    if (_disconnectSupervisor.isScaleConnected &&
        scaleId == 'bengle-internal-$deviceId') {
      _disconnectExpectations.mark(scaleId!);
    }
  }

  @visibleForTesting
  void debugNotifyScaleDisconnected(String deviceId) =>
      _disconnectSupervisor.notifyScaleDisconnected(deviceId);

  @visibleForTesting
  void debugNotifyMachineDisconnected(String deviceId) =>
      _disconnectSupervisor.notifyMachineDisconnected(deviceId);

  @visibleForTesting
  void debugExpirePostWakeScaleLease() =>
      _endPostWakeScaleLease(runDeferred: true);

  Future<void> connect({bool scaleOnly = false}) => _runConnect(
    scaleOnly: scaleOnly,
    policy: scaleOnly
        ? ConnectionAttemptPolicy.scaleRecovery
        : ConnectionAttemptPolicy.automatic,
  );

  bool get connectionWorkActive => _isConnecting || _activeConnectionWork > 0;

  @visibleForTesting
  Future<void>? get debugQueuedScaleOnlyConnection => _queuedScaleOnly?.future;

  String explicitScanDisposition({required bool connect}) {
    if (_postWakeScaleLease != null) {
      return _queuedExplicitScan == null ? 'queued' : 'coalesced';
    }
    if (connect && _queuedExplicitScan != null) return 'coalesced';
    if (connect && _isConnecting) return 'superseding/stopping';
    if (!connect && deviceScanner.isScanning) return 'coalesced';
    return 'started';
  }

  Future<void> requestExternalScan({
    required bool connect,
    bool connectPreferredScaleEarly = false,
    Future<void> Function()? scanOnly,
  }) {
    if (!connect && scanOnly == null) {
      throw ArgumentError('scanOnly is required for discovery-only scans');
    }
    if (_postWakeScaleLease != null) {
      final alreadyQueued = _queuedExplicitScan != null;
      final queued = _queuedExplicitScan ??= Completer<void>();
      if (!alreadyQueued) {
        _queuedScanOnly = connect ? null : scanOnly;
        _queuedExplicitPolicy = ConnectionAttemptPolicy.explicitScan;
      }
      if (connect) {
        _queuedScanOnly = null;
        if (connectPreferredScaleEarly) {
          _queuedExplicitPolicy =
              ConnectionAttemptPolicy.explicitPreferredScaleReconnect;
        }
      }
      _log.info(
        'Client explicit scan ${alreadyQueued ? "coalesced" : "queued"} '
        'behind post-wake preferred-scale watch',
      );
      return queued.future;
    }
    return connect
        ? _scanAndConnect(
            connectPreferredScaleEarly
                ? ConnectionAttemptPolicy.explicitPreferredScaleReconnect
                : ConnectionAttemptPolicy.explicitScan,
          )
        : scanOnly!();
  }

  void _endPostWakeScaleLease({required bool runDeferred}) {
    if (_postWakeScaleLease == null) return;
    if (runDeferred &&
        _queuedExplicitScan != null &&
        _activeConnectionWork > 0) {
      final lease = _postWakeScaleLease;
      unawaited(
        _connectionWorkDone!.future.then((_) {
          if (identical(_postWakeScaleLease, lease)) {
            _endPostWakeScaleLease(runDeferred: true);
          }
        }),
      );
      return;
    }
    _postWakeScaleLease?.cancel();
    _postWakeScaleLease = null;
    final queued = _queuedExplicitScan;
    _queuedExplicitScan = null;
    final scanOnly = _queuedScanOnly;
    _queuedScanOnly = null;
    final policy = _queuedExplicitPolicy;
    _queuedExplicitPolicy = ConnectionAttemptPolicy.explicitScan;
    if (queued == null) return;
    if (!runDeferred ||
        _scaleConnected ||
        !_machineConnected ||
        settingsController.preferredScaleId == null) {
      _log.info(
        'Dropping deferred client scan: '
        '${_scaleConnected ? "scale connected" : "machine unavailable or recovery cancelled"}',
      );
      queued.complete();
      return;
    }
    unawaited(() async {
      try {
        if (_shuttingDown || _scaleConnected || !_machineConnected) {
          queued.complete();
          return;
        }
        _log.info('Post-wake lease ended; running one deferred client scan');
        if (scanOnly != null) {
          await scanOnly();
        } else {
          await _scanAndConnect(policy);
        }
        queued.complete();
      } catch (e, st) {
        queued.completeError(e, st);
      }
    }());
  }

  Future<void> scanAndConnect() =>
      _scanAndConnect(ConnectionAttemptPolicy.explicitScan);

  Future<void> _scanAndConnect(ConnectionAttemptPolicy policy) async {
    if (_shuttingDown) return;
    if (_queuedExplicitScan != null) {
      if (_queuedScanOnly == null) {
        if (policy.stopBeforePreferredScaleConnect) {
          _queuedExplicitPolicy = policy;
        }
        return _queuedExplicitScan!.future;
      }
      final superseded = _queuedExplicitScan!;
      _queuedExplicitScan = null;
      _queuedScanOnly = null;
      _log.info(
        'Explicit scan superseded the deferred discovery-only client scan',
      );
      superseded.complete();
    }
    if (_isConnecting) {
      _explicitScanGeneration++;
      deviceScanner.stopScan();
      _queuedExplicitScan = Completer<void>();
      _queuedExplicitPolicy = policy;
      return _queuedExplicitScan!.future;
    }
    _explicitScanGeneration++;
    await _runConnect(scaleOnly: false, policy: policy);
  }

  Future<bool> _runConnect({
    required bool scaleOnly,
    required ConnectionAttemptPolicy policy,
    bool settledWakeRecovery = false,
    bool adapterRecovery = false,
    DeviceAttachedEvent? attachEvent,
  }) {
    if (_shuttingDown) return Future.value(false);
    final admission = _admission;
    final result = admission?.tryAcquireHostOperation(
      HostOperationKind.connection,
    );
    final lease = result?.value;
    if (result != null && lease == null) return Future.value(false);
    return _trackConnectionWork(
      () => _runConnectImpl(
        scaleOnly: scaleOnly,
        policy: policy,
        settledWakeRecovery: settledWakeRecovery,
        adapterRecovery: adapterRecovery,
        attachEvent: attachEvent,
      ),
      admissionLease: lease,
    );
  }

  Future<T> _trackConnectionWork<T>(
    Future<T> Function() work, {
    HostOperationLease? admissionLease,
  }) {
    _activeConnectionWork++;
    _connectionWorkDone ??= Completer<void>();
    final backend = Future.sync(work);
    final tracked = admissionLease == null
        ? backend
        : _admission!.trackBackend(admissionLease, backend);
    return tracked.whenComplete(() {
      _activeConnectionWork--;
      if (_activeConnectionWork == 0) {
        final workDone = _connectionWorkDone;
        _connectionWorkDone = null;
        if (workDone != null && !workDone.isCompleted) workDone.complete();
      }
    });
  }

  Future<bool> _runConnectImpl({
    required bool scaleOnly,
    required ConnectionAttemptPolicy policy,
    bool settledWakeRecovery = false,
    bool adapterRecovery = false,
    DeviceAttachedEvent? attachEvent,
  }) async {
    if (_isConnecting) {
      if (adapterRecovery) return true;
      if (scaleOnly) {
        _queuedScaleOnlyWakeRecovery = _queuedScaleOnly == null
            ? settledWakeRecovery
            : _queuedScaleOnlyWakeRecovery && settledWakeRecovery;
        final completer = _queuedScaleOnly ??= Completer<void>();
        return completer.future.then((_) => true);
      }
      return true;
    }

    try {
      if (adapterRecovery) {
        _adapterRecoveryQueued = false;
        await _executeAdapterRecovery();
      } else if (attachEvent != null) {
        return await _executeAttachProbe(attachEvent);
      } else if (!settledWakeRecovery || _needsSettledWakeRecovery) {
        await _executeConnect(scaleOnly, policy: policy);
      }
    } finally {
      while (!_shuttingDown &&
          (_pendingAttachAttempt ||
              (_queuedExplicitScan != null && _postWakeScaleLease == null) ||
              _adapterRecoveryQueued ||
              _queuedScaleOnly != null)) {
        if (_pendingAttachAttempt) {
          _pendingAttachAttempt = false;
          final event = _pendingAttachEvent;
          _pendingAttachEvent = null;
          if (event != null && !_machineConnected) {
            final handled = await _executeAttachProbe(event);
            if (!handled && settingsController.preferredMachineId != null) {
              _resumeAutomaticAfterUsbAttach = false;
              await _completeUsbAttachLifecycle();
              await _attemptAutomaticConnect();
            } else {
              await _completeUsbAttachLifecycle();
            }
          } else {
            await _completeUsbAttachLifecycle();
          }
          continue;
        }

        if (_queuedExplicitScan != null && _postWakeScaleLease == null) {
          final drain = _queuedExplicitScan!;
          _queuedExplicitScan = null;
          final queuedPolicy = _queuedExplicitPolicy;
          _queuedExplicitPolicy = ConnectionAttemptPolicy.explicitScan;
          try {
            await _executeConnect(false, policy: queuedPolicy);
            drain.complete();
          } catch (e, st) {
            drain.completeError(e, st);
          }
          continue;
        }

        if (_adapterRecoveryQueued) {
          _adapterRecoveryQueued = false;
          await _executeAdapterRecovery();
          continue;
        }

        final drain = _queuedScaleOnly!;
        final wakeRecovery = _queuedScaleOnlyWakeRecovery;
        _queuedScaleOnly = null;
        _queuedScaleOnlyWakeRecovery = false;
        try {
          if (!wakeRecovery || _needsSettledWakeRecovery) {
            await _executeConnect(
              true,
              policy: ConnectionAttemptPolicy.scaleRecovery,
            );
          }
          drain.complete();
        } catch (e, st) {
          drain.completeError(e, st);
        }
      }
    }
    return true;
  }

  Future<void> _executeConnect(
    bool scaleOnly, {
    required ConnectionAttemptPolicy policy,
    ConnectionIntent? intent,
  }) async {
    final resolvedIntent =
        intent ??
        (identical(policy, ConnectionAttemptPolicy.explicitScan) ||
                identical(
                  policy,
                  ConnectionAttemptPolicy.explicitPreferredScaleReconnect,
                )
            ? ConnectionIntent.explicitDiscovery
            : identical(policy, ConnectionAttemptPolicy.scaleRecovery)
            ? ConnectionIntent.scaleRecovery
            : ConnectionIntent.automatic);
    final isAutomaticMachineAttempt =
        !scaleOnly &&
        (resolvedIntent == ConnectionIntent.automatic ||
            resolvedIntent == ConnectionIntent.adapterRecovery);
    if (isAutomaticMachineAttempt && _usbAttachLatched) {
      _resumeAutomaticAfterUsbAttach = true;
      _log.fine('USB attach latched; deferring automatic machine connect');
      return;
    }
    _isConnecting = true;
    _publishStatus(
      currentStatus.copyWith(
        intent: resolvedIntent,
        activeTargetTransport: () => null,
      ),
    );
    if (scaleOnly) {
      _activeScaleOnlyScan = true;
    }
    try {
      await _connectImpl(scaleOnly: scaleOnly, policy: policy);
    } finally {
      if (scaleOnly) {
        _activeScaleOnlyScan = false;
      }
      _isConnecting = false;
      if (_automaticMachineAttemptSuperseded && !_machineConnected) {
        _automaticMachineAttemptSuperseded = false;
      }
      _ensureScaleReacquisition();
    }
  }

  void _queueAdapterRecovery() {
    if (_shuttingDown) return;
    if (_adapterRecoveryQueued) return;
    _adapterRecoveryQueued = true;
    if (_isConnecting) return;
    unawaited(
      _runConnect(
        scaleOnly: false,
        policy: ConnectionAttemptPolicy.automatic,
        adapterRecovery: true,
      ),
    );
  }

  Future<void> _executeAdapterRecovery() async {
    final preferredMachine = settingsController.preferredMachineId;
    final preferredScale = settingsController.preferredScaleId;
    if (preferredMachine != null &&
        preferredMachine.isNotEmpty &&
        !_machineConnected) {
      await _executeConnect(
        false,
        policy: ConnectionAttemptPolicy.automatic,
        intent: ConnectionIntent.adapterRecovery,
      );
      return;
    }
    if (_machineConnected &&
        preferredScale != null &&
        preferredScale.isNotEmpty &&
        !_scaleConnected) {
      await _executeConnect(
        true,
        policy: ConnectionAttemptPolicy.scaleRecovery,
        intent: ConnectionIntent.adapterRecovery,
      );
    }
  }

  Future<De1Interface?> _tryQuickConnectMachine() async {
    final registry = rememberedDevices;
    if (registry == null) return null;
    final machineId = settingsController.preferredMachineId;
    if (machineId == null || machineId.isEmpty) return null;
    final remembered = registry.remembered.firstWhereOrNull(
      (d) => d.id == machineId,
    );
    if (remembered == null) return null;
    try {
      final device = await deviceScanner.tryQuickConnect(remembered);
      if (device is De1Interface) {
        de1Controller.adoptDevice(device);
        await _disconnectSupervisor.waitForMachine(device.deviceId);
        await _migrateQuickConnectAlias(remembered.id, device.deviceId);
        _log.info('Quick-connect: machine adopted (${device.deviceId})');
        return device;
      }
    } catch (e, st) {
      _log.warning('Quick-connect: machine attempt failed', e, st);
    }
    return null;
  }

  Future<void> _migrateQuickConnectAlias(
    String rememberedId,
    String canonicalId,
  ) async {
    if (rememberedId == canonicalId ||
        isEphemeralDeviceIdentity(rememberedId) ||
        isEphemeralDeviceIdentity(canonicalId)) {
      return;
    }
    final registry = rememberedDevices;
    if (registry == null) return;
    final movesPreferred =
        settingsController.preferredMachineId == rememberedId;
    if (movesPreferred) {
      try {
        await settingsController.setPreferredMachineId(canonicalId);
      } catch (e, st) {
        _log.warning(
          'Quick-connect: preferred machine id migration failed for $rememberedId',
          e,
          st,
        );
        return;
      }
    }
    try {
      await registry.replaceAliasOnConnect(
        aliasId: rememberedId,
        canonicalId: canonicalId,
      );
    } catch (e, st) {
      _log.warning(
        'Quick-connect: alias migration failed for $rememberedId',
        e,
        st,
      );
      if (movesPreferred) {
        try {
          await settingsController.setPreferredMachineId(rememberedId);
        } catch (e, st) {
          _log.warning(
            'Quick-connect: preferred machine id restore failed for $rememberedId',
            e,
            st,
          );
        }
      }
    }
  }

  bool _canReconnectPreferredScaleEarly(String? preferredScaleId) =>
      !_shuttingDown &&
      _machineConnected &&
      _disconnectSupervisor.latestMachine is! BengleInterface &&
      !_isConnectingMachine &&
      !_isConnectingScale &&
      !_usbAttachLatched &&
      !_pendingAttachAttempt &&
      !_attachProbeInFlight &&
      currentStatus.pendingAmbiguity == null &&
      _selectionSession?.isActive != true &&
      !_scaleConnected &&
      _primaryScaleClaims.isEmpty &&
      !_scaleReconnectBlockedByPowerMode &&
      preferredScaleId != null &&
      preferredScaleId.isNotEmpty &&
      preferredScaleId != usbHdsScalePreference &&
      settingsController.preferredScaleId == preferredScaleId &&
      !auxiliaryScaleRegistry.isReserved(preferredScaleId);

  Future<void> _connectImpl({
    required bool scaleOnly,
    required ConnectionAttemptPolicy policy,
  }) async {
    final reconnectMachine = _disconnectSupervisor.latestMachine;
    final reconnectScaleId = settingsController.preferredScaleId;
    final reconnectEligible =
        policy.stopBeforePreferredScaleConnect &&
        _canReconnectPreferredScaleEarly(reconnectScaleId);
    _cancelPreferredScaleReconnect(resetFailures: !scaleOnly);
    if (_scaleWatch.hasPendingRequest) await _scaleWatch.disarm();
    if (scaleOnly && _scaleReconnectBlockedByPowerMode) {
      _log.fine(
        'Skipping scale-only scan while machine is sleeping and scale '
        'power mode is disconnect',
      );
      return;
    }
    if (scaleOnly &&
        _selectionSession?.isActive == true &&
        currentStatus.pendingAmbiguity != null) {
      _log.fine('Skipping scale recovery while device selection is pending');
      return;
    }
    if (!scaleOnly) {
      _deferredScaleScan?.cancel();
      _deferredScaleScan = null;
      _earlyStopFired = false;
      _cancelSelectionSession(emitReport: true);
    }

    if (policy.directRememberedMachine &&
        !scaleOnly &&
        !_machineConnected &&
        rememberedDevices != null) {
      _publishStatus(
        currentStatus.copyWith(phase: ConnectionPhase.connectingMachine),
      );
      final qcMachine = await _tryQuickConnectMachine();
      if (qcMachine != null) {
        if (await _releaseSupersededAutomaticMachine()) return;
        _log.info('Quick-connect: machine connected, proceeding to ready');
        if (qcMachine is BengleInterface) {
          await _attachBengleVirtualScale(qcMachine);
        } else if (!_scaleConnected) {
          if (settingsController.preferredScaleId != null) {
            _ensureScaleReacquisition();
          } else {
            _armDeferredScaleScan();
          }
        }
        _publishStatus(currentStatus.copyWith(phase: ConnectionPhase.ready));
        return;
      }
      // Quick-connect missed. If USB intent latched while it was pending,
      // defer the automatic scan to the latch lifecycle instead of
      // starting a fresh scan that the queued attach probe would wait
      // behind (the latch's stopScan already ran before this scan existed).
      if (_usbAttachLatched) {
        _resumeAutomaticAfterUsbAttach = true;
        _log.fine(
          'USB attach latched during quick-connect; deferring automatic '
          'scan',
        );
        return;
      }
    }

    final preferredMachineId = scaleOnly
        ? null
        : settingsController.preferredMachineId;
    final preferredScaleId = settingsController.preferredScaleId;
    final earlyStopEnabled = !scaleOnly && policy.stopScanAfterPreferredConnect;

    final scanStartTime = DateTime.now();

    final scaleFilter = scaleOnly && Platform.isAndroid
        ? ScanFilter(
            preferredDeviceId: preferredScaleId == usbHdsScalePreference
                ? null
                : preferredScaleId,
            deviceTypes: {DeviceType.scale},
          )
        : null;

    final scanGen = _explicitScanGeneration;

    final scanRun = await _scanOrchestrator.runScan(
      preferredMachineId: policy.connectPreferredDuringScan
          ? preferredMachineId
          : null,
      preferredScaleId:
          policy.connectPreferredDuringScan &&
              !_scaleScanTeardownUnconfirmed &&
              preferredScaleId != usbHdsScalePreference
          ? preferredScaleId
          : null,
      earlyStopEnabled: earlyStopEnabled,
      onEarlyAttemptComplete: () => _checkEarlyStop(earlyStopEnabled),
      scanStartTime: scanStartTime,
      scaleFilter: scaleFilter,
      requireConfirmedTeardown: _scaleScanTeardownUnconfirmed,
      onScanTeardown: (confirmed) {
        _scaleScanTeardownUnconfirmed = !confirmed;
      },
      stopOnPreferredScaleId: reconnectEligible ? reconnectScaleId : null,
      canStopOnPreferredScale: () =>
          _explicitScanGeneration == scanGen &&
          identical(_disconnectSupervisor.latestMachine, reconnectMachine) &&
          _canReconnectPreferredScaleEarly(reconnectScaleId),
    );
    if (scanRun == null) {
      return;
    }
    if (scanRun.preferredScaleStopRequested &&
        (!identical(_disconnectSupervisor.latestMachine, reconnectMachine) ||
            !_canReconnectPreferredScaleEarly(reconnectScaleId))) {
      _settleAfterScalePhase();
      return;
    }

    if (_explicitScanGeneration != scanGen) {
      _scanReportSubject.add(
        scanRun.reportBuilder.build(
          preferredMachineId: preferredMachineId,
          preferredScaleId: preferredScaleId,
          terminationReason: ScanTerminationReason.cancelledByUser,
          adapterStateAtEnd: deviceScanner.currentAdapterState,
        ),
      );
      _publishStatus(
        currentStatus.copyWith(
          pendingAmbiguity: () => null,
          phase: _machineConnected
              ? ConnectionPhase.ready
              : ConnectionPhase.idle,
        ),
      );
      _ensureScaleReacquisition();
      return;
    }

    final machines = scanRun.machines;
    final scales = scanRun.scales;
    final scanReport = scanRun.reportBuilder;
    final selectionSession = ConnectionSelectionSession(
      machines: machines,
      scales: scales,
      preferredMachineId: preferredMachineId,
      preferredScaleId: preferredScaleId,
      scanReport: scanReport,
      serialDiscoveryComplete: scanRun.serialDiscoveryComplete,
    );
    _selectionSession = selectionSession;
    _pendingPreferredGrinders = scaleOnly
        ? const []
        : List.unmodifiable(scanRun.grinders);

    if (scaleOnly) {
      _publishStatus(currentStatus.copyWith(foundScales: scales));
      final preferredScales = scales.where(
        (scale) => matchesScalePreference(scale, preferredScaleId),
      );
      await _runScalePhase(
        _disconnectSupervisor.latestMachine,
        preferredScaleId == null
            ? scales
            : preferredScaleId == usbHdsScalePreference
            ? preferredScales.toList()
            : preferredScales.take(1).toList(),
        preferredScaleId,
        scanReport,
      );
      if (currentStatus.phase == ConnectionPhase.scanning) {
        _publishStatus(
          currentStatus.copyWith(
            phase: _machineConnected
                ? ConnectionPhase.ready
                : ConnectionPhase.idle,
          ),
        );
      }
      _completeSelectionSessionIfResolved(selectionSession);
      _ensureScaleReacquisition();
      return;
    }

    _publishStatus(
      currentStatus.copyWith(foundMachines: machines, foundScales: scales),
    );

    if (_machineConnected) {
      _log.fine('Machine connected, proceeding to scale phase');
      await _runScalePhase(
        _disconnectSupervisor.latestMachine,
        scales,
        preferredScaleId,
        scanReport,
      );
      _settleAfterScalePhase();
      _maybeArmDeferredScaleScan();
      _ensureScaleReacquisition();
      _completeSelectionSessionIfResolved(selectionSession);
      return;
    }

    final policyMachines =
        policy.connectPreferredDuringScan && preferredMachineId != null
        ? machines
              .where(
                (machine) =>
                    !matchesDeviceIdentity(machine, preferredMachineId),
              )
              .toList()
        : machines;
    final machineAction = resolveMachinePolicy(
      machines: policyMachines,
      preferredMachineId: preferredMachineId,
    );
    switch (machineAction) {
      case ConnectMachineAction(machine: final m):
        if (await _connectMachineTracked(m, scanReport)) return;
        final alternatives = machines.where((machine) => machine != m).toList();
        if (!_machineConnected && alternatives.isNotEmpty) {
          _publishStatus(
            currentStatus.copyWith(
              phase: ConnectionPhase.idle,
              pendingAmbiguity: () => AmbiguityReason.machinePicker,
            ),
          );
        } else {
          final machineError = !_machineConnected ? currentStatus.error : null;
          await _runScalePhase(
            _disconnectSupervisor.latestMachine,
            scales,
            preferredScaleId,
            scanReport,
          );
          _settleAfterScalePhase();
          _maybeArmDeferredScaleScan();
          _ensureScaleReacquisition();
          if (machineError != null) _emit(machineError);
        }
      case MachinePickerAction():
        _publishStatus(
          currentStatus.copyWith(
            phase: ConnectionPhase.idle,
            pendingAmbiguity: () => AmbiguityReason.machinePicker,
          ),
        );
      case NoMachineAction():
        await _runScalePhase(null, scales, preferredScaleId, scanReport);
        _settleAfterScalePhase();
        _ensureScaleReacquisition();
    }

    _completeSelectionSessionIfResolved(selectionSession);
  }

  void _checkEarlyStop(bool earlyStopEnabled) {
    if (!earlyStopEnabled) return;
    if (_earlyStopFired) return;
    final preferredMachineId = settingsController.preferredMachineId;
    final preferredScaleId = settingsController.preferredScaleId;
    if (preferredMachineId != null && preferredScaleId != null) {
      if (_machineConnected && _scaleConnected) {
        _log.fine('Both preferred devices connected, stopping scan early');
        _earlyStopFired = true;
        deviceScanner.stopScan();
      }
    } else if (preferredMachineId != null) {
      if (_machineConnected) {
        _log.fine(
          'Preferred machine connected (no preferred scale), '
          'stopping scan early',
        );
        _earlyStopFired = true;
        deviceScanner.stopScan();
      }
    } else if (preferredScaleId != null) {
      if (_machineConnected && _scaleConnected) {
        _log.fine(
          'Preferred scale connected (auto machine), stopping scan early',
        );
        _earlyStopFired = true;
        deviceScanner.stopScan();
      }
    } else {
      if (_machineConnected && _scaleConnected) {
        _log.fine(
          'Machine and scale connected (no preferences), stopping scan early',
        );
        _earlyStopFired = true;
        deviceScanner.stopScan();
      }
    }
  }

  bool get _needsSettledWakeRecovery =>
      !_shuttingDown &&
      !_scaleConnected &&
      _machineConnected &&
      !_scaleReconnectBlockedByPowerMode &&
      _disconnectSupervisor.latestMachine is! BengleInterface;

  void _armDeferredScaleScan({bool wakeRecovery = false}) {
    if (_shuttingDown) return;
    if (_scaleConnected || !_machineConnected) return;
    if (_scaleReconnectBlockedByPowerMode) return;
    if (_disconnectSupervisor.latestMachine is BengleInterface) return;
    _log.fine(
      'Machine without a scale; '
      'arming deferred scale scan in ${deferredScaleScanDelay.inSeconds}s',
    );
    _deferredScaleScan?.cancel();
    _deferredScaleScan = Timer(deferredScaleScanDelay, () {
      _deferredScaleScan = null;
      if (_scaleConnected) return;
      if (!_machineConnected || _scaleReconnectBlockedByPowerMode) return;
      if (supportsBackgroundScaleWatch &&
          settingsController.preferredScaleId != null) {
        if (_preferredScaleReconnect == null) _ensureScaleReacquisition();
        return;
      }
      _runConnect(
        scaleOnly: true,
        policy: ConnectionAttemptPolicy.scaleRecovery,
        settledWakeRecovery: wakeRecovery,
      );
    });
  }

  void _maybeArmDeferredScaleScan() {
    if (!_earlyStopFired) return;
    _armDeferredScaleScan();
  }

  void _ensureScaleReacquisition() {
    if (_shuttingDown || _scalePreferenceRefresh != null) return;
    if (supportsBackgroundScaleWatch) {
      unawaited(_scaleWatch.arm());
    } else {
      unawaited(
        _scaleWatch.disarm().catchError(
          (e, st) =>
              _log.warning('Background scale-watch cancellation failed', e, st),
        ),
      );
      _maybeSchedulePreferredScaleReconnect();
    }
  }

  void _onSettingsChanged() {
    if (_shuttingDown) return;
    final preferredScaleId = settingsController.preferredScaleId;
    if (preferredScaleId == _observedPreferredScaleId) return;
    _observedPreferredScaleId = preferredScaleId;
    _scalePreferenceRefresh ??= _refreshScalePreference();
  }

  Future<void> _refreshScalePreference() async {
    _cancelPreferredScaleReconnect();
    try {
      await _scaleWatch.disarm();
    } catch (error, stackTrace) {
      _log.warning('Scale preference watch restart failed', error, stackTrace);
      return;
    } finally {
      _scalePreferenceRefresh = null;
    }
    _ensureScaleReacquisition();
  }

  void _cancelScaleReacquisition({bool resetFailures = true}) {
    if (_scaleConnected && _postWakeScaleLease != null) {
      _endPostWakeScaleLease(runDeferred: false);
    }
    unawaited(
      _cancelScaleReacquisitionAndWait(resetFailures: resetFailures).catchError(
        (e, st) =>
            _log.warning('Background scale-watch cancellation failed', e, st),
      ),
    );
  }

  Future<void> _cancelScaleReacquisitionAndWait({
    required bool resetFailures,
  }) async {
    _cancelPreferredScaleReconnect(resetFailures: resetFailures);
    final preferenceRefresh = _scalePreferenceRefresh;
    if (preferenceRefresh != null) await preferenceRefresh;
    if (_scaleWatch.hasPendingRequest) await _scaleWatch.disarm();
  }

  Future<void> _connectScaleFromWatch(Scale scale) async {
    if (_disconnectSupervisor.latestMachine is BengleInterface) {
      _log.fine(
        'Ignoring watch scale sighting ${scale.deviceId}: '
        'Bengle integrated scale owns the slot',
      );
      return;
    }
    await connectScale(scale);
  }

  void _maybeSchedulePreferredScaleReconnect({bool reschedulePending = false}) {
    if (_scalePreferenceRefresh != null) return;
    if (reschedulePending
        ? _preferredScaleReconnect == null
        : _preferredScaleReconnect != null) {
      return;
    }
    if (!_shouldRetryPreferredScale()) return;
    final delay = _scaleReconnectBackoff(
      _scaleReconnectFailures - (reschedulePending ? 1 : 0),
    );
    if (reschedulePending) {
      _preferredScaleReconnect!.cancel();
    } else {
      _scaleReconnectFailures++;
    }
    _log.fine(
      'Preferred scale is missing (failure #$_scaleReconnectFailures); '
      'retrying scale scan in ${delay.inSeconds}s',
    );
    _preferredScaleReconnect = Timer(delay, () {
      _preferredScaleReconnect = null;
      if (!_shouldRetryPreferredScale()) return;
      if (reschedulePending &&
          supportsBackgroundScaleWatch &&
          _scaleWatch.hasPendingRequest) {
        return;
      }
      connect(scaleOnly: true);
    });
  }

  bool _shouldRetryPreferredScale() {
    return !_shuttingDown &&
        !_scaleScanTeardownUnconfirmed &&
        _machineConnected &&
        !_scaleConnected &&
        currentStatus.pendingAmbiguity != AmbiguityReason.scalePicker &&
        settingsController.preferredScaleId != null &&
        !_scaleReconnectBlockedByPowerMode;
  }

  void _cancelPreferredScaleReconnect({bool resetFailures = true}) {
    _preferredScaleReconnect?.cancel();
    _preferredScaleReconnect = null;
    if (resetFailures) _scaleReconnectFailures = 0;
  }

  void _handleScaleDisconnected() {
    _cancelSelectionSession(emitReport: true);
    _ensureScaleReacquisition();
  }

  void _handleMachineConnected() {
    if (_shuttingDown) return;
    _stopMachineRecovery();
    _watchConnectedMachineState();
    _ensureScaleReacquisition();
  }

  void _handleMachineDisconnected() {
    _endPostWakeScaleLease(runDeferred: false);
    _cancelSelectionSession(emitReport: true);
    _stopMachineRecovery();
    _stopWatchingConnectedMachineState();
    _deferredScaleScan?.cancel();
    _deferredScaleScan = null;
    _cancelScaleReacquisition();
    if (_activeScaleOnlyScan) {
      deviceScanner.stopScan();
    }
  }

  void _startMachineRecovery() {
    if (_shuttingDown) return;
    if (settingsController.preferredMachineId == null) return;
    _machineRecoveryActive = true;
    _log.info(
      'Machine disconnected unexpectedly — starting auto-reconnect scans',
    );
    _maybeScheduleMachineReconnect();
  }

  void _stopMachineRecovery() {
    _machineRecoveryActive = false;
    _machineReconnect?.cancel();
    _machineReconnect = null;
    _machineReconnectFailures = 0;
  }

  @visibleForTesting
  bool get machineRecoveryActive => _machineRecoveryActive;

  @visibleForTesting
  int get machineReconnectFailures => _machineReconnectFailures;

  bool _shouldRetryMachine() {
    return !_shuttingDown &&
        _machineRecoveryActive &&
        !_machineConnected &&
        settingsController.preferredMachineId != null;
  }

  void _maybeScheduleMachineReconnect() {
    if (_usbAttachLatched) return;
    if (_machineReconnect != null) return;
    if (!_shouldRetryMachine()) return;
    final delay = _machineReconnectBackoff;
    _machineReconnectFailures++;
    _log.fine(
      'Machine is missing (attempt #$_machineReconnectFailures); '
      'retrying full scan in ${delay.inSeconds}s',
    );
    _machineReconnect = Timer(delay, () async {
      _machineReconnect = null;
      if (!_shouldRetryMachine()) return;
      try {
        await connect();
      } catch (e, st) {
        _log.fine('Machine reconnect attempt failed', e, st);
      }
      _maybeScheduleMachineReconnect();
    });
  }

  void _watchConnectedMachineState() {
    _stopWatchingConnectedMachineState();
    final machine = _disconnectSupervisor.latestMachine;
    if (machine == null) return;
    final Stream<MachineSnapshot> snapshots;
    try {
      snapshots = machine.currentSnapshot;
    } catch (e, st) {
      _log.fine('Machine snapshot stream unavailable', e, st);
      return;
    }
    _armStateWatchdog(machine.deviceId);
    _machineSnapshotSub = snapshots.listen(
      (snapshot) {
        _armStateWatchdog(machine.deviceId);
        final state = snapshot.state.state;
        if (_latestMachineState == state) return;
        final waking =
            _latestMachineState == MachineState.sleeping &&
            state != MachineState.sleeping;
        _latestMachineState = state;
        if (state != MachineState.sleeping) _scaleSleepRequested = false;
        if (_scaleReconnectBlockedByPowerMode) {
          _log.fine(
            'Machine is sleeping and scale power mode is disconnect; '
            'pausing preferred scale reconnect',
          );
          _pauseScaleReconnectForPowerMode();
        } else {
          if (waking) {
            _maybeSchedulePreferredScaleReconnect(reschedulePending: true);
            _armDeferredScaleScan(wakeRecovery: true);
          }
          _ensureScaleReacquisition();
          if (waking &&
              _shouldRetryPreferredScale() &&
              supportsBackgroundScaleWatch &&
              _scaleWatch.hasPendingRequest &&
              !_isConnecting) {
            _postWakeScaleLease?.cancel();
            _log.info(
              'Protecting post-wake preferred-scale watch for '
              '${deferredScaleScanDelay.inSeconds}s',
            );
            _postWakeScaleLease = Timer(
              deferredScaleScanDelay,
              () => _endPostWakeScaleLease(runDeferred: true),
            );
          }
        }
      },
      onError: (Object e, StackTrace st) {
        _log.fine('Machine snapshot stream error', e, st);
      },
    );
  }

  void _armStateWatchdog(String deviceId) {
    final gen = _watchdogGeneration;
    _stateWatchdog?.cancel();
    _stateWatchdog = Timer(snapshotStalenessTimeout, () {
      if (gen != _watchdogGeneration) return;
      if (!_machineConnected) return;
      final current = _disconnectSupervisor.latestMachine;
      if (current?.deviceId != deviceId) return;
      _log.warning(
        'Snapshot stream stale for $deviceId after '
        '${snapshotStalenessTimeout.inSeconds}s with link still '
        '"connected"; forcing a clean machine reconnect',
      );
      unawaited(_trackConnectionWork(_forceMachineReconnect));
    });
  }

  Future<void> _forceMachineReconnect() async {
    snapshotStalenessReconnects++;
    _watchdogGeneration++;
    _stateWatchdog?.cancel();
    _stateWatchdog = null;
    try {
      await disconnectMachine();
      await connect();
    } catch (e, st) {
      _log.fine('Forced machine reconnect failed', e, st);
    } finally {
      if (!_machineConnected) {
        _startMachineRecovery();
      }
    }
  }

  void _pauseScaleReconnectForPowerMode() {
    _deferredScaleScan?.cancel();
    _deferredScaleScan = null;
    _cancelScaleReacquisition();
    if (_activeScaleOnlyScan) {
      deviceScanner.stopScan();
    }
  }

  void _stopWatchingConnectedMachineState() {
    _watchdogGeneration++;
    _stateWatchdog?.cancel();
    _stateWatchdog = null;
    _machineSnapshotSub?.cancel();
    _machineSnapshotSub = null;
    _latestMachineState = null;
  }

  void _settleAfterScalePhase() {
    final phase = _machineConnected
        ? ConnectionPhase.ready
        : ConnectionPhase.idle;
    if (currentStatus.phase != phase) {
      _publishStatus(currentStatus.copyWith(phase: phase));
    }
  }

  Future<void> _runScalePhase(
    De1Interface? machine,
    List<Scale> scales,
    String? preferredScaleId,
    ScanReportBuilder scanReport,
  ) async {
    if (machine is BengleInterface) {
      await _attachBengleVirtualScale(machine);
      return;
    }
    await _applyScalePolicy(scales, preferredScaleId, scanReport);
  }

  Future<void> _attachBengleVirtualScale(BengleInterface machine) async {
    final virtual = BengleVirtualScale(machine);
    if (_scaleConnected &&
        scaleController.lastConnectedDeviceId == virtual.deviceId) {
      return;
    }
    try {
      await scaleController.connectToScale(virtual);
    } catch (e, st) {
      _log.warning('Failed to attach Bengle virtual scale', e, st);
    }
  }

  Future<void> _applyScalePolicy(
    List<Scale> scales,
    String? preferredScaleId,
    ScanReportBuilder scanReport,
  ) async {
    if (_scaleReconnectBlockedByPowerMode) {
      _log.fine(
        'Skipping scale phase while machine is sleeping and scale power '
        'mode is disconnect',
      );
      return;
    }
    if (_scaleConnected) {
      _log.fine('Scale already connected, skipping scale phase');
      return;
    }
    if (preferredScaleId == usbHdsScalePreference &&
        _selectionSession?.serialDiscoveryComplete == false) {
      _log.fine('USB HDS family selection awaits complete serial discovery');
      return;
    }
    scales = scales
        .where((scale) => !auxiliaryScaleRegistry.isReserved(scale.deviceId))
        .toList();
    _log.fine(
      'Scale phase: ${scales.length} scales, preferredScaleId=$preferredScaleId',
    );
    final action = resolveScalePolicy(
      scales: scales,
      preferredScaleId: preferredScaleId,
    );
    switch (action) {
      case ConnectScaleAction(scale: final s):
        final result = await _connectScaleTracked(s, scanReport);
        final alternatives = scales.where((scale) => scale != s).toList();
        if (!result.success &&
            result.error != null &&
            alternatives.isNotEmpty) {
          _cancelScaleReacquisition();
          _publishStatus(
            currentStatus.copyWith(
              pendingAmbiguity: () => AmbiguityReason.scalePicker,
            ),
          );
        }
      case ScalePickerAction():
        _cancelScaleReacquisition();
        _publishStatus(
          currentStatus.copyWith(
            pendingAmbiguity: () => AmbiguityReason.scalePicker,
          ),
        );
      case NoScaleAction():
        break;
    }
  }

  Future<ConnectionResult> selectMachine(De1Interface machine) async {
    final session = _selectionSession;
    if (session == null ||
        currentStatus.pendingAmbiguity != AmbiguityReason.machinePicker) {
      _log.fine('Ignoring stale machine selection ${machine.deviceId}');
      return const ConnectionResult.conflict();
    }
    final resolved = session.resolveMachine(machine.deviceId);
    if (resolved == null) {
      _log.fine('Ignoring stale machine selection ${machine.deviceId}');
      return const ConnectionResult.conflict();
    }
    return connectMachine(resolved, scanOwned: true);
  }

  Future<ConnectionResult> connectMachine(
    De1Interface machine, {
    bool automatic = false,
    bool scanOwned = false,
  }) {
    if (_shuttingDown) {
      return Future.value(const ConnectionResult.conflict());
    }
    final admission = _admission;
    final result = admission?.tryAcquireHostOperation(
      HostOperationKind.connection,
    );
    final lease = result?.value;
    if (result != null && lease == null) {
      return Future.value(const ConnectionResult.conflict());
    }
    return _trackConnectionWork(
      () =>
          _connectMachine(machine, automatic: automatic, scanOwned: scanOwned),
      admissionLease: lease,
    );
  }

  Future<ConnectionResult> _connectMachine(
    De1Interface machine, {
    required bool automatic,
    required bool scanOwned,
  }) async {
    // Only the passive automatic attempt may be superseded by USB attach
    // intent. Explicit direct connects (REST/WS) are never superseded, even
    // when they overlap an in-flight automatic scan.
    if (automatic && _usbAttachLatched && _activeAutomaticMachineAttempt) {
      _log.fine(
        'connectMachine: superseded by USB attach intent, skipping '
        '${machine.deviceId}',
      );
      return const ConnectionResult.conflict();
    }
    if (_isConnectingMachine) {
      _log.fine('connectMachine: already connecting, skipping');
      return const ConnectionResult.conflict();
    }
    if (_machineConnected &&
        de1Controller.connectedDe1OrNull?.deviceId == machine.deviceId) {
      return const ConnectionResult.alreadyConnected();
    }
    _isConnectingMachine = true;
    final attempt = _MachineConnectAttempt(
      machine: machine,
      session: (automatic || scanOwned) ? _selectionSession : null,
      scanOwned:
          scanOwned ||
          (automatic &&
              currentStatus.intent == ConnectionIntent.explicitDiscovery),
    );
    _machineAttempt = attempt;
    final selectionSession =
        currentStatus.pendingAmbiguity == AmbiguityReason.machinePicker
        ? attempt.session
        : null;
    selectionSession?.scanReport.markAttempted(machine.deviceId);
    _log.fine(
      'connectMachine: connecting to ${machine.name} (${machine.deviceId})',
    );

    _publishStatus(
      currentStatus.copyWith(
        phase: ConnectionPhase.connectingMachine,
        activeTargetTransport: () => machine.transportType,
        pendingAmbiguity: () => null,
      ),
    );

    try {
      await _trackConnectionWork(() => _connectMachineSource(attempt))
          .timeout(_connectTimeout);
      if (!identical(_machineAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      if (automatic && _automaticMachineAttemptSuperseded) {
        // This connect was in flight when USB intent latched; it may still
        // have completed its transport connect, but it must not persist its
        // own preference. The release path disconnects it afterwards. Flush
        // the registration so the release sees the machine as connected
        // (the de1 subject delivers asynchronously).
        _log.fine(
          'connectMachine: connected but superseded by USB attach intent, '
          'not persisting preference for ${machine.deviceId}',
        );
        await de1Controller.de1.firstWhere(
          (connected) => connected == machine,
          orElse: () => machine,
        );
        return const ConnectionResult.conflict();
      }
      if (!isEphemeralDeviceIdentity(machine.deviceId)) {
        await settingsController.setPreferredMachineId(machine.deviceId);
      }
      if (!identical(_machineAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      selectionSession?.scanReport.recordResult(
        machine.deviceId,
        const ConnectionResult.succeeded(),
      );
      if (selectionSession != null && selectionSession.isActive) {
        await _runScalePhase(
          machine,
          selectionSession.scales,
          selectionSession.preferredScaleId,
          selectionSession.scanReport,
        );
        if (!identical(_machineAttempt, attempt)) {
          return const ConnectionResult.conflict();
        }
        _settleAfterScalePhase();
        _ensureScaleReacquisition();
        _completeSelectionSessionIfResolved(selectionSession);
      } else if (!_isConnecting) {
        _publishStatus(currentStatus.copyWith(phase: ConnectionPhase.ready));
      }
      return const ConnectionResult.succeeded();
    } catch (e) {
      if (!identical(_machineAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      if (e is TimeoutException) _invalidateMachineAttempt(attempt);
      final result = e is TimeoutException
          ? ConnectionResult.timedOut(e.toString())
          : ConnectionResult.failed(e.toString());
      selectionSession?.scanReport.recordResult(machine.deviceId, result);
      final machineError = _buildConnectError(
        kind: ConnectionErrorKind.machineConnectFailed,
        deviceId: machine.deviceId,
        deviceName: machine.name,
        message: e is TimeoutException
            ? 'Machine ${machine.name} did not respond within '
                  '${_connectTimeout.inSeconds}s.'
            : 'Machine ${machine.name} failed to connect.',
        suggestion: e is TimeoutException
            ? 'Try again. If the problem persists, power-cycle the machine.'
            : 'Make sure the DE1 is powered on and in range, then retry.',
        exception: e,
      );

      if (selectionSession == null || !selectionSession.isActive) {
        _publishStatus(
          currentStatus.copyWith(
            phase: ConnectionPhase.idle,
            pendingAmbiguity: () => null,
          ),
        );
        _emit(machineError);
        return result;
      }

      final alternatives = selectionSession.machines
          .where((m) => m.deviceId != machine.deviceId)
          .toList();
      if (alternatives.isNotEmpty) {
        _publishStatus(
          currentStatus.copyWith(
            phase: ConnectionPhase.idle,
            pendingAmbiguity: () => AmbiguityReason.machinePicker,
          ),
        );
        _emit(machineError);
        return result;
      }

      _publishStatus(
        currentStatus.copyWith(
          phase: ConnectionPhase.idle,
          pendingAmbiguity: () => null,
        ),
      );
      _emit(machineError);
      await _runScalePhase(
        null,
        selectionSession.scales,
        selectionSession.preferredScaleId,
        selectionSession.scanReport,
      );
      _settleAfterScalePhase();
      _ensureScaleReacquisition();
      _emit(machineError);
      return result;
    } finally {
      await _retireInvalidatedMachine(attempt);
      _releaseMachineAttempt(attempt);
      await _resolveDeferredMachine(attempt);
    }
  }

  bool _isPrimaryScaleClaimed(String deviceId) =>
      _primaryScaleClaims.containsKey(deviceId) ||
      (scaleController.currentConnectionState == ConnectionState.connected &&
          scaleController.lastConnectedDeviceId == deviceId);

  Future<ConnectionResult> connectScale(
    Scale scale, {
    ScaleConnectionRole role = ScaleConnectionRole.primary,
    bool scanOwned = false,
  }) {
    if (_shuttingDown) {
      return Future.value(const ConnectionResult.conflict());
    }
    final admission = _admission;
    final result = admission?.tryAcquireHostOperation(
      HostOperationKind.connection,
    );
    final lease = result?.value;
    if (result != null && lease == null) {
      return Future.value(const ConnectionResult.conflict());
    }
    return _trackConnectionWork(
      () => role == ScaleConnectionRole.auxiliary
          ? _connectAuxiliaryScale(scale)
          : _connectScale(scale, scanOwned: scanOwned),
      admissionLease: lease,
    );
  }

  Future<ConnectionResult> connectGrinder(GrinderDevice grinder) {
    if (_shuttingDown) {
      return Future.value(const ConnectionResult.conflict());
    }
    final admission = _admission;
    final result = admission?.tryAcquireHostOperation(
      HostOperationKind.connection,
    );
    final lease = result?.value;
    if (result != null && lease == null) {
      return Future.value(const ConnectionResult.conflict());
    }
    return _trackConnectionWork(() async {
      GrinderDevice? current;
      try {
        current = grinderController.connectedGrinder();
      } on DeviceNotConnectedException {
        current = null;
      }
      if (identical(current, grinder) &&
          grinderController.currentConnectionState ==
              ConnectionState.connected) {
        return const ConnectionResult.alreadyConnected();
      }
      try {
        await grinderController
            .connectToGrinder(grinder)
            .timeout(_connectTimeout);
        if (!grinderController.isSelected(grinder)) {
          return const ConnectionResult.failed(
            'Grinder connection was superseded',
          );
        }
        await settingsController.setPreferredGrinderDeviceId(grinder.deviceId);
        return const ConnectionResult.succeeded();
      } on TimeoutException catch (error) {
        await grinderController.cancelConnection(grinder);
        return ConnectionResult.timedOut(error.toString());
      } catch (error) {
        return ConnectionResult.failed(error.toString());
      }
    }, admissionLease: lease);
  }

  Future<void> _connectPreferredGrinder(List<GrinderDevice> grinders) async {
    if (grinderController.isOccupied) return;
    final preferredId = settingsController.preferredGrinderDeviceId;
    if (preferredId == null) return;
    final grinder = grinders.firstWhereOrNull(
      (candidate) => candidate.deviceId == preferredId,
    );
    if (grinder == null) return;
    try {
      await connectGrinder(grinder);
    } catch (error, stackTrace) {
      _log.warning('Preferred grinder connection failed', error, stackTrace);
    }
  }

  Future<ConnectionResult> _connectAuxiliaryScale(Scale scale) async {
    if (_isPrimaryScaleClaimed(scale.deviceId)) {
      return const ConnectionResult.conflict();
    }
    try {
      return await auxiliaryScaleRegistry
          .connect(scale, isPrimaryClaimed: _isPrimaryScaleClaimed)
          .timeout(_connectTimeout);
    } on TimeoutException catch (error) {
      auxiliaryScaleRegistry.cancelPending(scale.deviceId);
      return ConnectionResult.timedOut(error.toString());
    }
  }

  Future<ConnectionResult> _connectScale(
    Scale scale, {
    required bool scanOwned,
  }) async {
    if (_isConnectingScale) {
      _log.fine('connectScale: already connecting, skipping');
      return const ConnectionResult.conflict();
    }
    if (_scaleConnected &&
        scaleController.lastConnectedDeviceId == scale.deviceId) {
      return const ConnectionResult.alreadyConnected();
    }
    if (_scaleReconnectBlockedByPowerMode) {
      _log.fine(
        'connectScale: blocked while machine is sleeping and scale power '
        'mode is disconnect',
      );
      return const ConnectionResult.conflict();
    }
    if (auxiliaryScaleRegistry.isReserved(scale.deviceId)) {
      return const ConnectionResult.conflict();
    }
    final attempt = _ScaleConnectAttempt(
      scale: scale,
      session: scanOwned ? _selectionSession : null,
      scanOwned:
          scanOwned &&
          currentStatus.intent == ConnectionIntent.explicitDiscovery,
    );
    _primaryScaleClaims[scale.deviceId] = attempt;
    _isConnectingScale = true;
    _scaleAttempt = attempt;
    _log.fine('connectScale: connecting to ${scale.name} (${scale.deviceId})');

    _publishStatus(
      currentStatus.copyWith(
        phase: ConnectionPhase.connectingScale,
        activeTargetTransport: () => scale.transportType,
        pendingAmbiguity: () => null,
      ),
    );

    try {
      await _trackConnectionWork(() => _connectScaleSource(attempt))
          .timeout(_connectTimeout);
      if (!identical(_scaleAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      if (_scaleReconnectBlockedByPowerMode) {
        markExpectingDisconnect(scale.deviceId);
        _publishStatus(
          currentStatus.copyWith(
            phase: _machineConnected
                ? ConnectionPhase.ready
                : ConnectionPhase.idle,
          ),
        );
        await scale.disconnect();
        return const ConnectionResult.conflict();
      }
      await settingsController.setPreferredScaleId(scalePreferenceId(scale));
      if (!identical(_scaleAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      _publishStatus(
        currentStatus.copyWith(
          phase: _machineConnected
              ? ConnectionPhase.ready
              : ConnectionPhase.idle,
        ),
      );
      return const ConnectionResult.succeeded();
    } catch (e) {
      if (!identical(_scaleAttempt, attempt)) {
        return const ConnectionResult.conflict();
      }
      if (e is TimeoutException) _invalidateScaleAttempt(attempt);
      _publishStatus(
        currentStatus.copyWith(
          phase: _machineConnected
              ? ConnectionPhase.ready
              : ConnectionPhase.idle,
        ),
      );
      final timedOut = e is TimeoutException;
      _emit(
        _buildConnectError(
          kind: ConnectionErrorKind.scaleConnectFailed,
          deviceId: scale.deviceId,
          deviceName: scale.name,
          message: timedOut
              ? 'Scale ${scale.name} did not respond within '
                    '${_connectTimeout.inSeconds}s.'
              : 'Scale ${scale.name} failed to connect.',
          suggestion: timedOut
              ? 'Try again. If the problem persists, power-cycle the scale.'
              : 'Wake the scale and try again. If the problem persists, '
                    'toggle Bluetooth off and on.',
          exception: e,
        ),
      );
      return timedOut
          ? ConnectionResult.timedOut(e.toString())
          : ConnectionResult.failed(e.toString());
    } finally {
      await _retireInvalidatedScale(attempt);
      _releaseScaleAttempt(attempt);
      await _resolveDeferredScale(attempt);
    }
  }

  Future<ConnectionResult> selectScale(Scale scale) async {
    final session = _selectionSession;
    if (session == null ||
        currentStatus.pendingAmbiguity != AmbiguityReason.scalePicker) {
      _log.fine('Ignoring stale scale selection ${scale.deviceId}');
      return const ConnectionResult.conflict();
    }
    final resolved = session.resolveScale(scale.deviceId);
    if (resolved == null) {
      _log.fine('Ignoring stale scale selection ${scale.deviceId}');
      return const ConnectionResult.conflict();
    }
    final machineError =
        !_machineConnected &&
            currentStatus.error?.kind ==
                ConnectionErrorKind.machineConnectFailed
        ? currentStatus.error
        : null;
    session.scanReport.markAttempted(resolved.deviceId);
    final result = await connectScale(resolved, scanOwned: true);
    session.scanReport.recordResult(resolved.deviceId, result);
    if (result.success) {
      _completeSelectionSessionIfResolved(session);
      if (machineError != null) _emit(machineError);
    } else {
      _cancelScaleReacquisition();
      _publishStatus(
        currentStatus.copyWith(
          pendingAmbiguity: () => AmbiguityReason.scalePicker,
        ),
      );
    }
    return result;
  }

  Future<bool> _connectMachineTracked(
    De1Interface machine,
    ScanReportBuilder scanReport,
  ) async {
    scanReport.markAttempted(machine.deviceId);
    final result = await connectMachine(machine, automatic: true);
    scanReport.recordResult(machine.deviceId, result);
    return _releaseSupersededAutomaticMachine();
  }

  Future<void> _connectScaleTrackedGated(
    Scale scale,
    ScanReportBuilder scanReport,
  ) async {
    if (_scaleReconnectBlockedByPowerMode) {
      _log.fine(
        'Skipping external scale early-connect while machine is sleeping '
        'and scale power mode is disconnect',
      );
      return;
    }
    if (auxiliaryScaleRegistry.isReserved(scale.deviceId)) {
      _log.fine(
        'Skipping external scale early-connect because it is auxiliary',
      );
      return;
    }
    if (_shouldDeferEarlyScaleConnect(scale)) {
      _log.fine(
        'Deferring external scale early-connect until machine resolves',
      );
      return;
    }
    await _connectScaleTracked(scale, scanReport);
  }

  bool _shouldDeferEarlyScaleConnect(Scale scale) {
    if (_isBengleAboutToBeMachine()) return true;
    if (scale is SimulatedDevice) return false;
    final preferredMachineId = settingsController.preferredMachineId;
    final machineResolved = _disconnectSupervisor.latestMachine != null;
    if (preferredMachineId != null && !machineResolved) return true;
    return false;
  }

  bool _isBengleAboutToBeMachine() {
    if (_disconnectSupervisor.latestMachine is BengleInterface) {
      return true;
    }
    final preferredMachineId = settingsController.preferredMachineId;
    if (preferredMachineId == null) return false;
    for (final d in deviceScanner.devices) {
      if (d is BengleInterface && d.deviceId == preferredMachineId) {
        return true;
      }
    }
    return false;
  }

  Future<ConnectionResult> _connectScaleTracked(
    Scale scale,
    ScanReportBuilder scanReport,
  ) async {
    scanReport.markAttempted(scale.deviceId);
    final result = await connectScale(scale, scanOwned: true);
    scanReport.recordResult(scale.deviceId, result);
    return result;
  }

  void _completeSelectionSessionIfResolved(ConnectionSelectionSession session) {
    if (currentStatus.pendingAmbiguity != null) return;
    _finishSelectionSession(session, ScanTerminationReason.completed);
  }

  void _finishSelectionSession(
    ConnectionSelectionSession session,
    ScanTerminationReason reason,
  ) {
    if (!identical(_selectionSession, session)) return;
    final report = session.finish(
      reason: reason,
      adapterStateAtEnd: deviceScanner.currentAdapterState,
    );
    if (report == null) return;
    final grinders = _pendingPreferredGrinders;
    _pendingPreferredGrinders = const [];
    _selectionSession = null;
    _scanReportSubject.add(report);
    _log.info(ScanReportBuilder.format(report));
    if (reason == ScanTerminationReason.completed && grinders.isNotEmpty) {
      unawaited(_connectPreferredGrinder(grinders));
    }
  }

  void cancelActiveScan() {
    if (_machineAttempt?.scanOwned ?? false) _invalidateMachineAttempt();
    if (_scaleAttempt?.scanOwned ?? false) _invalidateScaleAttempt();
    _explicitScanGeneration++;
    deviceScanner.stopScan();
    final queued = _queuedExplicitScan;
    _queuedExplicitScan = null;
    _queuedScanOnly = null;
    queued?.complete();
    final session = _selectionSession;
    if (session != null) {
      _publishStatus(currentStatus.copyWith(pendingAmbiguity: () => null));
      _finishSelectionSession(session, ScanTerminationReason.cancelledByUser);
    }
    _settleAfterScalePhase();
    _ensureScaleReacquisition();
  }

  void cancelSelectionSession() {
    final session = _selectionSession;
    if (session == null) return;
    if (identical(_machineAttempt?.session, session)) {
      _invalidateMachineAttempt();
    }
    if (identical(_scaleAttempt?.session, session)) {
      _invalidateScaleAttempt();
    }
    _publishStatus(currentStatus.copyWith(pendingAmbiguity: () => null));
    _finishSelectionSession(session, ScanTerminationReason.cancelledByUser);
    _settleAfterScalePhase();
    _ensureScaleReacquisition();
  }

  void _cancelSelectionSession({required bool emitReport}) {
    final session = _selectionSession;
    if (session == null) return;
    if (emitReport) {
      _finishSelectionSession(session, ScanTerminationReason.cancelledByUser);
    } else {
      session.invalidate();
      _selectionSession = null;
      _pendingPreferredGrinders = const [];
    }
  }

  Future<void> disconnectMachine() async {
    _invalidateMachineAttempt();
    await _retryQuarantinedRetirements();
    _handleMachineDisconnected();
    _disconnectSupervisor.markMachineOffline();
    _publishStatus(currentStatus.copyWith(phase: ConnectionPhase.idle));
    final de1 = await de1Controller.de1.first;
    if (de1 != null) {
      markExpectingDisconnect(de1.deviceId);
      await de1.disconnect();
    }
  }

  Future<void> disconnectScale() async {
    _invalidateScaleAttempt();
    await _retryQuarantinedRetirements();
    _cancelSelectionSession(emitReport: true);
    _cancelScaleReacquisition();
    try {
      final scale = scaleController.connectedScale();
      await _disconnectPrimaryScale(scale);
    } catch (_) {}
  }

  Future<void> _disconnectPrimaryScale(Scale scale) async {
    markExpectingDisconnect(scale.deviceId);
    if (_shuttingDown &&
        settingsController.scalePowerMode == ScalePowerMode.disabled &&
        scale is TransportHandoffScale) {
      await (scale as TransportHandoffScale).disconnectForHandoff();
    } else {
      await scale.disconnect();
    }
  }

  Future<void> disconnectGrinder([GrinderDevice? grinder]) => grinder == null
      ? grinderController.disconnect()
      : grinderController.disconnectDevice(grinder);

  Future<void> shutdown() {
    final existing = _shutdownFuture;
    if (existing != null) return existing;

    _shuttingDown = true;
    settingsController.removeListener(_onSettingsChanged);
    _invalidateMachineAttempt();
    _invalidateScaleAttempt();
    final shutdown = _performShutdown();
    _shutdownFuture = shutdown;
    return shutdown;
  }

  Future<void> _performShutdown() async {
    _explicitScanGeneration++;
    _cancelSelectionSession(emitReport: false);
    _stopMachineRecovery();
    _stopWatchingConnectedMachineState();
    _endPostWakeScaleLease(runDeferred: false);
    _deferredScaleScan?.cancel();
    _deferredScaleScan = null;
    _adapterRecoveryEpoch++;
    _adapterRecoveryNeeded = false;
    _adapterRecoveryTimer?.cancel();
    _adapterRecoveryTimer = null;
    _adapterRecoveryQueued = false;
    _pendingAttachAttempt = false;
    _pendingAttachEvent = null;
    _cancelPreferredScaleReconnect();

    final queuedExplicitScan = _queuedExplicitScan;
    _queuedExplicitScan = null;
    if (queuedExplicitScan != null && !queuedExplicitScan.isCompleted) {
      queuedExplicitScan.complete();
    }
    final queuedScaleOnly = _queuedScaleOnly;
    _queuedScaleOnly = null;
    if (queuedScaleOnly != null && !queuedScaleOnly.isCompleted) {
      queuedScaleOnly.complete();
    }

    try {
      deviceScanner.stopScan();
    } catch (error, stackTrace) {
      _log.warning('Scan stop during shutdown failed', error, stackTrace);
    }
    try {
      await _attachReconnectCoordinator?.dispose();
    } catch (error, stackTrace) {
      _log.warning('Attach recovery shutdown failed', error, stackTrace);
    }
    try {
      await _scalePreferenceRefresh;
      await _scaleWatch.dispose();
    } catch (error, stackTrace) {
      _log.warning('Scale watch shutdown failed', error, stackTrace);
    }
    try {
      await _adapterSub?.cancel();
    } catch (error, stackTrace) {
      _log.warning('Adapter subscription shutdown failed', error, stackTrace);
    }

    await _connectionWorkDone?.future;

    try {
      await disconnectMachine();
    } catch (error, stackTrace) {
      _log.warning('Machine disconnect failed', error, stackTrace);
    }
    try {
      await disconnectScale();
    } catch (error, stackTrace) {
      _log.warning('Scale disconnect failed', error, stackTrace);
    }
    try {
      await disconnectGrinder();
    } catch (error, stackTrace) {
      _log.warning('Grinder disconnect failed', error, stackTrace);
    }
    try {
      await auxiliaryScaleRegistry.dispose();
    } catch (error, stackTrace) {
      _log.warning('Auxiliary scale shutdown failed', error, stackTrace);
    }
  }

  Future<void> dispose() async {
    await shutdown();
    await de1Controller.dispose();
    scaleController.dispose();
    await grinderController.dispose();
    _disconnectSupervisor.dispose();
    _disconnectExpectations.dispose();
    _statusPublisher.dispose();
    _scanReportSubject.close();
  }
}
