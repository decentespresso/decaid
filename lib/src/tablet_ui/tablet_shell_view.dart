import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_settings_committer.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/ambient_photo_frame_view.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/quick_editors.dart';
import 'package:reaprime/src/tablet_ui/home/scale_strip.dart';
import 'package:reaprime/src/tablet_ui/live/live_telemetry.dart';
import 'package:reaprime/src/tablet_ui/live_brew_view.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/maintenance/maintenance_prepare_view.dart';
import 'package:reaprime/src/tablet_ui/maintenance/maintenance_run_view.dart';
import 'package:reaprime/src/tablet_ui/panels/recipes_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_history_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/weather_panel.dart';
import 'package:reaprime/src/tablet_ui/shot_summary_view.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';

enum TabletPanel { recipes, history, weather, settings }

const Duration defaultTabletIdleTimeout = Duration(minutes: 5);
const Duration _noticeDuration = Duration(seconds: 4);
const Duration _lastShotRefreshDelay = Duration(seconds: 3);
const double _defaultEspressoSeconds = 30;
const int _steamExtensionSeconds = 10;

class TabletShellView extends StatefulWidget {
  static const routeName = '/tablet-dial';

  final SettingsController settingsController;
  final De1Controller de1Controller;
  final ScaleController scaleController;
  final WorkflowController workflowController;
  final StorageService? shotStorage;
  final PersistenceController? persistenceController;
  final ProfileController? profileController;
  final WeatherService? weatherService;
  final GooglePhotosPickerService? photosService;
  final McpServerService? mcpServerService;
  final TabletDisplayController? displayController;
  final ConnectionManager? connectionManager;
  final PresenceController? presenceController;
  final BatteryController? batteryController;
  final PluginLoaderService? pluginLoaderService;
  final BeanStorageService? beanStorage;
  final GrinderStorageService? grinderStorage;
  final DateTime Function() clock;
  final Duration? idleTimeout;
  final bool startInPhotoFrame;

  const TabletShellView({
    super.key,
    required this.settingsController,
    required this.de1Controller,
    required this.scaleController,
    required this.workflowController,
    this.shotStorage,
    this.persistenceController,
    this.profileController,
    this.weatherService,
    this.photosService,
    this.mcpServerService,
    this.displayController,
    this.connectionManager,
    this.presenceController,
    this.batteryController,
    this.pluginLoaderService,
    this.beanStorage,
    this.grinderStorage,
    this.clock = DateTime.now,
    this.idleTimeout = defaultTabletIdleTimeout,
    this.startInPhotoFrame = false,
  });

  @override
  State<TabletShellView> createState() => TabletShellViewState();
}

class TabletShellViewState extends State<TabletShellView> {
  static final Logger _log = Logger('TabletShellView');

  late TabletDisplayMode _screen = widget.startInPhotoFrame
      ? TabletDisplayMode.photoFrame
      : TabletDisplayMode.home;
  TabletPanel? _panel;
  String? _compareShotId;
  QuickEditor? _editor;
  late final WorkflowSettingsCommitter _committer = WorkflowSettingsCommitter(
    workflowController: widget.workflowController,
    de1Controller: widget.de1Controller,
  );
  late final MaintenanceController _maintenance = MaintenanceController(
    settingsController: widget.settingsController,
    workflowController: widget.workflowController,
    de1Controller: widget.de1Controller,
    clock: widget.clock,
  );
  MaintenanceAction? _preparing;
  late DateTime _now = _wallNow();

  De1Interface? _machine;
  MachineSnapshot? _snapshot;
  De1WaterLevels? _waterLevels;
  device.ConnectionState _scaleState = device.ConnectionState.discovered;
  final ValueNotifier<double?> _weight = ValueNotifier(null);
  StartPolicy _startPolicy = StartPolicy.unknown;

  LiveMode? _liveMode;
  late final LiveTelemetry _telemetry = LiveTelemetry(clock: widget.clock);
  BrewPhase _phase = BrewPhase.gettingReady;
  String _stageLabel = '';
  LiveTargets? _liveTargets;
  bool _scaleLost = false;
  bool _stopRequested = false;
  String? _shotId;
  bool _shotDiscarded = false;
  ShotReviewSession? _review;
  late final ShotEditor? _shotEditor = widget.persistenceController == null
      ? null
      : ShotEditor(persistence: widget.persistenceController!);
  LiveSummary? _summary;

  domain.ShotRecord? _lastShot;
  String? _notice;
  late ConnectionPhase? _connectionPhase =
      widget.connectionManager?.currentStatus.phase;

  StreamSubscription<De1Interface?>? _machineSubscription;
  StreamSubscription<MachineSnapshot>? _snapshotSubscription;
  StreamSubscription<De1WaterLevels>? _waterSubscription;
  StreamSubscription<device.ConnectionState>? _scaleStateSubscription;
  StreamSubscription<WeightSnapshot>? _weightSubscription;
  StreamSubscription<TabletDisplayCommand>? _commandSubscription;
  StreamSubscription<ConnectionStatus>? _connectionSubscription;
  StreamSubscription<ShotStateEvent>? _shotStateSubscription;
  StreamSubscription<void>? _shotsChangedSubscription;
  Timer? _clockTimer;
  Timer? _idleTimer;
  Timer? _noticeTimer;
  Timer? _lastShotTimer;

  TabletDisplayMode get screen => _screen;

  TabletPanel? get panel => _panel;

  @override
  void initState() {
    super.initState();
    widget.settingsController.addListener(_onExternalChange);
    widget.workflowController.addListener(_onWorkflowChange);
    widget.weatherService?.addListener(_onExternalChange);
    _maintenance
      ..addListener(_onMaintenance)
      ..initialize();
    _machineSubscription = widget.de1Controller.de1.listen(_attachMachine);
    _scaleStateSubscription = widget.scaleController.connectionState.listen(
      _onScaleState,
    );
    _weightSubscription = widget.scaleController.weightSnapshot.listen(
      _onWeight,
    );
    _commandSubscription = widget.displayController?.commands.listen(
      _onDisplayCommand,
    );
    widget.displayController
      ?..attach()
      ..reportMode(_screen);
    _connectionSubscription = widget.connectionManager?.status.listen(
      _onConnectionStatus,
    );
    _shotStateSubscription = widget.de1Controller.shotState.listen(
      _onShotState,
    );
    _shotsChangedSubscription = widget.persistenceController?.shotsChanged
        .listen((_) => unawaited(_loadLastShot()));
    _clockTimer = Timer.periodic(const Duration(seconds: 10), (_) => _tick());
    _syncPhotoInterval();
    _syncPhotoShuffle();
    _restartIdleTimer();
    unawaited(_loadLastShot());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _persistDisplayedTargetYield();
      _autoConnect();
    });
  }

  @override
  void dispose() {
    widget.settingsController.removeListener(_onExternalChange);
    widget.workflowController.removeListener(_onWorkflowChange);
    widget.weatherService?.removeListener(_onExternalChange);
    _machineSubscription?.cancel();
    _snapshotSubscription?.cancel();
    _waterSubscription?.cancel();
    _scaleStateSubscription?.cancel();
    _weightSubscription?.cancel();
    _commandSubscription?.cancel();
    _connectionSubscription?.cancel();
    _shotStateSubscription?.cancel();
    _shotsChangedSubscription?.cancel();
    _clockTimer?.cancel();
    _idleTimer?.cancel();
    _noticeTimer?.cancel();
    _lastShotTimer?.cancel();
    _maintenance.dispose();
    unawaited(_committer.dispose());
    _finishReview();
    _telemetry.dispose();
    _weight.dispose();
    widget.displayController?.detach();
    super.dispose();
  }

  void enterPhotoFrame() => _go(TabletDisplayMode.photoFrame);

  void wakeFromPhotoFrame() {
    if (_screen != TabletDisplayMode.photoFrame) return;
    _go(TabletDisplayMode.home);
    if (_machine != null && _snapshot?.state.state == MachineState.sleeping) {
      unawaited(_request(MachineState.idle));
    }
  }

  void _autoConnect() {
    final manager = widget.connectionManager;
    if (!mounted || manager == null) return;
    if (_machine != null || widget.de1Controller.connectedDe1OrNull != null) {
      return;
    }
    if (manager.currentStatus.phase != ConnectionPhase.idle) return;
    unawaited(
      manager.connect().catchError((Object error) {
        _log.warning('Automatic machine connection failed', error);
      }),
    );
  }

  void _scanAndConnect() {
    final manager = widget.connectionManager;
    if (manager == null) return;
    unawaited(
      manager.scanAndConnect().catchError((Object error) {
        _log.warning('Machine scan failed', error);
        if (mounted) _showNotice('Could not reach the machine. Try again.');
      }),
    );
  }

  void _onConnectionStatus(ConnectionStatus status) {
    if (!mounted || status.phase == _connectionPhase) return;
    setState(() => _connectionPhase = status.phase);
  }

  void _onWorkflowChange() {
    _persistDisplayedTargetYield();
    _syncLiveTargets();
    _onExternalChange();
  }

  void _syncLiveTargets() {
    final mode = _liveMode;
    if (mode == null) return;
    final targets = _targetsFor(mode);
    if (targets == _liveTargets) return;
    _liveTargets = targets;
    _telemetry.retarget(targets);
  }

  void _onExternalChange() {
    _syncPhotoInterval();
    _syncPhotoShuffle();
    if (mounted) setState(() => _now = _wallNow());
  }

  void _syncPhotoInterval() {
    final photos = widget.photosService;
    final seconds = widget.settingsController.photoFrameIntervalSeconds;
    if (photos == null || photos.slideIntervalSeconds == seconds) return;
    unawaited(
      photos.setSlideIntervalSeconds(seconds).catchError((Object error) {
        _log.warning('Could not apply photo frame interval', error);
      }),
    );
  }

  void _syncPhotoShuffle() {
    widget.photosService?.setShuffleEnabled(
      widget.settingsController.photoFrameShuffle,
    );
  }

  DateTime _wallNow() {
    final weather = widget.weatherService;
    return weather != null && weather.hasInternetTime
        ? weather.currentLocalTime()
        : widget.clock();
  }

  void _tick() {
    final now = _wallNow();
    if (now.minute == _now.minute && now.hour == _now.hour) return;
    if (_screen == TabletDisplayMode.live &&
        _finishAt(now) == _finishAt(_now)) {
      _now = now;
      return;
    }
    setState(() => _now = now);
  }

  void _go(TabletDisplayMode screen, {TabletPanel? panel}) {
    if (!mounted) return;
    if (screen != TabletDisplayMode.summary) _finishReview();
    setState(() {
      _screen = screen;
      _panel = screen == TabletDisplayMode.panel ? panel : null;
      _compareShotId = null;
      _editor = null;
      _preparing = null;
      _now = _wallNow();
    });
    widget.displayController?.reportMode(screen);
    _restartIdleTimer();
  }

  void _openPanel(TabletPanel panel) =>
      _go(TabletDisplayMode.panel, panel: panel);

  void _openComparison(String shotId) {
    _openPanel(TabletPanel.history);
    setState(() => _compareShotId = shotId);
  }

  void _goHome() => _go(TabletDisplayMode.home);

  void _onMaintenance() {
    if (!mounted) return;
    if (_maintenance.isActive && _screen == TabletDisplayMode.photoFrame) {
      _go(TabletDisplayMode.home);
      return;
    }
    setState(() {});
    _restartIdleTimer();
  }

  void _prepareMaintenance(MaintenanceAction action) =>
      setState(() => _preparing = action);

  Future<void> _startMaintenance(MaintenanceAction action) async {
    await _committer.flush();
    if (!mounted) return;
    setState(() => _preparing = null);
    await _maintenance.start(action);
  }

  void _closeMaintenance() {
    _maintenance.dismiss();
    _openPanel(TabletPanel.settings);
  }

  void _onDisplayCommand(TabletDisplayCommand command) {
    switch (command) {
      case TabletDisplayCommand.enterPhotoFrame:
        if (_liveMode == null && !_maintenance.isActive) enterPhotoFrame();
      case TabletDisplayCommand.wakeFromPhotoFrame:
        wakeFromPhotoFrame();
    }
  }

  bool get _idleEligible =>
      _liveMode == null &&
      !_maintenance.isActive &&
      _screen != TabletDisplayMode.photoFrame &&
      _screen != TabletDisplayMode.live;

  void _onUserActivity() {
    widget.presenceController?.heartbeat();
    _restartIdleTimer();
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    final timeout = widget.idleTimeout;
    if (timeout == null || !_idleEligible) return;
    _idleTimer = Timer(timeout, () {
      if (mounted && _idleEligible) enterPhotoFrame();
    });
  }

  void _attachMachine(De1Interface? machine) {
    if (!mounted || identical(machine, _machine)) return;
    _snapshotSubscription?.cancel();
    _waterSubscription?.cancel();
    _snapshotSubscription = null;
    _waterSubscription = null;
    setState(() {
      _machine = machine;
      _snapshot = null;
      _waterLevels = null;
      _startPolicy = startPolicyFor(machine);
      if (machine == null && _editor == QuickEditor.tank) _editor = null;
    });
    if (machine == null) {
      if (_liveMode != null) _endLive();
      return;
    }
    _snapshotSubscription = machine.currentSnapshot.listen(
      _onSnapshot,
      onError: (Object error) => _log.fine('Snapshot stream error: $error'),
    );
    _waterSubscription = machine.waterLevels.listen(
      _onWaterLevels,
      onError: (Object error) => _log.fine('Water level stream error: $error'),
    );
  }

  void _onWaterLevels(De1WaterLevels levels) {
    if (!mounted) return;
    final previous = _waterLevels;
    final previousReadiness = _readiness;
    _waterLevels = levels;
    if (_screen == TabletDisplayMode.live) return;
    if (previous?.currentLevel.floor() == levels.currentLevel.floor() &&
        previous?.refillLevel == levels.refillLevel &&
        previousReadiness == _readiness) {
      return;
    }
    setState(() {});
  }

  void _onSnapshot(MachineSnapshot snapshot) {
    if (!mounted) return;
    final state = snapshot.state.state;
    final mode = _maintenance.ownsState(state) ? null : liveModeFor(state);
    final previousReadiness = _readiness;
    final previousPolicy = _startPolicy;
    _snapshot = snapshot;
    _startPolicy = startPolicyFor(_machine);
    if (state == MachineState.skipStep && _liveMode != null) return;
    if (mode != null && mode != _liveMode) {
      if (_liveMode != null) _endLive(showSummary: false);
      _beginLive(mode, snapshot);
    } else if (mode == null && _liveMode != null) {
      _endLive();
    } else if (mode != null) {
      _continueLive(mode, snapshot);
    } else if (_readiness != previousReadiness ||
        _startPolicy != previousPolicy) {
      setState(() {});
    }
  }

  void _continueLive(LiveMode mode, MachineSnapshot snapshot) {
    _telemetry.addMachine(snapshot);
    if (_updateStage(mode, snapshot.state.substate)) setState(() {});
  }

  bool _updateStage(LiveMode mode, MachineSubstate substate) {
    final reported = brewPhaseFor(substate);
    final phase = reported == BrewPhase.gettingReady ? _phase : reported;
    final label = liveStageLabel(mode, phase, substate);
    if (phase == _phase && label == _stageLabel) return false;
    _phase = phase;
    _stageLabel = label;
    return true;
  }

  void _onShotState(ShotStateEvent event) {
    if (!mounted) return;
    final id = event.shotId;
    if (id == null) return;
    if (_liveMode == LiveMode.espresso) {
      _shotId = id;
      if (event.scaleLost != _scaleLost) {
        setState(() => _scaleLost = event.scaleLost);
      }
    }
    if (id != _shotId || !_discardsShot(event.decision)) return;
    _shotDiscarded = true;
    _review?.markNotStored();
  }

  static bool _discardsShot(ShotDecision? decision) =>
      decision != null &&
      (decision.kind == ShotDecisionKind.abort ||
          (decision.kind == ShotDecisionKind.terminal &&
              decision.reason == ShotDecisionReason.disconnected));

  void _onScaleState(device.ConnectionState state) {
    if (!mounted) return;
    setState(() {
      _scaleState = state;
      if (state != device.ConnectionState.connected) {
        _weight.value = null;
        _telemetry.clearWeight();
        if (_editor == QuickEditor.dose) _editor = null;
      }
    });
  }

  void _onWeight(WeightSnapshot snapshot) {
    if (!mounted) return;
    _weight.value = snapshot.weight;
    _telemetry.addWeight(snapshot);
    if (_panel == TabletPanel.settings && !_maintenance.isActive) {
      setState(() {});
    }
  }

  bool get _scaleConnected => _scaleState == device.ConnectionState.connected;

  void _beginLive(LiveMode mode, MachineSnapshot snapshot) {
    unawaited(_committer.flush());
    _liveMode = mode;
    _phase = BrewPhase.gettingReady;
    _stageLabel = '';
    _stopRequested = false;
    _scaleLost = false;
    _shotDiscarded = false;
    _shotId = mode == LiveMode.espresso
        ? widget.de1Controller.currentShotState.shotId
        : null;
    final targets = _liveTargets = _targetsFor(mode);
    _telemetry
      ..begin(mode, targets, weight: _weight.value)
      ..addMachine(snapshot);
    _updateStage(mode, snapshot.state.substate);
    _go(TabletDisplayMode.live);
  }

  void _endLive({bool showSummary = true}) {
    final mode = _liveMode;
    if (mode == null) return;
    _telemetry.end();
    _summary = _buildSummary(mode);
    _liveMode = null;
    if (mode == LiveMode.espresso && widget.persistenceController == null) {
      _scheduleLastShotRefresh();
    }
    if (showSummary && _screen == TabletDisplayMode.live) {
      if (mode == LiveMode.espresso) {
        _review = _beginReview();
        _go(TabletDisplayMode.summary);
      } else {
        _summary = null;
        _goHome();
      }
    } else {
      setState(() {});
    }
  }

  bool get _storesShots =>
      _workflow.profile.beverageType != BeverageType.cleaning &&
      _workflow.profile.beverageType != BeverageType.calibrate;

  ShotReviewSession? _beginReview() {
    final editor = _shotEditor;
    final shotId = _shotId;
    if (editor == null || shotId == null || _shotDiscarded || !_storesShots) {
      return null;
    }
    return ShotReviewSession.awaiting(
      shotId: shotId,
      editor: editor,
      context: _workflow.context,
    );
  }

  void _finishReview() {
    final session = _review;
    if (session == null) return;
    _review = null;
    unawaited(
      session.finish().then((saved) {
        if (!saved) _reportShotNotSaved();
      }),
    );
  }

  void _reportShotNotSaved() {
    if (mounted) _showNotice('Your changes to that shot were not saved.');
  }

  LiveTargets _targetsFor(LiveMode mode) => LiveTargets(
    seconds: _expectedSeconds(mode),
    weight: switch (mode) {
      LiveMode.espresso => _targetYield,
      LiveMode.hotWater => _workflow.hotWaterData.volume.toDouble(),
      LiveMode.steam || LiveMode.flush => 0,
    },
    temperature: _targetTemperature(mode),
  );

  double _targetTemperature(LiveMode mode) => switch (mode) {
    LiveMode.espresso => workflowTemperature(_workflow),
    LiveMode.steam => _workflow.steamSettings.targetTemperature.toDouble(),
    LiveMode.hotWater => _workflow.hotWaterData.targetTemperature.toDouble(),
    LiveMode.flush => _workflow.rinseData.targetTemperature.toDouble(),
  };

  Workflow get _workflow => widget.workflowController.currentWorkflow;

  double get _targetYield => displayedTargetYield(_workflow);

  double _expectedSeconds(LiveMode mode) {
    final seconds = switch (mode) {
      LiveMode.espresso => _estimatedEspressoSeconds(),
      LiveMode.steam => _workflow.steamSettings.duration.toDouble(),
      LiveMode.hotWater => _workflow.hotWaterData.duration.toDouble(),
      LiveMode.flush => _workflow.rinseData.duration.toDouble(),
    };
    return seconds > 0 ? seconds : _defaultEspressoSeconds;
  }

  double _estimatedEspressoSeconds() {
    final total = _workflow.profile.steps.fold<double>(
      0,
      (sum, step) => sum + step.seconds,
    );
    return total <= 0 ? _defaultEspressoSeconds : total.clamp(20.0, 60.0);
  }

  String _goalLabel(LiveMode mode) => switch (mode) {
    LiveMode.espresso when !_scaleConnected || _scaleLost =>
      'No scale: stops with the recipe',
    LiveMode.espresso
        when widget.settingsController.gatewayMode == GatewayMode.full =>
      'Stops with the recipe',
    LiveMode.espresso => 'Auto-stop at ${formatGrams(_targetYield)} g',
    LiveMode.hotWater => 'Target · ${_workflow.hotWaterData.volume} ml',
    _ => 'Timed stop · ${_expectedSeconds(mode).round()} s',
  };

  String _liveTitle(LiveMode mode) => switch (mode) {
    LiveMode.espresso => _workflow.profile.title,
    LiveMode.steam => 'Steam · ${_workflow.steamSettings.targetTemperature}°C',
    LiveMode.hotWater =>
      'Hot water · ${_workflow.hotWaterData.targetTemperature}°C',
    LiveMode.flush => 'Flush · ${_workflow.rinseData.targetTemperature}°C',
  };

  LiveSummary _buildSummary(LiveMode mode) {
    final weight = _telemetry.isWeighing ? _telemetry.weight : null;
    final amount = switch (mode) {
      LiveMode.espresso =>
        weight == null ? '-' : '${weight.toStringAsFixed(1)} g',
      LiveMode.hotWater when weight != null => '${weight.round()} ml',
      _ => _telemetry.readout.value.value,
    };
    return LiveSummary(
      mode: mode,
      title: _liveTitle(mode),
      stopped: _stopRequested,
      duration: _telemetry.elapsed,
      amountLabel: amount,
      amount: weight,
      amountCaption: mode == LiveMode.espresso ? 'In your cup' : 'Delivered',
      temperature: _targetTemperature(mode),
    );
  }

  Future<void> _loadLastShot() async {
    final storage = widget.shotStorage;
    if (storage == null) return;
    try {
      final shot = await storage.getLatestShotMeta();
      if (!mounted) return;
      _lastShot = shot;
      if (_screen != TabletDisplayMode.live) setState(() {});
    } catch (error) {
      _log.fine('Could not load the latest shot: $error');
    }
  }

  void _scheduleLastShotRefresh() {
    _lastShotTimer?.cancel();
    _lastShotTimer = Timer(_lastShotRefreshDelay, _loadLastShot);
  }

  void _showNotice(String message) {
    _noticeTimer?.cancel();
    setState(() => _notice = message);
    _noticeTimer = Timer(_noticeDuration, () {
      if (mounted) setState(() => _notice = null);
    });
  }

  Future<void> _request(MachineState state) async {
    if (_machine == null) {
      _showNotice('Connect your machine first');
      return;
    }
    try {
      await widget.de1Controller.requestMachineState(state);
    } catch (error) {
      _log.warning('Machine request $state failed', error);
      if (mounted) _showNotice('The machine did not respond. Try again.');
    }
  }

  void _start(LiveMode mode) => _request(mode.machineState);

  void _persistDisplayedTargetYield() {
    if (_workflow.profile.beverageType == BeverageType.cleaning ||
        _workflow.profile.beverageType == BeverageType.calibrate) {
      return;
    }
    final stored = _workflow.context?.targetYield;
    if (stored != null && stored > 0) return;
    _setTargetYield(_targetYield);
  }

  void _stop() {
    _stopRequested = true;
    if (_liveMode == LiveMode.espresso) {
      widget.de1Controller.recordStopIntent(ShotDecisionReason.appStop);
    }
    _request(MachineState.idle);
  }

  void _openEditor(QuickEditor editor) => setState(() => _editor = editor);

  void _closeEditor() {
    unawaited(_committer.flush());
    setState(() => _editor = null);
  }

  Future<bool> _saveEdit(WorkflowEdit edit) =>
      _reportFailure(_committer.commit(edit));

  Future<bool> _saveSteamPurgeMode(int mode) => _reportFailure(
    _committer.commitMachineSetting(
      'steamPurgeMode',
      (controller) => controller.updateMachineSettings(steamPurgeMode: mode),
    ),
  );

  Future<bool> _saveRefillLevel(int millimeters) => _reportFailure(
    _committer.commitMachineSetting(
      'refillLevel',
      (controller) => controller.updateRefillLevel(millimeters),
    ),
  );

  Future<bool> _reportFailure(Future<CommitResult> commit) async {
    final result = await commit;
    if (!result.isSaved && mounted) {
      _showNotice('The machine did not save that. Try again.');
    }
    return result.isSaved;
  }

  void _useDose(double grams) {
    final context = _workflow.context ?? const WorkflowContext();
    widget.workflowController.updateWorkflow(
      context: context.copyWith(targetDoseWeight: grams),
    );
    _closeEditor();
    _showNotice('Dose set to ${formatGrams(grams)} g');
  }

  void _skip() {
    unawaited(
      widget.de1Controller
          .requestShotStepSkip(() => _liveMode == LiveMode.espresso)
          .catchError((Object error) {
            _log.warning('Skip step failed', error);
            return false;
          }),
    );
  }

  Future<void> _extendSteam() async {
    try {
      final seconds = await widget.de1Controller.extendSteamDuration(
        _steamExtensionSeconds,
      );
      if (mounted && _liveMode == LiveMode.steam) {
        _telemetry.extendTo(seconds.toDouble());
      }
    } catch (error) {
      _log.warning('Steam extension failed', error);
      if (mounted) _showNotice('The machine did not add time. Try again.');
    }
  }

  void _useGrind(String setting) {
    final context = _workflow.context ?? const WorkflowContext();
    widget.workflowController.updateWorkflow(
      context: context.copyWith(grinderSetting: setting),
    );
  }

  void _setTargetYield(double grams) {
    final context = _workflow.context ?? const WorkflowContext();
    widget.workflowController.updateWorkflow(
      context: context.copyWith(targetYield: grams),
    );
  }

  Future<void> _openRoute(String routeName) =>
      Navigator.of(context).pushNamed(routeName);

  void _onApplied(String message) {
    _goHome();
    _showNotice(message);
  }

  Widget? _buildEditor() {
    final editor = _editor;
    if (editor == null) return null;
    return QuickEditorView(
      editor: editor,
      workflow: _workflow,
      startPolicy: _startPolicy,
      waterLevels: _waterLevels,
      scaleWeight: _weight,
      onEdit: _saveEdit,
      loadSteamPurgeMode: _machine?.getSteamPurgeMode,
      onSteamPurgeMode: _saveSteamPurgeMode,
      onRefillLevel: _saveRefillLevel,
      onUseDose: _useDose,
      onClose: _closeEditor,
    );
  }

  Widget? _buildScaleStrip() {
    if (!_scaleConnected || _liveMode == LiveMode.espresso) return null;
    return ScaleStrip(
      weight: _weight,
      onTare: widget.scaleController.tare,
      onTareFailed: () => _showNotice('Scale did not zero. Try again.'),
      onWeightTap: () => _openEditor(QuickEditor.dose),
    );
  }

  MachineReadiness get _readiness => MachineReadiness.resolve(
    machineName: _machine?.name,
    snapshot: _snapshot,
    waterLevels: _waterLevels,
    fallbackTargetTemperature: workflowTemperature(_workflow),
  );

  DialFinish _finishAt(DateTime now) => resolveDialFinish(
    storedFinish: widget.settingsController.dialThemeFinish,
    autoDayNight: widget.settingsController.dialAutoDayNight,
    now: now,
  );

  DialTheme get _theme => DialTheme.of(_finishAt(_now));

  @override
  Widget build(BuildContext context) {
    final theme = _theme;
    final materialTheme = Theme.of(context);
    return DialThemeScope(
      theme: theme,
      child: Theme(
        key: const Key('tablet-dial-theme'),
        data: materialTheme.copyWith(
          textTheme: materialTheme.textTheme.apply(fontFamily: dialFontFamily),
          primaryTextTheme: materialTheme.primaryTextTheme.apply(
            fontFamily: dialFontFamily,
          ),
        ),
        child: Scaffold(
          backgroundColor: theme.backdrop.last,
          resizeToAvoidBottomInset: false,
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _onUserActivity(),
            child: DialCanvas(
              child: KeyedSubtree(
                key: ValueKey(
                  'tablet-${_screen.wireName}-${_panel?.name}'
                  '-${_preparing?.name}-${_maintenance.run?.action.name}',
                ),
                child: _buildScreen(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScreen() {
    final mode = _liveMode;
    if (_screen == TabletDisplayMode.live && mode != null) {
      return _buildLive(mode);
    }
    final maintenanceView = _buildMaintenance();
    if (maintenanceView != null) return maintenanceView;
    return switch (_screen) {
      TabletDisplayMode.photoFrame => AmbientPhotoFrameView(
        photosService: widget.photosService,
        weatherService: widget.weatherService,
        readiness: _readiness,
        now: _now,
        onWake: wakeFromPhotoFrame,
        intervalSeconds: widget.settingsController.photoFrameIntervalSeconds,
        transition: PhotoFrameTransition.fromStorageKey(
          widget.settingsController.photoFrameTransition,
        ),
        fit: photoFrameBoxFit(widget.settingsController.photoFrameFillMode),
        weatherEnabled: widget.settingsController.photoFrameWeatherEnabled,
      ),
      TabletDisplayMode.summary when _summary != null => ShotSummaryView(
        summary: _summary!,
        onDone: _goHome,
        onPhotoFrame: enterPhotoFrame,
        review: _review,
        samples: _telemetry.samples,
        onUseGrind: _useGrind,
        onCompare: widget.shotStorage == null ? null : _openComparison,
        onOpenHistory: _summary!.mode == LiveMode.espresso
            ? () => _openPanel(TabletPanel.history)
            : null,
      ),
      TabletDisplayMode.panel when _panel != null => _buildPanel(_panel!),
      _ => _buildHome(),
    };
  }

  Widget? _buildMaintenance() {
    if (_screen == TabletDisplayMode.photoFrame) return null;
    final run = _maintenance.run;
    if (run != null) {
      return MaintenanceRunView(
        maintenance: _maintenance,
        run: run,
        onDone: _closeMaintenance,
      );
    }
    final preparing = _preparing;
    if (preparing == null) return null;
    return MaintenancePrepareView(
      action: preparing,
      block: _maintenance.startBlock,
      startPolicy: _startPolicy,
      onStart: () => _startMaintenance(preparing),
      onBack: () => setState(() => _preparing = null),
    );
  }

  Widget _buildHome() {
    return DialHomeView(
      workflow: _workflow,
      readiness: _readiness,
      startPolicy: _startPolicy,
      waterLevels: _waterLevels,
      scaleConnected: _scaleConnected,
      now: _now,
      weather: widget.weatherService?.snapshot,
      lastShot: _lastShot,
      notice: _notice,
      connectionPhase: _connectionPhase,
      onConnectTap: widget.connectionManager == null ? null : _scanAndConnect,
      onTargetChanged: _setTargetYield,
      onStart: _start,
      onOpenEditor: _openEditor,
      onSleep: () => _request(MachineState.sleeping),
      onWake: () => _request(MachineState.idle),
      editor: _buildEditor(),
      scaleStrip: _buildScaleStrip(),
      onOpenRecipes: () => _openPanel(TabletPanel.recipes),
      onOpenHistory: () => _openPanel(TabletPanel.history),
      onOpenWeather: () => _openPanel(TabletPanel.weather),
      onOpenSettings: () => _openPanel(TabletPanel.settings),
      onOpenPhotoFrame: enterPhotoFrame,
    );
  }

  Widget _buildLive(LiveMode mode) {
    return LiveBrewView(
      mode: mode,
      machineName: _machine?.name ?? 'Machine',
      title: _liveTitle(mode),
      phase: _phase,
      stageLabel: _stageLabel,
      telemetry: _telemetry,
      hasScale: _scaleConnected,
      goalLabel: _notice ?? _goalLabel(mode),
      onStop: _stop,
      onSkip: mode == LiveMode.espresso && _canSkip ? _skip : null,
      onExtend: mode == LiveMode.steam && _stageLabel == mode.activeLabel
          ? _extendSteam
          : null,
    );
  }

  bool get _canSkip =>
      _phase == BrewPhase.soaking || _phase == BrewPhase.pouring;

  Widget _buildPanel(TabletPanel panel) => switch (panel) {
    TabletPanel.recipes => RecipesPanel(
      profileController: widget.profileController,
      workflowController: widget.workflowController,
      beanStorage: widget.beanStorage,
      grinderStorage: widget.grinderStorage,
      now: _now,
      onBack: _goHome,
      onApplied: (title) => _onApplied('$title is ready'),
    ),
    TabletPanel.history => ShotHistoryPanel(
      storage: widget.shotStorage,
      editor: _shotEditor,
      compareShotId: _compareShotId,
      onUseGrind: _useGrind,
      onEditNotSaved: _reportShotNotSaved,
      workflowController: widget.workflowController,
      now: _now,
      onBack: _goHome,
      onRepeated: (title) => _onApplied('Loaded $title from history'),
    ),
    TabletPanel.weather => WeatherPanel(
      weatherService: widget.weatherService,
      onBack: _goHome,
    ),
    TabletPanel.settings => SettingsPanel(
      settingsController: widget.settingsController,
      photosService: widget.photosService,
      weatherService: widget.weatherService,
      mcpServerService: widget.mcpServerService,
      maintenance: _maintenance,
      presenceController: widget.presenceController,
      batteryController: widget.batteryController,
      pluginLoaderService: widget.pluginLoaderService,
      machineInfo: _machine?.machineInfo,
      refillLevel: _waterLevels?.refillLevel.round(),
      onPrepareMaintenance: _prepareMaintenance,
      onRefillLevel: _saveRefillLevel,
      readiness: _readiness,
      machineName: _machine?.name,
      scaleConnected: _scaleConnected,
      scaleWeight: _weight.value,
      now: _now,
      onBack: _goHome,
      onWakeMachine: () => _request(MachineState.idle),
      onSleepMachine: () => _request(MachineState.sleeping),
      onShowPhotoFrame: enterPhotoFrame,
      onOpenRoute: _openRoute,
    ),
  };
}
