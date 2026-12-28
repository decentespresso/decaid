import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/device/device_identity.dart';
import 'package:reaprime/src/controllers/connection_error.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/device_discovery_feature/scan_flow_presentation.dart';
import 'package:reaprime/src/home_feature/widgets/device_selection_widget.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart' as dev;
import 'package:reaprime/src/models/device/scale.dart' as device_scale;
import 'package:reaprime/src/models/device/scale_preference.dart';
import 'package:reaprime/src/services/telemetry/boot_timing.dart';
import 'package:reaprime/src/services/storage/app_directories.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_feature/widgets/scan_results_summary.dart';
import '../onboarding_feature/widgets/troubleshooting_wizard.dart';

final _log = Logger('ScanFlow');

class _RecognizedDevice {
  const _RecognizedDevice({required this.role, required this.name});

  final String role;
  final String name;
}

class ScanFlowView extends StatefulWidget {
  final ConnectionManager connectionManager;
  final DeviceController deviceController;
  final SettingsController settingsController;
  final ScanStateGuardian scanStateGuardian;

  final bool directConnect;

  final bool ownsSystemBack;

  final VoidCallback? initialConnectionIntent;

  final VoidCallback onConnected;

  final VoidCallback onExit;

  final String exitLabel;

  final String? exitHelp;

  static const scanTooLongThreshold = Duration(seconds: 16);

  const ScanFlowView({
    super.key,
    required this.connectionManager,
    required this.deviceController,
    required this.settingsController,
    required this.scanStateGuardian,
    this.directConnect = false,
    this.ownsSystemBack = true,
    this.initialConnectionIntent,
    required this.onConnected,
    required this.onExit,
    this.exitLabel = 'Continue to Dashboard',
    this.exitHelp,
  });

  @override
  State<ScanFlowView> createState() => ScanFlowViewState();
}

class ScanFlowViewState extends State<ScanFlowView> {
  void _cancelScan() {
    _hasNavigated = true;
    _cancelTooLongTimer();
    widget.connectionManager.cancelActiveScan();
    widget.deviceController.stopScan();
  }

  void _skipToDashboard() {
    if (!mounted || _hasNavigated) return;
    _cancelScan();
    widget.onExit();
  }

  void _retry() => widget.connectionManager.scanAndConnect();

  void _tryDemoMode() {
    widget.settingsController.enableSimulatedDevicesForSession({
      SimulatedDevicesTypes.machine,
      SimulatedDevicesTypes.scale,
    });
    widget.connectionManager.scanAndConnect();
  }

  void _tryDemoModeFromNoDevices() {
    widget.settingsController.enableSimulatedDevicesForSession({
      SimulatedDevicesTypes.machine,
      SimulatedDevicesTypes.scale,
    });
    widget.connectionManager.scanAndConnect();
  }

  late StreamSubscription<ConnectionStatus> _statusSubscription;
  late StreamSubscription<ScanStateEvent> _guardianSubscription;
  late StreamSubscription<List<dev.Device>> _deviceSubscription;
  ConnectionStatus _status = const ConnectionStatus(
    phase: ConnectionPhase.scanning,
  );
  bool _hasNavigated = false;
  bool _showTakingTooLong = false;
  bool _showDevicePickerOverride = false;
  Timer? _tooLongTimer;

  bool _directAutoConnected = false;

  List<De1Interface> _discoveredMachines = [];
  List<device_scale.Scale> _discoveredScales = [];

  String? _selectedMachineId;
  String? _selectedScaleId;

  @override
  void initState() {
    super.initState();

    _statusSubscription = widget.connectionManager.status.listen((status) {
      if (!mounted || _hasNavigated) return;

      if (status.phase != _status.phase) {
        BootTiming.mark('connect_${status.phase.name}');
      }

      if (status.phase == ConnectionPhase.ready &&
          status.pendingAmbiguity == null &&
          !_hasNavigated) {
        _hasNavigated = true;
        _cancelTooLongTimer();
        BootTiming.mark('scan_ready');
        widget.onConnected();
        return;
      }

      if (widget.directConnect && !_directAutoConnected) {
        if (status.pendingAmbiguity == AmbiguityReason.machinePicker &&
            _discoveredMachines.isNotEmpty) {
          _directAutoConnected = true;
          _log.info(
            '--direct: auto-connecting to ${_discoveredMachines.first.name}',
          );
          unawaited(
            widget.connectionManager.selectMachine(_discoveredMachines.first),
          );
          return;
        }
        if (status.pendingAmbiguity == AmbiguityReason.scalePicker &&
            _discoveredScales.isNotEmpty) {
          _directAutoConnected = true;
          _log.info(
            '--direct: auto-connecting to scale ${_discoveredScales.first.name}',
          );
          unawaited(
            widget.connectionManager.selectScale(_discoveredScales.first),
          );
          return;
        }
      }

      if (status.phase != ConnectionPhase.scanning) {
        _cancelTooLongTimer();
      } else {
        _selectedMachineId = null;
        _selectedScaleId = null;
        _showDevicePickerOverride = false;
      }

      if (status.phase == ConnectionPhase.scanning &&
          _status.phase != ConnectionPhase.scanning) {
        _discoveredMachines = [];
        _discoveredScales = [];
        _startTooLongTimer();
      }

      setState(() {
        _status = status;
      });
    });

    _deviceSubscription = widget.deviceController.deviceStream.listen((
      devices,
    ) {
      if (!mounted ||
          _hasNavigated ||
          _status.phase != ConnectionPhase.scanning) {
        return;
      }
      setState(() {
        _discoveredMachines = devices.whereType<De1Interface>().toList();
        _discoveredScales = devices.whereType<device_scale.Scale>().toList();
      });
    });

    _guardianSubscription = widget.scanStateGuardian.events.listen(
      _onGuardianEvent,
    );

    final intent = widget.initialConnectionIntent;
    if (intent != null) {
      intent();
    } else {
      widget.connectionManager.connect();
    }
    _startTooLongTimer();
  }

  void _startTooLongTimer() {
    _cancelTooLongTimer();
    _showTakingTooLong = false;
    _tooLongTimer = Timer(ScanFlowView.scanTooLongThreshold, () {
      if (mounted &&
          !_hasNavigated &&
          _status.phase == ConnectionPhase.scanning) {
        setState(() {
          _showTakingTooLong = true;
        });
      }
    });
  }

  void _cancelTooLongTimer() {
    _tooLongTimer?.cancel();
    _tooLongTimer = null;
    if (_showTakingTooLong) {
      _showTakingTooLong = false;
    }
  }

  void _onGuardianEvent(ScanStateEvent event) {
    if (!mounted || _hasNavigated) return;
    if (event == ScanStateEvent.scanStateStale &&
        _status.phase == ConnectionPhase.scanning) {
      _log.info('Stale scan detected, restarting');
      widget.connectionManager.scanAndConnect();
    }
  }

  @override
  void dispose() {
    if (!_hasNavigated) _cancelScan();
    _cancelTooLongTimer();
    _statusSubscription.cancel();
    _guardianSubscription.cancel();
    _deviceSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final blockingCondition = _conditionWithDisposition(
      TransportConditionDisposition.blocking,
    );
    final noticeCondition = _conditionWithDisposition(
      TransportConditionDisposition.notice,
    );
    Widget content;

    if (blockingCondition != null) {
      content = _adapterErrorView(context, blockingCondition.connectionError);
    } else if (_status.pendingAmbiguity == AmbiguityReason.machinePicker ||
        _status.pendingAmbiguity == AmbiguityReason.scalePicker) {
      content = _devicePickerView(context);
    } else if (_status.error != null &&
        _status.phase == ConnectionPhase.idle &&
        !_showDevicePickerOverride) {
      content = _errorView(context);
    } else if (_status.phase == ConnectionPhase.scanning) {
      content = _scanningView(context);
    } else if (_status.phase == ConnectionPhase.connectingMachine ||
        _status.phase == ConnectionPhase.connectingScale) {
      content = _connectingView(context);
    } else if (_status.phase == ConnectionPhase.idle &&
        _status.foundMachines.isEmpty &&
        _status.foundScales.isEmpty) {
      content = _noDevicesFoundView(context);
    } else if (_status.phase == ConnectionPhase.idle &&
        (_status.foundMachines.isNotEmpty || _status.foundScales.isNotEmpty)) {
      content = _devicePickerView(context);
    } else {
      content = _scanningView(context);
    }

    if (blockingCondition == null && noticeCondition != null) {
      content = _withTransportNotice(content);
    }
    final scaffold = Scaffold(body: content);
    if (!widget.ownsSystemBack) return scaffold;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _skipToDashboard();
      },
      child: scaffold,
    );
  }

  TransportCondition? _conditionWithDisposition(
    TransportConditionDisposition disposition,
  ) {
    for (final condition in _status.conditions) {
      if (resolveTransportCondition(_status, condition) == disposition) {
        return condition;
      }
    }
    return null;
  }

  String? get _operationErrorMessage {
    final error = _status.error;
    if (error == null ||
        _status.conditions.any(
          (condition) => condition.connectionError.kind == error.kind,
        )) {
      return null;
    }
    return context.l10n.message(error.message);
  }

  bool get _hasDevicesButNotPreferred {
    if (_discoveredMachines.isEmpty && _discoveredScales.isEmpty) return false;
    final preferredMachineId = widget.settingsController.preferredMachineId;
    if (preferredMachineId == null) return false;
    return !_discoveredMachines.any(
      (m) => matchesDeviceIdentity(m, preferredMachineId),
    );
  }

  static const _machineRole = 'Machine';
  static const _scaleRole = 'Scale';

  List<_RecognizedDevice> get _recognizedDevices {
    final rows = <_RecognizedDevice>[];
    final seenIds = <String>{};

    void addRole(String role, String fallbackName, List<dev.Device> devices) {
      for (final device in devices) {
        final id = device.deviceId;
        if (id.isNotEmpty && !seenIds.add(id)) continue;
        final name = device.name.trim();
        rows.add(
          _RecognizedDevice(
            role: role,
            name: name.isEmpty ? fallbackName : name,
          ),
        );
      }
    }

    addRole(_machineRole, context.l10n.decentMachine, _discoveredMachines);
    addRole(_scaleRole, context.l10n.decentScale, _discoveredScales);
    return rows;
  }

  int get _recognizedDeviceCount => _recognizedDevices.length;

  String _scanningMessage() {
    if (_showTakingTooLong) {
      return context.l10n.scanningIsTakingLongerThanUsualCheck;
    }
    if (_recognizedDeviceCount == 0) {
      return context.l10n.scanningForYourDecentMachineAndScale;
    }
    return context.l10n.foundDevicesStillScanning(_recognizedDeviceCount);
  }

  Widget _boundedButtonLabel(String text) {
    return Flexible(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(text, maxLines: 1, textAlign: TextAlign.center),
      ),
    );
  }

  Widget _scanningView(BuildContext context) {
    final theme = ShadTheme.of(context);
    final messageStyle = Theme.of(context).textTheme.titleMedium;
    final secondaryMessageStyle = Theme.of(context).textTheme.bodySmall;
    final hasDevicesNotPreferred = _hasDevicesButNotPreferred;
    final deviceCount = _recognizedDeviceCount;
    final recognizedDevices = _recognizedDevices;

    return Column(
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      container: true,
                      label: context.l10n.scanningForDevices,
                      child: Center(
                        child: SizedBox(width: 200, child: ShadProgress()),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: hasDevicesNotPreferred && _showTakingTooLong
                          ? Column(
                              children: [
                                Text(
                                  context.l10n
                                      .devicesFoundButNotYourPreferredOne(
                                        deviceCount,
                                      ),
                                  style: messageStyle,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.l10n.stillScanning,
                                  style: secondaryMessageStyle,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            )
                          : Text(
                              _scanningMessage(),
                              style: messageStyle,
                              textAlign: TextAlign.center,
                            ),
                    ),
                    if (recognizedDevices.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      _recognizedDeviceList(context, recognizedDevices),
                    ],
                    ExcludeSemantics(
                      excluding: !_showTakingTooLong,
                      child: AnimatedOpacity(
                        opacity: _showTakingTooLong ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 400),
                        child: IgnorePointer(
                          ignoring: !_showTakingTooLong,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: AccessibleButton(
                              label: hasDevicesNotPreferred
                                  ? context.l10n.viewFoundDevices
                                  : context.l10n.thisIsTakingAWhile,
                              onTap: _showTakingTooLongSheet,
                              child: ShadButton.outline(
                                size: ShadButtonSize.sm,
                                onPressed: _showTakingTooLongSheet,
                                child: _boundedButtonLabel(
                                  hasDevicesNotPreferred
                                      ? context.l10n.viewFoundDevices
                                      : context.l10n.thisIsTakingAWhile,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.exitHelp != null) ...[
                    Text(
                      context.l10n.message(widget.exitHelp!),
                      style: theme.textTheme.muted,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                  ],
                  _exitButton(),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _recognizedDeviceList(
    BuildContext context,
    List<_RecognizedDevice> devices,
  ) {
    final headerStyle = ShadTheme.of(context).textTheme.small
        .copyWith(fontWeight: FontWeight.w600);
    final machines = devices
        .where((device) => device.role == _machineRole)
        .toList();
    final scales = devices
        .where((device) => device.role == _scaleRole)
        .toList();

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480, maxHeight: 220),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ..._recognizedRoleRows(headerStyle, machines),
            ..._recognizedRoleRows(headerStyle, scales),
          ],
        ),
      ),
    );
  }

  List<Widget> _recognizedRoleRows(
    TextStyle headerStyle,
    List<_RecognizedDevice> devices,
  ) {
    if (devices.isEmpty) return const [];
    return [
      Text(context.l10n.message(devices.first.role), style: headerStyle),
      for (final device in devices)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Semantics(
            container: true,
            label: '${context.l10n.message(device.role)} ${device.name}',
            excludeSemantics: true,
            child: Text(
              device.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
    ];
  }

  Widget _exitButton() {
    final label = context.l10n.message(widget.exitLabel);
    return Semantics(
      container: true,
      child: AccessibleButton(
        label: label,
        onTap: _skipToDashboard,
        child: ShadButton.outline(
          onPressed: _skipToDashboard,
          child: _boundedButtonLabel(label),
        ),
      ),
    );
  }

  Widget _connectingView(BuildContext context) {
    final label = _status.phase == ConnectionPhase.connectingMachine
        ? context.l10n.connectingToYourMachine
        : context.l10n.connectingToYourScale;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            Semantics(
              label: context.l10n.connectingToDevice,
              child: SizedBox(width: 200, child: ShadProgress()),
            ),
            Semantics(
              liveRegion: true,
              child: Text(
                label,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (widget.exitHelp != null)
              Text(
                context.l10n.message(widget.exitHelp!),
                style: ShadTheme.of(context).textTheme.muted,
                textAlign: TextAlign.center,
              ),
            _exitButton(),
          ],
        ),
      ),
    );
  }

  Widget _devicePickerView(BuildContext context) {
    final isConnecting =
        _status.phase == ConnectionPhase.connectingMachine ||
        _status.phase == ConnectionPhase.connectingScale;

    final preferredMachineId = widget.settingsController.preferredMachineId;
    final preferredScaleId = widget.settingsController.preferredScaleId;

    if (_status.pendingAmbiguity == AmbiguityReason.machinePicker) {
      final preferredMachineNotFound =
          preferredMachineId != null &&
          _status.foundMachines.isNotEmpty &&
          !_status.foundMachines.any(
            (m) => matchesDeviceIdentity(m, preferredMachineId),
          );
      return _singlePickerView(
        context: context,
        label: preferredMachineNotFound
            ? context.l10n.yourPreferredMachineWasntFoundButWe
            : context.l10n.machines,
        devices: _status.foundMachines,
        selectedId: _selectedMachineId,
        onTapped: (id) => setState(() => _selectedMachineId = id),
        onConnect: () {
          final id = _selectedMachineId;
          if (id == null) return;
          final machine = _status.foundMachines.firstWhere(
            (m) => m.deviceId == id,
          );
          widget.connectionManager.selectMachine(machine);
        },
        isConnecting: isConnecting,
        canConnect: _selectedMachineId != null,
        errorMessage: _operationErrorMessage,
      );
    }

    if (_status.pendingAmbiguity == AmbiguityReason.scalePicker) {
      final preferredScaleNotFound =
          preferredScaleId != null &&
          _status.foundScales.isNotEmpty &&
          !_status.foundScales.any(
            (s) => matchesScalePreference(s, preferredScaleId),
          );
      return _singlePickerView(
        context: context,
        label: preferredScaleNotFound
            ? context.l10n.yourPreferredScaleWasntFoundButWe
            : context.l10n.scales,
        devices: _status.foundScales,
        selectedId: _selectedScaleId,
        onTapped: (id) => setState(() => _selectedScaleId = id),
        onConnect: () {
          final id = _selectedScaleId;
          if (id == null) return;
          final scale = _status.foundScales.firstWhere((s) => s.deviceId == id);
          widget.connectionManager.selectScale(scale);
        },
        isConnecting: isConnecting,
        canConnect: _selectedScaleId != null,
        errorMessage: _operationErrorMessage,
      );
    }

    final preferredMachineNotFound =
        preferredMachineId != null &&
        _status.foundMachines.isNotEmpty &&
        !_status.foundMachines.any(
          (m) => matchesDeviceIdentity(m, preferredMachineId),
        );

    final preferredScaleNotFound =
        preferredScaleId != null &&
        _status.foundScales.isNotEmpty &&
        !_status.foundScales.any(
          (s) => matchesScalePreference(s, preferredScaleId),
        );

    De1Interface? connectTarget;
    if (_status.foundMachines.length == 1) {
      connectTarget = _status.foundMachines.first;
    } else if (_selectedMachineId != null || preferredMachineId != null) {
      for (final machine in _status.foundMachines) {
        if (matchesDeviceIdentity(
          machine,
          _selectedMachineId ?? preferredMachineId,
        )) {
          connectTarget = machine;
          break;
        }
      }
    }

    final machineHeader = preferredMachineNotFound
        ? context.l10n.yourPreferredMachineWasntFoundButWe
        : context.l10n.machines;
    final scaleHeader = preferredScaleNotFound
        ? context.l10n.yourPreferredScaleWasntFoundButWe
        : context.l10n.scales;

    return Material(
      type: MaterialType.transparency,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260, maxWidth: 460),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: DeviceSelectionWidget(
                      deviceController: widget.deviceController,
                      deviceType: dev.DeviceType.machine,
                      showHeader: true,
                      headerText: machineHeader,
                      connectingDeviceId: isConnecting
                          ? (_status.foundMachines.isNotEmpty
                                ? _status.foundMachines.first.deviceId
                                : null)
                          : null,
                      errorMessage: _operationErrorMessage,
                      selectedDeviceId: _selectedMachineId,
                      preferredDeviceId:
                          widget.settingsController.preferredMachineId,
                      onPreferredChanged: (id) =>
                          widget.settingsController.setPreferredMachineId(id),
                      onDeviceTapped: (device) {
                        setState(() => _selectedMachineId = device.deviceId);
                        widget.settingsController.setPreferredMachineId(
                          device.deviceId,
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DeviceSelectionWidget(
                      deviceController: widget.deviceController,
                      deviceType: dev.DeviceType.scale,
                      showHeader: true,
                      headerText: scaleHeader,
                      selectedDeviceId: null,
                      preferredDeviceId:
                          widget.settingsController.preferredScaleId,
                      onPreferredChanged: (id) {
                        final scale = _status.foundScales
                            .where((scale) => scale.deviceId == id)
                            .firstOrNull;
                        widget.settingsController.setPreferredScaleId(
                          scale == null ? id : scalePreferenceId(scale),
                        );
                      },
                      onDeviceTapped: (device) {
                        setState(() {});
                        widget.settingsController.setPreferredScaleId(
                          scalePreferenceId(device),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!isConnecting)
                  AccessibleButton(
                    label: context.l10n.rescan,
                    onTap: () => widget.connectionManager.scanAndConnect(),
                    child: ShadButton.outline(
                      size: ShadButtonSize.sm,
                      onPressed: () =>
                          widget.connectionManager.scanAndConnect(),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 4,
                        children: [
                          const Icon(LucideIcons.refreshCw, size: 14),
                          Text(context.l10n.rescan),
                        ],
                      ),
                    ),
                  ),
                if (!isConnecting && _status.foundMachines.isNotEmpty)
                  ShadButton(
                    size: ShadButtonSize.sm,
                    onPressed: connectTarget == null
                        ? null
                        : () => widget.connectionManager.connectMachine(
                            connectTarget!,
                          ),
                    child: Text(
                      connectTarget != null
                          ? context.l10n.connect
                          : context.l10n.selectAMachine,
                    ),
                  ),
                AccessibleButton(
                  label: context.l10n.message(widget.exitLabel),
                  onTap: _skipToDashboard,
                  child: ShadButton.outline(
                    size: ShadButtonSize.sm,
                    onPressed: _skipToDashboard,
                    child: _boundedButtonLabel(
                      context.l10n.message(widget.exitLabel),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _singlePickerView<T extends dev.Device>({
    required BuildContext context,
    required String label,
    required List<T> devices,
    required String? selectedId,
    required void Function(String id) onTapped,
    required VoidCallback onConnect,
    required bool isConnecting,
    required bool canConnect,
    String? errorMessage,
  }) {
    final theme = ShadTheme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            Text(label, style: theme.textTheme.h3),
            if (errorMessage != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.destructive.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: theme.colorScheme.destructive.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(
                      LucideIcons.triangleAlert,
                      size: 16,
                      color: theme.colorScheme.destructive,
                    ),
                    Expanded(
                      child: Text(
                        errorMessage,
                        style: theme.textTheme.small.copyWith(
                          color: theme.colorScheme.destructive,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ...devices.map((device) {
              final id = device.deviceId;
              final name = device.name;
              final isSelected = selectedId == id;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: ShadCard(
                  width: double.infinity,
                  child: InkWell(
                    onTap: isConnecting ? null : () => onTapped(id),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name),
                                Text(id, style: theme.textTheme.muted),
                              ],
                            ),
                          ),
                          if (isSelected)
                            Icon(
                              LucideIcons.checkCircle,
                              color: theme.colorScheme.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!isConnecting)
                  ShadButton.outline(
                    size: ShadButtonSize.sm,
                    onPressed: () => widget.connectionManager.scanAndConnect(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        Icon(LucideIcons.refreshCw, size: 14),
                        Text(context.l10n.rescan),
                      ],
                    ),
                  ),
                ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: isConnecting || !canConnect ? null : onConnect,
                  child: isConnecting
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            Text(context.l10n.connecting3),
                          ],
                        )
                      : Text(context.l10n.connect),
                ),
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _skipToDashboard,
                  child: _boundedButtonLabel(
                    context.l10n.message(widget.exitLabel),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorView(BuildContext context) {
    final theme = ShadTheme.of(context);
    final hasFoundDevices =
        _status.foundMachines.isNotEmpty || _status.foundScales.isNotEmpty;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          ExcludeSemantics(
            child: Icon(
              LucideIcons.triangleAlert,
              size: 48,
              color: theme.colorScheme.destructive,
            ),
          ),
          Text(context.l10n.connectionError, style: theme.textTheme.h4),
          Text(
            _status.error == null
                ? context.l10n.anUnknownErrorOccurred
                : context.l10n.message(_status.error!.message),
            style: theme.textTheme.muted,
            textAlign: TextAlign.center,
          ),
          AccessibleButton(
            label: context.l10n.retry,
            onTap: () => widget.connectionManager.scanAndConnect(),
            child: ShadButton(
              onPressed: () => widget.connectionManager.scanAndConnect(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  const Icon(LucideIcons.refreshCw, size: 16),
                  Text(context.l10n.retry),
                ],
              ),
            ),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (hasFoundDevices)
                ShadButton.outline(
                  onPressed: () =>
                      setState(() => _showDevicePickerOverride = true),
                  child: Text(context.l10n.viewFoundDevices),
                ),
              ShadButton.outline(
                onPressed: _skipToDashboard,
                child: _boundedButtonLabel(
                  context.l10n.message(widget.exitLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _withTransportNotice(Widget content) {
    return Column(
      children: [
        Expanded(child: content),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: ShadAlert(
              icon: const Icon(LucideIcons.bluetoothOff, size: 16),
              title: Text(context.l10n.bluetoothUnavailable),
              description: Text(
                context.l10n.bluetoothIsUnavailableUsbDevicesRemainAvailable,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _adapterErrorView(BuildContext context, ConnectionError error) {
    final theme = ShadTheme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          ExcludeSemantics(
            child: Icon(
              LucideIcons.bluetoothOff,
              size: 48,
              color: theme.colorScheme.destructive,
            ),
          ),
          Text(context.l10n.bluetoothUnavailable2, style: theme.textTheme.h4),
          Text(
            context.l10n.message(error.message),
            style: theme.textTheme.muted,
            textAlign: TextAlign.center,
          ),
          AccessibleButton(
            label: context.l10n.tryAgain2,
            onTap: _retry,
            child: ShadButton(
              onPressed: _retry,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  const Icon(LucideIcons.refreshCw, size: 16),
                  Text(context.l10n.tryAgain2),
                ],
              ),
            ),
          ),
          AccessibleButton(
            label: context.l10n.tryDemoMode,
            onTap: _tryDemoMode,
            child: ShadButton.outline(
              onPressed: _tryDemoMode,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  const Icon(LucideIcons.gamepad2, size: 16),
                  Text(context.l10n.tryDemoMode),
                ],
              ),
            ),
          ),
          _exitButton(),
        ],
      ),
    );
  }

  Widget _noDevicesFoundView(BuildContext context) {
    final report = widget.connectionManager.lastScanReport;
    if (report == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            AccessibleButton(
              label: context.l10n.scanAgain,
              onTap: () => widget.connectionManager.scanAndConnect(),
              child: ShadButton(
                onPressed: () => widget.connectionManager.scanAndConnect(),
                child: Text(context.l10n.scanAgain),
              ),
            ),
            _exitButton(),
          ],
        ),
      );
    }

    return Center(
      child: ScanResultsSummary(
        report: report,
        exitLabel: widget.exitLabel,
        onScanAgain: () => widget.connectionManager.scanAndConnect(),
        onTryDemoMode: _tryDemoModeFromNoDevices,
        onTroubleshoot: () => showTroubleshootingWizard(
          context: context,
          adapterState: widget.scanStateGuardian.currentAdapterState,
        ),
        onExportLogs: _exportLogs,
        onContinueToDashboard: _skipToDashboard,
      ),
    );
  }

  void _stopScanAndShowDevices() {
    widget.deviceController.stopScan();
  }

  void _showTakingTooLongSheet() {
    final hasDevices = _recognizedDeviceCount > 0;
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasDevices)
              ListTile(
                leading: const Icon(LucideIcons.list),
                title: Text(
                  context.l10n.viewFoundDevices2(_recognizedDeviceCount),
                ),
                onTap: () {
                  Navigator.pop(context);
                  _stopScanAndShowDevices();
                },
              ),
            ListTile(
              leading: const Icon(LucideIcons.refreshCw),
              title: Text(context.l10n.reStartScan),
              onTap: () {
                Navigator.pop(context);
                widget.connectionManager.scanAndConnect();
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.wrench),
              title: Text(context.l10n.troubleshoot),
              onTap: () {
                Navigator.pop(context);
                showTroubleshootingWizard(
                  context: context,
                  adapterState: widget.scanStateGuardian.currentAdapterState,
                );
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.fileText),
              title: Text(context.l10n.exportLogs),
              onTap: () {
                Navigator.pop(context);
                _exportLogs();
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.layoutDashboard),
              title: Text(context.l10n.message(widget.exitLabel)),
              onTap: () {
                Navigator.pop(context);
                _skipToDashboard();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportLogs() async {
    try {
      final logFile = File('${await AppDirectories.logs}/log.txt');

      if (!await logFile.exists()) {
        if (mounted) {
          showShadDialog(
            context: context,
            builder: (context) => ShadDialog(
              title: Text(context.l10n.noLogsFound),
              description: Text(context.l10n.logFileDoesNotExistYet),
              actions: [
                AccessibleButton(
                  label: context.l10n.ok,
                  onTap: () => Navigator.of(context).pop(),
                  child: ShadButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(context.l10n.ok),
                  ),
                ),
              ],
            ),
          );
        }
        return;
      }

      final bytes = await logFile.readAsBytes();
      if (!mounted) return;
      final outputFile = await FilePicker.saveFile(
        fileName: 'R1-logs-${DateTime.now().millisecondsSinceEpoch}.txt',
        dialogTitle: context.l10n.chooseWhereToSaveLogs,
        bytes: bytes,
      );

      if (outputFile != null) {
        if (mounted) {
          showShadDialog(
            context: context,
            builder: (context) => ShadDialog(
              title: Text(context.l10n.logsExported),
              description: Text(
                context.l10n.logsHaveBeenSuccessfullyExportedTo(outputFile),
              ),
              actions: [
                AccessibleButton(
                  label: context.l10n.ok,
                  onTap: () => Navigator.of(context).pop(),
                  child: ShadButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(context.l10n.ok),
                  ),
                ),
              ],
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        showShadDialog(
          context: context,
          builder: (context) => ShadDialog(
            title: Text(context.l10n.exportFailed),
            description: Text(context.l10n.failedToExportLogs(e)),
            actions: [
              AccessibleButton(
                label: context.l10n.ok,
                onTap: () => Navigator.of(context).pop(),
                child: ShadButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.l10n.ok),
                ),
              ),
            ],
          ),
        );
      }
    }
  }
}
