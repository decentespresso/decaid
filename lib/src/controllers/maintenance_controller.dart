import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

const String backflushProfileAsset =
    'assets/defaultProfiles/Cleaning__Forward_Flush_x5_2.json';

enum MaintenanceAction {
  backflush(MachineState.espresso),
  clean(MachineState.cleaning),
  steamRinse(MachineState.steamRinse),
  descale(MachineState.descaling),
  transport(MachineState.airPurge);

  final MachineState machineState;
  const MaintenanceAction(this.machineState);

  static MaintenanceAction? forFirmwareState(MachineState state) =>
      switch (state) {
        MachineState.cleaning => clean,
        MachineState.steamRinse => steamRinse,
        MachineState.descaling => descale,
        MachineState.airPurge => transport,
        _ => null,
      };
}

enum MaintenancePhase {
  loading,
  requested,
  notStarted,
  running,
  disconnected,
  finishing,
  done,
  stopped,
  failed,
}

enum MaintenanceProblem {
  noResponse,
  profileNotLoaded,
  needsWater,
  machineError,
  connectionLost,
}

enum MaintenanceBlock {
  disconnected,
  identifying,
  asleep,
  busy,
  firmwareUpdate,
}

@immutable
class MaintenanceRun {
  final MaintenanceAction action;
  final MaintenancePhase phase;
  final bool startsAtGroupHead;
  final MachineSubstate substate;
  final int profileFrame;
  final DateTime? startedAt;
  final DateTime? flowStartedAt;
  final MaintenanceProblem? problem;
  final bool recipeSent;

  const MaintenanceRun({
    required this.action,
    required this.phase,
    this.startsAtGroupHead = false,
    this.substate = MachineSubstate.idle,
    this.profileFrame = 0,
    this.startedAt,
    this.flowStartedAt,
    this.problem,
    this.recipeSent = true,
  });

  bool get isOver => switch (phase) {
    MaintenancePhase.done ||
    MaintenancePhase.stopped ||
    MaintenancePhase.failed => true,
    _ => false,
  };

  bool get hasStarted => startedAt != null;

  MaintenanceRun copyWith({
    MaintenancePhase? phase,
    MachineSubstate? substate,
    int? profileFrame,
    DateTime? startedAt,
    DateTime? flowStartedAt,
    MaintenanceProblem? problem,
    bool clearProblem = false,
    bool? recipeSent,
  }) => MaintenanceRun(
    action: action,
    phase: phase ?? this.phase,
    startsAtGroupHead: startsAtGroupHead,
    substate: substate ?? this.substate,
    profileFrame: profileFrame ?? this.profileFrame,
    startedAt: startedAt ?? this.startedAt,
    flowStartedAt: flowStartedAt ?? this.flowStartedAt,
    problem: clearProblem ? problem : problem ?? this.problem,
    recipeSent: recipeSent ?? this.recipeSent,
  );
}

Future<Profile> loadBundledBackflushProfile() async => Profile.fromJson(
  jsonDecode(await rootBundle.loadString(backflushProfileAsset, cache: false))
      as Map<String, dynamic>,
);

class MaintenanceController extends ChangeNotifier {
  static final Logger _log = Logger('MaintenanceController');

  final SettingsController settingsController;
  final WorkflowController workflowController;
  final De1Controller de1Controller;
  final Future<Profile> Function() loadBackflushProfile;
  final DateTime Function() clock;
  final Duration startTimeout;
  final Duration recoveryWindow;

  MaintenanceRun? _run;
  De1Interface? _machine;
  MachineState? _state;
  int? _refillLevel;
  MaintenanceBlock? _lastBlock;
  bool _recovering = false;
  bool _stopRequested = false;
  bool _disposed = false;
  int _attempt = 0;
  Future<void> _starting = Future<void>.value();
  Timer? _startTimer;
  Timer? _recoveryTimer;
  StreamSubscription<De1Interface?>? _machineSubscription;
  StreamSubscription<MachineSnapshot>? _snapshotSubscription;
  StreamSubscription<De1WaterLevels>? _waterSubscription;

  MaintenanceController({
    required this.settingsController,
    required this.workflowController,
    required this.de1Controller,
    this.loadBackflushProfile = loadBundledBackflushProfile,
    this.clock = DateTime.now,
    this.startTimeout = const Duration(seconds: 5),
    this.recoveryWindow = const Duration(seconds: 20),
  });

  MaintenanceRun? get run => _run;

  bool get isActive => _run != null && !_run!.isOver;

  Duration get backflushDuration => Duration(
    seconds: workflowController.currentWorkflow.profile.steps
        .fold<double>(0, (sum, step) => sum + step.seconds)
        .round(),
  );

  MaintenanceBlock? get startBlock {
    final machine = _machine;
    if (machine == null) return MaintenanceBlock.disconnected;
    if (machine.firmwareUpdateState != FirmwareUpdateState.idle) {
      return MaintenanceBlock.firmwareUpdate;
    }
    if (_state == null || startPolicyFor(machine) == StartPolicy.unknown) {
      return MaintenanceBlock.identifying;
    }
    return switch (_state!) {
      MachineState.idle || MachineState.schedIdle => null,
      MachineState.sleeping => MaintenanceBlock.asleep,
      _ => MaintenanceBlock.busy,
    };
  }

  bool ownsState(MachineState state) =>
      state == MachineState.espresso &&
      ((_recovering && _hasCleaningProfile) ||
          (isActive && _run!.action == MaintenanceAction.backflush));

  void initialize() {
    if (settingsController.pendingWorkflowRestore != null) {
      _recovering = true;
      _recoveryTimer = Timer(recoveryWindow, _abandonRecovery);
    }
    _machineSubscription = de1Controller.de1.listen(_onMachine);
  }

  Future<void> start(MaintenanceAction action) {
    if (isActive || startBlock != null) return Future<void>.value();
    final backflush = action == MaintenanceAction.backflush;
    _stopRequested = false;
    _setRun(
      MaintenanceRun(
        action: action,
        phase: backflush
            ? MaintenancePhase.loading
            : MaintenancePhase.requested,
        startsAtGroupHead:
            startsAtGroupHead(action.machineState) &&
            startPolicyFor(_machine) == StartPolicy.groupHead,
      ),
    );
    return _starting = _start(action, ++_attempt);
  }

  Future<void> stop() async {
    final run = _run;
    if (run == null || run.isOver || run.phase == MaintenancePhase.finishing) {
      return;
    }
    _stopRequested = true;
    if (run.phase == MaintenancePhase.running) {
      if (run.action == MaintenanceAction.backflush) {
        de1Controller.recordStopIntent(ShotDecisionReason.appStop);
      }
      if (!await _requestIdle()) _reportNoResponse();
      return;
    }
    _attempt++;
    _startTimer?.cancel();
    _setRun(run.copyWith(phase: MaintenancePhase.finishing));
    await _starting;
    final answered = _machine == null || await _requestIdle();
    await _end(
      MaintenancePhase.stopped,
      problem: answered ? null : MaintenanceProblem.noResponse,
    );
  }

  void dismiss() {
    if (_run?.isOver ?? false) _setRun(null);
  }

  Future<void> resendRecipe() async {
    final run = _run;
    if (run == null || !run.isOver || run.recipeSent) return;
    final sent = await _sendRecipe();
    if (identical(_run, run)) _setRun(run.copyWith(recipeSent: sent));
  }

  @override
  void dispose() {
    _disposed = true;
    _attempt++;
    _startTimer?.cancel();
    _recoveryTimer?.cancel();
    _machineSubscription?.cancel();
    _snapshotSubscription?.cancel();
    _waterSubscription?.cancel();
    super.dispose();
  }

  Future<void> _start(MaintenanceAction action, int attempt) async {
    if (action == MaintenanceAction.backflush) {
      try {
        await _loadBackflush(attempt);
      } catch (error, stackTrace) {
        _log.warning('Backflush profile not loaded', error, stackTrace);
        if (attempt == _attempt) {
          await _end(
            MaintenancePhase.failed,
            problem: MaintenanceProblem.profileNotLoaded,
          );
        }
        return;
      }
      if (attempt != _attempt) return;
      _setRun(_run!.copyWith(phase: MaintenancePhase.requested));
      if (_run!.startsAtGroupHead) return;
    }
    await _requestStart(action, attempt);
  }

  Future<void> _loadBackflush(int attempt) async {
    final profile = await loadBackflushProfile();
    if (attempt != _attempt) return;
    final current = workflowController.currentWorkflow;
    if (settingsController.pendingWorkflowRestore == null) {
      await settingsController.setPendingWorkflowRestore(
        jsonEncode(current.toJson()),
      );
    }
    if (attempt != _attempt) return;
    final context =
        workflowController.currentWorkflow.context ?? const WorkflowContext();
    workflowController.updateWorkflow(
      profile: profile,
      context: context.copyWith(targetYield: 0, clearTargetWaterVolume: true),
    );
    await de1Controller.runDeviceWrite((device) => device.setProfile(profile));
  }

  Future<void> _requestStart(MaintenanceAction action, int attempt) async {
    try {
      await de1Controller.requestMachineStateIf(
        action.machineState,
        () => attempt == _attempt,
      );
    } catch (error, stackTrace) {
      _log.warning('${action.name} was not requested', error, stackTrace);
      if (attempt == _attempt && _run?.phase == MaintenancePhase.requested) {
        await _end(
          MaintenancePhase.failed,
          problem: MaintenanceProblem.noResponse,
        );
      }
      return;
    }
    if (attempt != _attempt || _run?.phase != MaintenancePhase.requested) {
      return;
    }
    _startTimer = Timer(startTimeout, () {
      final run = _run;
      if (run?.phase == MaintenancePhase.requested) {
        _setRun(run!.copyWith(phase: MaintenancePhase.notStarted));
      }
    });
  }

  void _onMachine(De1Interface? machine) {
    if (identical(machine, _machine)) return;
    _snapshotSubscription?.cancel();
    _waterSubscription?.cancel();
    _snapshotSubscription = null;
    _waterSubscription = null;
    _machine = machine;
    _state = null;
    if (machine == null) {
      _onDisconnected();
      _notifyIfBlockChanged();
      return;
    }
    if (!isActive) _refillLevel = null;
    _snapshotSubscription = machine.currentSnapshot.listen(
      _onSnapshot,
      onError: (Object error) => _log.fine('Snapshot stream error: $error'),
    );
    _waterSubscription = machine.waterLevels.listen((levels) {
      if (!isActive) _refillLevel = levels.refillLevel.round();
    }, onError: (Object error) => _log.fine('Water stream error: $error'));
    _notifyIfBlockChanged();
  }

  void _onDisconnected() {
    final run = _run;
    if (run == null) return;
    switch (run.phase) {
      case MaintenancePhase.requested ||
          MaintenancePhase.notStarted ||
          MaintenancePhase.running:
        _startTimer?.cancel();
        _setRun(run.copyWith(phase: MaintenancePhase.disconnected));
      default:
        break;
    }
  }

  void _onSnapshot(MachineSnapshot snapshot) {
    final state = snapshot.state.state;
    final previous = _state;
    _state = state;
    if (_recovering) _recover(snapshot);
    final run = _run;
    if (run == null || run.isOver) {
      _attach(snapshot, previous);
    } else {
      _follow(run, snapshot);
    }
    _notifyIfBlockChanged();
  }

  void _attach(MachineSnapshot snapshot, MachineState? previous) {
    final action = MaintenanceAction.forFirmwareState(snapshot.state.state);
    final endsSteaming =
        action == MaintenanceAction.steamRinse &&
        previous == MachineState.steam;
    if (action == null || endsSteaming) return;
    _stopRequested = false;
    _enterRunning(
      MaintenanceRun(action: action, phase: MaintenancePhase.requested),
      snapshot,
    );
  }

  void _follow(MaintenanceRun run, MachineSnapshot snapshot) {
    final state = snapshot.state.state;
    final matches = state == run.action.machineState;
    switch (run.phase) {
      case MaintenancePhase.requested ||
              MaintenancePhase.notStarted ||
              MaintenancePhase.disconnected
          when matches:
        _enterRunning(run, snapshot);
      case MaintenancePhase.requested || MaintenancePhase.notStarted
          when state == MachineState.error:
        unawaited(
          _end(
            MaintenancePhase.failed,
            problem: MaintenanceProblem.machineError,
          ),
        );
      case MaintenancePhase.disconnected:
        unawaited(
          _end(
            MaintenancePhase.stopped,
            problem: MaintenanceProblem.connectionLost,
          ),
        );
      case MaintenancePhase.running when matches:
        _updateProgress(run, snapshot);
      case MaintenancePhase.running when state != MachineState.skipStep:
        _finishRunning(run, state);
      default:
        break;
    }
  }

  void _enterRunning(MaintenanceRun run, MachineSnapshot snapshot) {
    _startTimer?.cancel();
    _updateProgress(
      run.copyWith(
        phase: MaintenancePhase.running,
        startedAt: run.startedAt ?? clock(),
      ),
      snapshot,
      force: true,
    );
  }

  void _updateProgress(
    MaintenanceRun run,
    MachineSnapshot snapshot, {
    bool force = false,
  }) {
    final substate = snapshot.state.substate;
    final flowing =
        substate == MachineSubstate.preinfusion ||
        substate == MachineSubstate.pouring;
    final startsFlowing = flowing && run.flowStartedAt == null;
    if (!force &&
        !startsFlowing &&
        substate == run.substate &&
        snapshot.profileFrame == run.profileFrame) {
      return;
    }
    _setRun(
      run.copyWith(
        substate: substate,
        profileFrame: snapshot.profileFrame,
        flowStartedAt: startsFlowing ? clock() : null,
      ),
    );
  }

  void _finishRunning(MaintenanceRun run, MachineState state) {
    final problem = switch (state) {
      MachineState.error => MaintenanceProblem.machineError,
      MachineState.needsWater when run.action != MaintenanceAction.transport =>
        MaintenanceProblem.needsWater,
      _ => null,
    };
    final outcome = problem != null
        ? MaintenancePhase.failed
        : _stopRequested
        ? MaintenancePhase.stopped
        : MaintenancePhase.done;
    unawaited(_end(outcome, problem: problem));
  }

  Future<void> _end(
    MaintenancePhase outcome, {
    MaintenanceProblem? problem,
  }) async {
    _startTimer?.cancel();
    final attempt = ++_attempt;
    _setRun(
      _run!.copyWith(
        phase: MaintenancePhase.finishing,
        problem: problem,
        clearProblem: true,
      ),
    );
    await _restoreWorkflow();
    final sent = await _sendRecipe();
    if (attempt != _attempt) return;
    _setRun(_run!.copyWith(phase: outcome, recipeSent: sent));
  }

  bool get _hasCleaningProfile =>
      workflowController.currentWorkflow.profile.beverageType ==
      BeverageType.cleaning;

  Future<void> _restoreWorkflow() async {
    final json = settingsController.pendingWorkflowRestore;
    if (json == null) return;
    if (_hasCleaningProfile) {
      try {
        final saved = Workflow.fromRecordedJson(
          jsonDecode(json) as Map<String, dynamic>,
        );
        final current = workflowController.currentWorkflow;
        workflowController.setWorkflow(
          saved.copyWith(
            id: saved.id,
            steamSettings: current.steamSettings,
            hotWaterData: current.hotWaterData,
            rinseData: current.rinseData,
          ),
        );
      } catch (error, stackTrace) {
        _log.severe('Previous recipe is unreadable', error, stackTrace);
      }
    }
    try {
      await settingsController.setPendingWorkflowRestore(null);
    } catch (error, stackTrace) {
      _log.warning('Restore marker was not cleared', error, stackTrace);
    }
  }

  Future<bool> _sendRecipe() async {
    if (de1Controller.connectedDe1OrNull == null) return true;
    final profile = workflowController.currentWorkflow.profile;
    final refillLevel = _refillLevel;
    try {
      await de1Controller.runDeviceWrite((device) async {
        await device.setProfile(profile);
        if (refillLevel != null) await device.setRefillLevel(refillLevel);
      });
      return true;
    } catch (error, stackTrace) {
      _log.warning('Recipe was not sent back', error, stackTrace);
      return de1Controller.connectedDe1OrNull == null;
    }
  }

  void _recover(MachineSnapshot snapshot) {
    if (snapshot.state.state == MachineState.espresso && _hasCleaningProfile) {
      _recovering = false;
      _recoveryTimer?.cancel();
      _stopRequested = false;
      _enterRunning(
        const MaintenanceRun(
          action: MaintenanceAction.backflush,
          phase: MaintenancePhase.requested,
        ),
        snapshot,
      );
      return;
    }
    _abandonRecovery();
  }

  void _abandonRecovery() {
    if (!_recovering) return;
    _recovering = false;
    _recoveryTimer?.cancel();
    unawaited(_restoreWorkflow());
  }

  Future<bool> _requestIdle() async {
    try {
      await de1Controller.requestMachineState(MachineState.idle);
      return true;
    } catch (error, stackTrace) {
      _log.warning('Idle was not requested', error, stackTrace);
      return false;
    }
  }

  void _reportNoResponse() {
    final run = _run;
    if (run?.phase != MaintenancePhase.running) return;
    _setRun(run!.copyWith(problem: MaintenanceProblem.noResponse));
  }

  void _notifyIfBlockChanged() {
    final block = startBlock;
    if (_disposed || block == _lastBlock) return;
    _lastBlock = block;
    notifyListeners();
  }

  void _setRun(MaintenanceRun? run) {
    if (_disposed) return;
    _run = run;
    notifyListeners();
  }
}
