import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/ambient_photo_frame_view.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/live_brew_view.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/panels/recipes_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_history_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/weather_panel.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';

enum TabletPanel { recipes, history, weather, settings }

const Duration defaultTabletIdleTimeout = Duration(minutes: 5);
const Duration _liveTick = Duration(milliseconds: 100);
const Duration _noticeDuration = Duration(seconds: 4);
const Duration _lastShotRefreshDelay = Duration(seconds: 3);
const double _defaultEspressoSeconds = 30;

class TabletShellView extends StatefulWidget {
  static const routeName = '/tablet-dial';

  final SettingsController settingsController;
  final De1Controller de1Controller;
  final ScaleController scaleController;
  final WorkflowController workflowController;
  final StorageService? shotStorage;
  final ProfileController? profileController;
  final WeatherService? weatherService;
  final GooglePhotosPickerService? photosService;
  final McpServerService? mcpServerService;
  final TabletDisplayController? displayController;
  final ConnectionManager? connectionManager;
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
    this.profileController,
    this.weatherService,
    this.photosService,
    this.mcpServerService,
    this.displayController,
    this.connectionManager,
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
  late DateTime _now = _wallNow();

  De1Interface? _machine;
  MachineSnapshot? _snapshot;
  De1WaterLevels? _waterLevels;
  device.ConnectionState _scaleState = device.ConnectionState.discovered;
  double? _scaleWeight;

  LiveMode? _liveMode;
  DateTime? _liveStartedAt;
  BrewPhase _phase = BrewPhase.soaking;
  bool _stopRequested = false;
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
  Timer? _clockTimer;
  Timer? _liveTimer;
  Timer? _idleTimer;
  Timer? _noticeTimer;
  Timer? _lastShotTimer;

  TabletDisplayMode get screen => _screen;

  TabletPanel? get panel => _panel;

  @override
  void initState() {
    super.initState();
    widget.settingsController.addListener(_onExternalChange);
    widget.workflowController.addListener(_onExternalChange);
    widget.weatherService?.addListener(_onExternalChange);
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
    _clockTimer = Timer.periodic(const Duration(seconds: 10), (_) => _tick());
    _syncPhotoInterval();
    _syncPhotoShuffle();
    _restartIdleTimer();
    unawaited(_loadLastShot());
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoConnect());
  }

  @override
  void dispose() {
    widget.settingsController.removeListener(_onExternalChange);
    widget.workflowController.removeListener(_onExternalChange);
    widget.weatherService?.removeListener(_onExternalChange);
    _machineSubscription?.cancel();
    _snapshotSubscription?.cancel();
    _waterSubscription?.cancel();
    _scaleStateSubscription?.cancel();
    _weightSubscription?.cancel();
    _commandSubscription?.cancel();
    _connectionSubscription?.cancel();
    _clockTimer?.cancel();
    _liveTimer?.cancel();
    _idleTimer?.cancel();
    _noticeTimer?.cancel();
    _lastShotTimer?.cancel();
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
    setState(() => _now = now);
  }

  void _go(TabletDisplayMode screen, {TabletPanel? panel}) {
    if (!mounted) return;
    setState(() {
      _screen = screen;
      _panel = screen == TabletDisplayMode.panel ? panel : null;
      _now = _wallNow();
    });
    widget.displayController?.reportMode(screen);
    _restartIdleTimer();
  }

  void _openPanel(TabletPanel panel) =>
      _go(TabletDisplayMode.panel, panel: panel);

  void _goHome() => _go(TabletDisplayMode.home);

  void _onDisplayCommand(TabletDisplayCommand command) {
    switch (command) {
      case TabletDisplayCommand.enterPhotoFrame:
        if (_liveMode == null) enterPhotoFrame();
      case TabletDisplayCommand.wakeFromPhotoFrame:
        wakeFromPhotoFrame();
    }
  }

  bool get _idleEligible =>
      _liveMode == null &&
      _screen != TabletDisplayMode.photoFrame &&
      _screen != TabletDisplayMode.live;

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
      (levels) {
        if (mounted) setState(() => _waterLevels = levels);
      },
      onError: (Object error) => _log.fine('Water level stream error: $error'),
    );
  }

  void _onSnapshot(MachineSnapshot snapshot) {
    if (!mounted) return;
    final state = snapshot.state.state;
    final mode = liveModeFor(state);
    final previousReadiness = _readiness;
    _snapshot = snapshot;
    if (state == MachineState.skipStep && _liveMode != null) {
      setState(() {});
      return;
    }
    if (mode != null && mode != _liveMode) {
      if (_liveMode != null) _endLive(showSummary: false);
      _beginLive(mode, snapshot);
    } else if (mode == null && _liveMode != null) {
      _endLive();
    } else if (mode != null) {
      if (mode == LiveMode.espresso) {
        _phase = brewPhaseFor(snapshot.state.substate);
      }
      setState(() {});
    } else if (_readiness != previousReadiness) {
      setState(() {});
    }
  }

  void _onScaleState(device.ConnectionState state) {
    if (!mounted) return;
    setState(() {
      _scaleState = state;
      if (state != device.ConnectionState.connected) _scaleWeight = null;
    });
  }

  void _onWeight(WeightSnapshot snapshot) {
    if (!mounted) return;
    _scaleWeight = snapshot.weight;
    if (_liveMode != null || _panel == TabletPanel.settings) setState(() {});
  }

  bool get _scaleConnected => _scaleState == device.ConnectionState.connected;

  void _beginLive(LiveMode mode, MachineSnapshot snapshot) {
    _liveTimer?.cancel();
    _liveMode = mode;
    _liveStartedAt = widget.clock();
    _phase = brewPhaseFor(snapshot.state.substate);
    _stopRequested = false;
    _liveTimer = Timer.periodic(_liveTick, (_) {
      if (mounted) setState(() {});
    });
    _go(TabletDisplayMode.live);
  }

  void _endLive({bool showSummary = true}) {
    final mode = _liveMode;
    _liveTimer?.cancel();
    _liveTimer = null;
    if (mode == null) return;
    final summary = _buildSummary(mode);
    _liveMode = null;
    _liveStartedAt = null;
    _summary = summary;
    if (mode == LiveMode.espresso) _scheduleLastShotRefresh();
    if (showSummary && _screen == TabletDisplayMode.live) {
      _go(TabletDisplayMode.summary);
    } else {
      setState(() {});
    }
  }

  Duration get _elapsed {
    final started = _liveStartedAt;
    if (started == null) return Duration.zero;
    final elapsed = widget.clock().difference(started);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  double get _elapsedSeconds => _elapsed.inMilliseconds / 1000;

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

  bool _weighs(LiveMode mode) =>
      _scaleConnected &&
      _scaleWeight != null &&
      (mode == LiveMode.espresso ||
          (mode == LiveMode.hotWater && _workflow.hotWaterData.volume > 0));

  double _progress(LiveMode mode) {
    final weight = _scaleWeight;
    if (_weighs(mode) && weight != null) {
      final target = mode == LiveMode.espresso
          ? _targetYield
          : _workflow.hotWaterData.volume.toDouble();
      return target <= 0 ? 0 : (weight / target).clamp(0.0, 1.0);
    }
    return (_elapsedSeconds / _expectedSeconds(mode)).clamp(0.0, 1.0);
  }

  String _valueLabel(LiveMode mode) {
    final weight = _scaleWeight;
    if (_weighs(mode) && weight != null) {
      final shown = weight < 0 ? 0.0 : weight;
      return mode == LiveMode.espresso
          ? '${shown.toStringAsFixed(1)} g'
          : '${shown.round()} ml';
    }
    if (mode == LiveMode.espresso) {
      return '${(_progress(mode) * 100).round()}%';
    }
    final remaining = (_expectedSeconds(mode) - _elapsedSeconds).ceil();
    return '${remaining < 0 ? 0 : remaining} s left';
  }

  String _goalLabel(LiveMode mode) => switch (mode) {
    LiveMode.espresso when _scaleConnected =>
      'Auto-stop at ${formatGrams(_targetYield)} g',
    LiveMode.espresso => 'Timed stop · scale offline',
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
    final weight = _scaleWeight;
    final weighed = _weighs(mode) && weight != null;
    final amount = switch (mode) {
      LiveMode.espresso when weighed => '${weight.toStringAsFixed(1)} g',
      LiveMode.espresso => '-',
      LiveMode.hotWater when weighed => '${weight.round()} ml',
      _ => _valueLabel(mode),
    };
    final temperature = switch (mode) {
      LiveMode.espresso => workflowTemperature(_workflow),
      LiveMode.steam => _workflow.steamSettings.targetTemperature.toDouble(),
      LiveMode.hotWater => _workflow.hotWaterData.targetTemperature.toDouble(),
      LiveMode.flush => _workflow.rinseData.targetTemperature.toDouble(),
    };
    return LiveSummary(
      mode: mode,
      title: _liveTitle(mode),
      stopped: _stopRequested,
      duration: _elapsed,
      amountLabel: amount,
      amountCaption: mode == LiveMode.espresso ? 'In your cup' : 'Delivered',
      temperature: temperature,
    );
  }

  Future<void> _loadLastShot() async {
    final storage = widget.shotStorage;
    if (storage == null) return;
    try {
      final shot = await storage.getLatestShotMeta();
      if (mounted) setState(() => _lastShot = shot);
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

  Future<void> _brew() async {
    if (_machine != null) _persistDisplayedTargetYield();
    await _request(MachineState.espresso);
  }

  void _persistDisplayedTargetYield() {
    final stored = _workflow.context?.targetYield;
    if (stored != null && stored > 0) return;
    _setTargetYield(_targetYield);
  }

  void _stop() {
    _stopRequested = true;
    _request(MachineState.idle);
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

  void _setTargetYield(double grams) {
    final context = _workflow.context ?? const WorkflowContext();
    widget.workflowController.updateWorkflow(
      context: context.copyWith(targetYield: grams),
    );
  }

  void _openRoute(String routeName) {
    Navigator.of(context).pushNamed(routeName);
  }

  void _onApplied(String message) {
    _goHome();
    _showNotice(message);
  }

  MachineReadiness get _readiness => MachineReadiness.resolve(
    machineName: _machine?.name,
    snapshot: _snapshot,
    waterLevels: _waterLevels,
  );

  DialTheme get _theme => DialTheme.of(
    resolveDialFinish(
      storedFinish: widget.settingsController.dialThemeFinish,
      autoDayNight: widget.settingsController.dialAutoDayNight,
      now: _now,
    ),
  );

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
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _restartIdleTimer(),
            child: DialCanvas(
              child: KeyedSubtree(
                key: ValueKey('tablet-${_screen.wireName}-${_panel?.name}'),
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
        onOpenHistory: _summary!.mode == LiveMode.espresso
            ? () => _openPanel(TabletPanel.history)
            : null,
      ),
      TabletDisplayMode.panel when _panel != null => _buildPanel(_panel!),
      _ => _buildHome(),
    };
  }

  Widget _buildHome() {
    return DialHomeView(
      workflow: _workflow,
      readiness: _readiness,
      scaleConnected: _scaleConnected,
      now: _now,
      weather: widget.weatherService?.snapshot,
      lastShot: _lastShot,
      notice: _notice,
      connectionPhase: _connectionPhase,
      onConnectTap: widget.connectionManager == null ? null : _scanAndConnect,
      onTargetChanged: _setTargetYield,
      onBrew: _brew,
      onSteam: () => _start(LiveMode.steam),
      onHotWater: () => _start(LiveMode.hotWater),
      onFlush: () => _start(LiveMode.flush),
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
      progress: _progress(mode),
      valueLabel: _valueLabel(mode),
      elapsedLabel: '${_elapsedSeconds.toStringAsFixed(1)} s',
      goalLabel: _goalLabel(mode),
      onStop: _stop,
      onSkip: mode == LiveMode.espresso && _phase != BrewPhase.finishing
          ? _skip
          : null,
    );
  }

  Widget _buildPanel(TabletPanel panel) => switch (panel) {
    TabletPanel.recipes => RecipesPanel(
      profileController: widget.profileController,
      workflowController: widget.workflowController,
      onBack: _goHome,
      onApplied: (title) => _onApplied('$title is ready'),
    ),
    TabletPanel.history => ShotHistoryPanel(
      storage: widget.shotStorage,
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
      readiness: _readiness,
      machineName: _machine?.name,
      scaleConnected: _scaleConnected,
      scaleWeight: _scaleWeight,
      now: _now,
      onBack: _goHome,
      onWakeMachine: () => _request(MachineState.idle),
      onSleepMachine: () => _request(MachineState.sleeping),
      onShowPhotoFrame: enterPhotoFrame,
      onOpenRoute: _openRoute,
    ),
  };
}
