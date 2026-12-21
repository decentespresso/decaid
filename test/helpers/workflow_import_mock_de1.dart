import 'dart:async';

import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:rxdart/rxdart.dart';

import 'test_de1.dart';

Workflow workflowWith({
  String id = 'workflow-1',
  String name = 'Test Workflow',
  String description = 'Test Description',
  int steamTemperature = 150,
  int steamDuration = 50,
  double steamFlow = 0.8,
  double steamStopAtTemperature = 0.0,
  int hotWaterTemperature = 75,
  int hotWaterDuration = 30,
  int hotWaterVolume = 50,
  double hotWaterFlow = 10.0,
  int rinseDuration = 10,
  double rinseFlow = 6.0,
  int rinseTemperature = 90,
  String? grinderSetting,
}) {
  return Workflow(
    id: id,
    name: name,
    description: description,
    profile: const Profile(
      version: '2',
      title: 'Test Profile',
      notes: '',
      author: 'test',
      beverageType: BeverageType.espresso,
      steps: [
        ProfileStepPressure(
          name: 'pour',
          transition: TransitionType.fast,
          volume: 100,
          seconds: 30,
          temperature: 93,
          sensor: TemperatureSensor.coffee,
          pressure: 9,
        ),
      ],
      targetWeight: 36.0,
      targetVolumeCountStart: 0,
      tankTemperature: 0,
    ),
    context: WorkflowContext(
      targetDoseWeight: 18.0,
      targetYield: 36.0,
      grinderSetting: grinderSetting,
    ),
    steamSettings: SteamSettings(
      targetTemperature: steamTemperature,
      duration: steamDuration,
      flow: steamFlow,
      stopAtTemperature: steamStopAtTemperature,
    ),
    hotWaterData: HotWaterData(
      targetTemperature: hotWaterTemperature,
      duration: hotWaterDuration,
      volume: hotWaterVolume,
      flow: hotWaterFlow,
    ),
    rinseData: RinseData(
      targetTemperature: rinseTemperature,
      duration: rinseDuration,
      flow: rinseFlow,
    ),
  );
}

void wireWorkflowImports(
  WorkflowController workflowController,
  De1Controller de1Controller,
) {
  workflowController.addListener(() {
    de1Controller.defaultWorkflow = workflowController.currentWorkflow;
  });
  de1Controller.defaultWorkflow = workflowController.currentWorkflow;
  bindImportedWorkflowSync(workflowController, de1Controller);
}

Future<void> applyImportedWorkflow(
  WorkflowController workflowController,
  De1Controller de1Controller,
  Workflow updated,
) {
  final previous = workflowController.currentWorkflow;
  workflowController.setWorkflow(updated);
  de1Controller.defaultWorkflow = workflowController.currentWorkflow;
  return de1Controller.synchronizeImportedWorkflowSettings(
    previousWorkflow: previous,
    updatedWorkflow: updated,
    latestWorkflow: () => workflowController.currentWorkflow,
  );
}

class WorkflowImportMockDe1 extends TestDe1 {
  WorkflowImportMockDe1({
    super.deviceId,
    super.serialNumber,
    Workflow? initialWorkflow,
    int? initialSteamTemperature,
    int? initialSteamDuration,
    double? initialSteamFlow,
    int? initialHotWaterTemperature,
    int? initialHotWaterDuration,
    int? initialHotWaterVolume,
    double? initialHotWaterFlow,
    int? initialRinseDuration,
    double? initialRinseFlow,
    int? initialRinseTemperature,
    bool readyState = true,
    bool seedShotSettings = true,
    bool seedMachineState = true,
  }) : _ready = BehaviorSubject<bool>.seeded(readyState),
       _shotSettingsSubject = BehaviorSubject<De1ShotSettings>(),
       _unseededSnapshots = seedMachineState
           ? null
           : BehaviorSubject<MachineSnapshot>(),
       _steamFlow =
           initialSteamFlow ?? initialWorkflow?.steamSettings.flow ?? 0.8,
       _hotWaterFlow =
           initialHotWaterFlow ?? initialWorkflow?.hotWaterData.flow ?? 10.0,
       _flushFlow = initialRinseFlow ?? initialWorkflow?.rinseData.flow ?? 6.0,
       _flushTimeout =
           (initialRinseDuration ?? initialWorkflow?.rinseData.duration ?? 10)
               .toDouble(),
       _flushTemperature =
           (initialRinseTemperature ??
                   initialWorkflow?.rinseData.targetTemperature ??
                   90)
               .toDouble(),
       _fanThreshold = 55,
       super() {
    final workflowSteamTemp = initialWorkflow?.steamSettings.targetTemperature;
    final wireSteamTemp =
        initialSteamTemperature ??
        (initialWorkflow == null
            ? 150
            : (workflowSteamTemp != null && workflowSteamTemp >= 135
                  ? workflowSteamTemp
                  : 0));
    final settings = De1ShotSettings(
      steamSetting: 0,
      targetSteamTemp: wireSteamTemp,
      targetSteamDuration:
          initialSteamDuration ?? initialWorkflow?.steamSettings.duration ?? 50,
      targetHotWaterTemp:
          initialHotWaterTemperature ??
          initialWorkflow?.hotWaterData.targetTemperature ??
          75,
      targetHotWaterVolume:
          initialHotWaterVolume ?? initialWorkflow?.hotWaterData.volume ?? 50,
      targetHotWaterDuration:
          initialHotWaterDuration ??
          initialWorkflow?.hotWaterData.duration ??
          30,
      targetShotVolume: 36,
      groupTemp: 94,
    );
    _currentShotSettings = settings;
    if (seedShotSettings) {
      _shotSettingsSubject.add(settings);
    }
  }

  final BehaviorSubject<bool> _ready;
  final BehaviorSubject<De1ShotSettings> _shotSettingsSubject;
  final BehaviorSubject<MachineSnapshot>? _unseededSnapshots;
  late De1ShotSettings _currentShotSettings;

  double _steamFlow;
  double _hotWaterFlow;
  double _flushFlow;
  double _flushTimeout;
  double _flushTemperature;
  int _fanThreshold;

  final List<String> writes = [];
  final Map<String, int> writeCounts = {};
  final List<De1ShotSettings> writtenShotSettings = [];
  final Set<String> _failNext = {};
  final Set<String> _failAlways = {};
  final Set<String> _failAfterBlock = {};
  final List<Completer<void>> _changeWaiters = [];

  String? blockedOp;
  Completer<void>? opEntered;
  Completer<void>? opRelease;

  De1ShotSettings get currentShotSettings => _currentShotSettings;
  double get actualSteamFlow => _steamFlow;
  double get actualHotWaterFlow => _hotWaterFlow;
  double get actualRinseFlow => _flushFlow;
  double get actualRinseDuration => _flushTimeout;
  double get actualRinseTemperature => _flushTemperature;
  int get fanThreshold => _fanThreshold;

  void clearRecordedWrites() {
    writes.clear();
    writeCounts.clear();
    writtenShotSettings.clear();
  }

  void failNext(String kind) => _failNext.add(kind);

  void failAlways(String kind) => _failAlways.add(kind);

  void blockNext(String kind) {
    blockedOp = kind;
    opEntered = Completer<void>();
    opRelease = Completer<void>();
  }

  void blockNextAndFail(String kind) {
    blockNext(kind);
    _failAfterBlock.add(kind);
  }

  Future<void> waitUntil(bool Function() predicate) async {
    while (!predicate()) {
      final waiter = Completer<void>();
      _changeWaiters.add(waiter);
      await waiter.future;
    }
  }

  void _notifyChanged() {
    final waiters = List<Completer<void>>.of(_changeWaiters);
    _changeWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> _performWrite(
    String kind,
    String detail,
    Future<void> Function() apply,
  ) async {
    writes.add(detail);
    writeCounts[kind] = (writeCounts[kind] ?? 0) + 1;
    try {
      if (_failAlways.contains(kind) || _failNext.remove(kind)) {
        throw StateError('Injected $kind failure');
      }
      await apply();
      if (blockedOp == kind) {
        blockedOp = null;
        final entered = opEntered;
        final release = opRelease;
        if (entered != null && !entered.isCompleted) entered.complete();
        if (release != null) await release.future;
        if (_failAfterBlock.remove(kind)) {
          throw StateError('Injected $kind failure');
        }
      }
    } finally {
      _notifyChanged();
    }
  }

  @override
  Stream<bool> get ready => _ready.stream;

  void setReady(bool ready) {
    if (!_ready.isClosed) _ready.add(ready);
  }

  @override
  Stream<De1ShotSettings> get shotSettings => _shotSettingsSubject.stream;

  @override
  void emitShotSettings(De1ShotSettings settings) {
    _currentShotSettings = settings;
    if (!_shotSettingsSubject.isClosed) {
      _shotSettingsSubject.add(settings);
    }
    _notifyChanged();
  }

  @override
  Future<void> updateShotSettings(De1ShotSettings newSettings) {
    return _performWrite('shotSettings', 'shotSettings', () async {
      _currentShotSettings = newSettings;
      writtenShotSettings.add(newSettings);
      if (!_shotSettingsSubject.isClosed) {
        _shotSettingsSubject.add(newSettings);
      }
    });
  }

  @override
  Future<void> setFanThreshhold(int temp) {
    return _performWrite('fan', 'fan:$temp', () async {
      _fanThreshold = temp;
    });
  }

  @override
  Future<int> getFanThreshhold() async => _fanThreshold;

  @override
  Future<double> getSteamFlow() async => _steamFlow;

  @override
  Future<void> setSteamFlow(double newFlow) {
    return _performWrite('steamFlow', 'steamFlow:$newFlow', () async {
      _steamFlow = newFlow;
    });
  }

  @override
  Future<double> getHotWaterFlow() async => _hotWaterFlow;

  @override
  Future<void> setHotWaterFlow(double newFlow) {
    return _performWrite('hotWaterFlow', 'hotWaterFlow:$newFlow', () async {
      _hotWaterFlow = newFlow;
    });
  }

  @override
  Future<double> getFlushFlow() async => _flushFlow;

  @override
  Future<void> setFlushFlow(double newFlow) {
    return _performWrite('flushFlow', 'flushFlow:$newFlow', () async {
      _flushFlow = newFlow;
    });
  }

  @override
  Future<double> getFlushTimeout() async => _flushTimeout;

  @override
  Future<void> setFlushTimeout(double newTimeout) {
    return _performWrite('flushTimeout', 'flushTimeout:$newTimeout', () async {
      _flushTimeout = newTimeout;
    });
  }

  @override
  Future<double> getFlushTemperature() async => _flushTemperature;

  @override
  Future<void> setFlushTemperature(double newTemp) {
    return _performWrite('flushTemp', 'flushTemp:$newTemp', () async {
      _flushTemperature = newTemp;
    });
  }

  bool get hasSnapshotListener =>
      _unseededSnapshots?.hasListener ?? snapshotSubject.hasListener;

  @override
  Stream<MachineSnapshot> get currentSnapshot =>
      _unseededSnapshots?.stream ?? super.currentSnapshot;

  @override
  void emitSnapshot(MachineSnapshot snapshot) {
    final unseeded = _unseededSnapshots;
    if (unseeded != null) {
      unseeded.add(snapshot);
    } else {
      super.emitSnapshot(snapshot);
    }
    _notifyChanged();
  }

  void emitMachineStateError(Object error) {
    final unseeded = _unseededSnapshots;
    if (unseeded != null) {
      unseeded.addError(error, StackTrace.current);
    } else {
      snapshotSubject.addError(error, StackTrace.current);
    }
    _notifyChanged();
  }

  @override
  void emitStateAndSubstate(MachineState state, MachineSubstate substate) {
    final unseeded = _unseededSnapshots;
    if (unseeded != null) {
      unseeded.add(
        snapshotSubject.value.copyWith(
          state: MachineStateSnapshot(state: state, substate: substate),
        ),
      );
    } else {
      super.emitStateAndSubstate(state, substate);
    }
    _notifyChanged();
  }

  @override
  void setConnectionState(ConnectionState state) {
    super.setConnectionState(state);
    _notifyChanged();
  }

  bool _disposed = false;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _ready.close();
    await _shotSettingsSubject.close();
    final unseeded = _unseededSnapshots;
    if (unseeded != null) await unseeded.close();
    await super.dispose();
  }
}

Future<int> connectWorkflowImportDe1(
  De1Controller controller,
  WorkflowImportMockDe1 machine,
) async {
  await controller.connectToDe1(machine);
  final generation = await controller.initSettled
      .firstWhere((generation) => generation != null)
      .timeout(const Duration(seconds: 3));
  if (generation == null) {
    throw StateError('DE1 initialization did not settle');
  }
  return generation;
}

Future<void> flushMicrotasks([int turns = 8]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.value();
  }
}
