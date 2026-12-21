import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/connection/connection_timings.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:rxdart/rxdart.dart';

import '../helpers/fake_ble_transport.dart';
import '../helpers/fake_time.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/workflow_import_mock_de1.dart';

class _CountingRestorationAdmission extends DeviceOperationAdmission {
  int refusedMachineWriteAttempts = 0;

  @override
  AdmissionResult<HostOperationLease> tryAcquireHostOperation(
    HostOperationKind kind,
  ) {
    final result = super.tryAcquireHostOperation(kind);
    if (kind == HostOperationKind.machineWrite &&
        result.code == AdmissionRefusalCode.restorationInProgress) {
      refusedMachineWriteAttempts++;
    }
    return result;
  }
}

class _StateBoundaryUnifiedDe1 extends UnifiedDe1 {
  _StateBoundaryUnifiedDe1({
    required super.transport,
    required int steamDuration,
    required double initialSteamFlow,
  }) : _steamFlow = initialSteamFlow,
       _currentShotSettings = De1ShotSettings(
         steamSetting: 0,
         targetSteamTemp: 150,
         targetSteamDuration: steamDuration,
         targetHotWaterTemp: 75,
         targetHotWaterVolume: 50,
         targetHotWaterDuration: 30,
         targetShotVolume: 36,
         groupTemp: 94.0,
       ) {
    _shotSettingsSubject.add(_currentShotSettings);
  }

  final BehaviorSubject<bool> _readySubject = BehaviorSubject.seeded(true);
  final BehaviorSubject<De1ShotSettings> _shotSettingsSubject =
      BehaviorSubject<De1ShotSettings>();
  late De1ShotSettings _currentShotSettings;
  double _steamFlow;
  double _hotWaterFlow = 10.0;
  double _flushFlow = 6.0;
  double _flushTimeout = 10.0;
  double _flushTemperature = 90.0;
  final List<String> writes = [];
  final Map<String, int> writeCounts = {};
  final List<De1ShotSettings> writtenShotSettings = [];
  bool _disposed = false;

  De1ShotSettings get currentShotSettings => _currentShotSettings;
  double get actualSteamFlow => _steamFlow;

  @override
  Stream<bool> get ready => _readySubject.stream;

  @override
  Stream<De1ShotSettings> get shotSettings => _shotSettingsSubject.stream;

  @override
  Future<void> setFanThreshhold(int temp) async {}

  @override
  Future<void> setSteamFlow(double newFlow) async {
    writes.add('steamFlow:$newFlow');
    writeCounts['steamFlow'] = (writeCounts['steamFlow'] ?? 0) + 1;
    _steamFlow = newFlow;
  }

  @override
  Future<double> getSteamFlow() async => _steamFlow;

  @override
  Future<void> setHotWaterFlow(double newFlow) async {
    writes.add('hotWaterFlow:$newFlow');
    writeCounts['hotWaterFlow'] = (writeCounts['hotWaterFlow'] ?? 0) + 1;
    _hotWaterFlow = newFlow;
  }

  @override
  Future<double> getHotWaterFlow() async => _hotWaterFlow;

  @override
  Future<void> setFlushFlow(double newFlow) async {
    writes.add('flushFlow:$newFlow');
    writeCounts['flushFlow'] = (writeCounts['flushFlow'] ?? 0) + 1;
    _flushFlow = newFlow;
  }

  @override
  Future<double> getFlushFlow() async => _flushFlow;

  @override
  Future<void> setFlushTimeout(double newTimeout) async {
    writes.add('flushTimeout:$newTimeout');
    writeCounts['flushTimeout'] = (writeCounts['flushTimeout'] ?? 0) + 1;
    _flushTimeout = newTimeout;
  }

  @override
  Future<double> getFlushTimeout() async => _flushTimeout;

  @override
  Future<void> setFlushTemperature(double newTemp) async {
    writes.add('flushTemp:$newTemp');
    writeCounts['flushTemp'] = (writeCounts['flushTemp'] ?? 0) + 1;
    _flushTemperature = newTemp;
  }

  @override
  Future<double> getFlushTemperature() async => _flushTemperature;

  @override
  Future<void> updateShotSettings(De1ShotSettings newSettings) async {
    writes.add('shotSettings');
    writeCounts['shotSettings'] = (writeCounts['shotSettings'] ?? 0) + 1;
    _currentShotSettings = newSettings;
    writtenShotSettings.add(newSettings);
    _shotSettingsSubject.add(newSettings);
  }

  @override
  Future<void> writeSteamFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await setSteamFlow(value);
  }

  @override
  Future<void> writeHotWaterFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await setHotWaterFlow(value);
  }

  @override
  Future<void> writeFlushFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await setFlushFlow(value);
  }

  @override
  Future<void> writeFlushTimeoutForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await setFlushTimeout(value);
  }

  @override
  Future<void> writeFlushTemperatureForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await setFlushTemperature(value);
  }

  @override
  Future<void> writeShotSettingsForWorkflowImport(
    De1ShotSettings newSettings, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    beforeDispatch();
    await updateShotSettings(newSettings);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _readySubject.close();
    await _shotSettingsSubject.close();
    await super.dispose();
  }
}

class WorkflowImportTestHarness {
  WorkflowImportTestHarness({
    required this.devices,
    required this.de1,
    required this.workflow,
    required this.machine,
  });

  final DeviceController devices;
  final De1Controller de1;
  final WorkflowController workflow;
  final WorkflowImportMockDe1 machine;
  var _disposed = false;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await de1.dispose();
    await machine.dispose();
    devices.dispose();
  }
}

Future<WorkflowImportTestHarness> connectHarness({
  Workflow? initial,
  bool readyState = true,
  bool seedShotSettings = true,
  bool seedMachineState = true,
  int maxPendingDeviceWrites = 32,
  DeviceOperationAdmission? admission,
}) async {
  final initialWorkflow = initial ?? workflowWith();
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final workflow = WorkflowController()..setWorkflow(initialWorkflow);
  final de1 = De1Controller(
    controller: devices,
    admission: admission,
    maxPendingDeviceWrites: maxPendingDeviceWrites,
  );
  wireWorkflowImports(workflow, de1);
  final machine = WorkflowImportMockDe1(
    initialWorkflow: initialWorkflow,
    readyState: readyState,
    seedShotSettings: seedShotSettings,
    seedMachineState: seedMachineState,
  );
  if (readyState) {
    await connectWorkflowImportDe1(de1, machine);
    machine.clearRecordedWrites();
  } else {
    await de1.connectToDe1(machine);
  }
  final harness = WorkflowImportTestHarness(
    devices: devices,
    de1: de1,
    workflow: workflow,
    machine: machine,
  );
  addTearDown(harness.dispose);
  return harness;
}

void main() {
  group('imported workflow synchronization', () {
    test(
      'steam-only import writes only the steam group on an idle machine',
      () async {
        final harness = await connectHarness();
        final updated = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamTemperature: 160,
          steamDuration: 42,
          steamFlow: 2.0,
        );

        await applyImportedWorkflow(harness.workflow, harness.de1, updated);

        expect(harness.machine.currentShotSettings.targetSteamTemp, 160);
        expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(harness.machine.currentShotSettings.targetHotWaterTemp, 75);
        expect(harness.machine.currentShotSettings.targetHotWaterVolume, 50);
        expect(harness.machine.actualRinseDuration, 10.0);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 1);
        expect(harness.machine.writeCounts['hotWaterFlow'], isNull);
        expect(harness.machine.writeCounts['flushFlow'], isNull);
        expect(harness.machine.writeCounts['flushTimeout'], isNull);
        expect(harness.machine.writeCounts['flushTemp'], isNull);
      },
    );

    test('hot-water-only import writes only the hot-water group', () async {
      final harness = await connectHarness();
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        hotWaterTemperature: 82,
        hotWaterDuration: 25,
        hotWaterVolume: 120,
        hotWaterFlow: 10.0,
      );

      await applyImportedWorkflow(harness.workflow, harness.de1, updated);

      final settings = harness.machine.currentShotSettings;
      expect(settings.targetHotWaterTemp, 82);
      expect(settings.targetHotWaterDuration, 25);
      expect(settings.targetHotWaterVolume, 120);
      expect(harness.machine.actualHotWaterFlow, 10.0);
      expect(harness.machine.currentShotSettings.targetSteamTemp, 150);
      expect(harness.machine.writeCounts['hotWaterFlow'], 1);
      expect(harness.machine.writeCounts['shotSettings'], 1);
      expect(harness.machine.writeCounts['steamFlow'], isNull);
      expect(harness.machine.writeCounts['flushFlow'], isNull);
      expect(harness.machine.writeCounts['flushTimeout'], isNull);
    });

    test('rinse-only import writes only the rinse group', () async {
      final harness = await connectHarness();
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        rinseDuration: 8,
        rinseFlow: 4.5,
        rinseTemperature: 92,
      );

      await applyImportedWorkflow(harness.workflow, harness.de1, updated);

      expect(harness.machine.actualRinseDuration, 8.0);
      expect(harness.machine.actualRinseFlow, 4.5);
      expect(harness.machine.actualRinseTemperature, 92.0);
      expect(harness.machine.writeCounts['flushTimeout'], 1);
      expect(harness.machine.writeCounts['flushFlow'], 1);
      expect(harness.machine.writeCounts['flushTemp'], 1);
      expect(harness.machine.writeCounts['steamFlow'], isNull);
      expect(harness.machine.writeCounts['hotWaterFlow'], isNull);
      expect(harness.machine.writeCounts['shotSettings'], isNull);
    });

    test(
      'multi-group import writes every changed group independently',
      () async {
        final harness = await connectHarness();
        final updated = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamTemperature: 160,
          steamDuration: 42,
          steamFlow: 2.0,
          hotWaterTemperature: 82,
          hotWaterVolume: 120,
          rinseDuration: 8,
          rinseFlow: 4.5,
        );

        await applyImportedWorkflow(harness.workflow, harness.de1, updated);

        final settings = harness.machine.currentShotSettings;
        expect(settings.targetSteamTemp, 160);
        expect(settings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(settings.targetHotWaterTemp, 82);
        expect(settings.targetHotWaterVolume, 120);
        expect(harness.machine.actualRinseDuration, 8.0);
        expect(harness.machine.actualRinseFlow, 4.5);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['hotWaterFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 2);
        expect(harness.machine.writeCounts['flushTimeout'], 1);
        expect(harness.machine.writeCounts['flushFlow'], 1);
        expect(harness.machine.writeCounts['flushTemp'], 1);
      },
    );

    test('stopAtTemperature-only change causes no machine writes', () async {
      final harness = await connectHarness();
      final current = harness.workflow.currentWorkflow;
      final updated = current.copyWith(
        id: current.id,
        steamSettings: current.steamSettings.copyWith(stopAtTemperature: 62.0),
      );

      await applyImportedWorkflow(harness.workflow, harness.de1, updated);

      expect(
        harness.workflow.currentWorkflow.steamSettings.stopAtTemperature,
        62.0,
      );
      expect(harness.machine.writes, isEmpty);
    });

    test('unchanged workflow import causes no machine writes', () async {
      final harness = await connectHarness();
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        name: 'Renamed only',
      );

      await applyImportedWorkflow(harness.workflow, harness.de1, updated);

      expect(harness.workflow.currentWorkflow.name, 'Renamed only');
      expect(harness.machine.writes, isEmpty);
    });

    test('generic workflow edits do not synchronize the machine', () async {
      final harness = await connectHarness();
      final current = harness.workflow.currentWorkflow;
      harness.workflow.setWorkflow(
        current.copyWith(
          id: current.id,
          steamSettings: current.steamSettings.copyWith(
            duration: 42,
            flow: 2.0,
          ),
          hotWaterData: current.hotWaterData.copyWith(volume: 120),
          rinseData: RinseData(targetTemperature: 92, duration: 8, flow: 4.5),
        ),
      );
      harness.workflow.updateWorkflow(description: 'another edit');

      await pumpEventQueue(times: 20);
      expect(harness.machine.writes, isEmpty);
    });

    test(
      'an import waits for a known idle machine state before writing',
      () async {
        final harness = await connectHarness(seedMachineState: false);
        final updated = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamDuration: 42,
          steamFlow: 2.0,
        );
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          updated,
        );
        await pumpEventQueue(times: 20);
        expect(
          harness.machine.writes,
          isEmpty,
          reason: 'an unknown machine state must not admit import writes',
        );

        harness.machine.emitStateAndSubstate(
          MachineState.espresso,
          MachineSubstate.pouring,
        );
        await pumpEventQueue(times: 20);
        expect(harness.machine.writes, isEmpty);

        harness.machine.emitStateAndSubstate(
          MachineState.idle,
          MachineSubstate.idle,
        );
        await sync.timeout(const Duration(seconds: 2));

        expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 1);
      },
    );

    test('a fallback snapshot stream error clears the known state for import writes', () async {
      final harness = await connectHarness(seedMachineState: false);
      expect(
        harness.machine.hasSnapshotListener,
        isFalse,
        reason: 'connecting alone must not observe a fallback snapshot stream',
      );
      final started = Completer<void>();
      final release = Completer<void>();
      final active = harness.de1.runDeviceWrite((_) async {
        started.complete();
        await release.future;
      });
      await started.future;

      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await flushMicrotasks();
      expect(
        harness.machine.hasSnapshotListener,
        isTrue,
        reason: 'pending import work must observe the fallback snapshot stream',
      );
      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await flushMicrotasks();
      harness.machine.emitMachineStateError(StateError('snapshot lost'));
      await flushMicrotasks();
      release.complete();
      await active;
      await pumpEventQueue(times: 20);
      expect(
        harness.machine.writes,
        isEmpty,
        reason: 'snapshot loss must clear the last known fallback state',
      );

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await sync.timeout(const Duration(seconds: 2));
      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.actualSteamFlow, 2.0);
      expect(harness.machine.hasSnapshotListener, isFalse);
    });

    test('a UnifiedDe1 state ingress that turns busy before the next snapshot holds import writes', () async {
      final transport = FakeBleTransport()..queueOnConnectResponses();
      final machine = _StateBoundaryUnifiedDe1(
        transport: transport,
        steamDuration: 50,
        initialSteamFlow: 0.8,
      );
      addTearDown(machine.dispose);
      final devices = DeviceController([MockDeviceDiscoveryService()]);
      await devices.initialize();
      final initial = workflowWith();
      final workflow = WorkflowController()..setWorkflow(initial);
      final de1 = De1Controller(controller: devices);
      wireWorkflowImports(workflow, de1);
      addTearDown(() async {
        await de1.dispose();
        devices.dispose();
      });
      await de1.connectToDe1(machine);
      await de1.initSettled
          .firstWhere((generation) => generation != null)
          .timeout(const Duration(seconds: 2));
      final cachedSnapshots = <MachineSnapshot>[];
      final snapshotSubscription = machine.currentSnapshot.listen(
        cachedSnapshots.add,
      );
      addTearDown(snapshotSubscription.cancel);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x00]);
      transport.emitNotification(Endpoint.shotSample, List<int>.filled(19, 0));
      await pumpEventQueue(times: 20);
      expect(machine.latestMachineState, MachineState.idle);
      expect(cachedSnapshots, isNotEmpty);
      expect(cachedSnapshots.last.state.state, MachineState.idle);
      machine.writes.clear();
      machine.writeCounts.clear();
      machine.writtenShotSettings.clear();

      transport.emitNotification(Endpoint.stateInfo, [0x04, 0x00]);
      await pumpEventQueue(times: 5);
      expect(machine.latestMachineState, MachineState.espresso);
      expect(
        cachedSnapshots.last.state.state,
        MachineState.idle,
        reason: 'the cached snapshot remains idle without a new shot sample',
      );

      final updated = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(workflow, de1, updated);
      await pumpEventQueue(times: 30);
      expect(
        machine.writes,
        isEmpty,
        reason:
            'the cached idle snapshot must not admit a write while '
            'latestMachineState is busy',
      );

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x00]);
      transport.emitNotification(Endpoint.shotSample, List<int>.filled(19, 0));
      await sync.timeout(const Duration(seconds: 2));
      expect(machine.currentShotSettings.targetSteamDuration, 42);
      expect(machine.actualSteamFlow, 2.0);
      expect(machine.writeCounts['steamFlow'], 1);
    });
  });

  group('import-scoped snapshot observation', () {
    test('connect and device replacement retain no snapshot listener without import work', () async {
      final harness = await connectHarness();
      expect(
        harness.machine.hasSnapshotListener,
        isFalse,
        reason: 'connecting alone must not observe machine snapshots',
      );
      await flushMicrotasks();
      expect(harness.machine.hasSnapshotListener, isFalse);

      final replacement = WorkflowImportMockDe1(
        initialWorkflow: harness.workflow.currentWorkflow,
        serialNumber: harness.machine.serialNumber,
        deviceId: harness.machine.deviceId,
      );
      addTearDown(replacement.dispose);
      harness.de1.adoptDevice(replacement);
      await flushMicrotasks();

      expect(harness.machine.hasSnapshotListener, isFalse);
      expect(
        replacement.hasSnapshotListener,
        isFalse,
        reason:
            'adopting a device without import work must not observe snapshots',
      );
    });

    test(
      'pending import observes idle and detaches once the drain settles',
      () async {
        final harness = await connectHarness();
        harness.machine.emitStateAndSubstate(
          MachineState.espresso,
          MachineSubstate.pouring,
        );
        await flushMicrotasks();
        expect(harness.machine.hasSnapshotListener, isFalse);

        final updated = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamDuration: 42,
          steamFlow: 2.0,
        );
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          updated,
        );
        await flushMicrotasks();
        expect(harness.machine.hasSnapshotListener, isTrue);
        expect(harness.machine.writes, isEmpty);

        harness.machine.emitStateAndSubstate(
          MachineState.idle,
          MachineSubstate.idle,
        );
        await sync.timeout(const Duration(seconds: 2));
        await flushMicrotasks();

        expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(
          harness.machine.hasSnapshotListener,
          isFalse,
          reason: 'the import-scoped listener must detach after settling',
        );
      },
    );

    test('replacement cancels the old observation and a late old write completion keeps the new pending observer', () async {
      final initial = workflowWith();
      final harness = await connectHarness(initial: initial);
      harness.machine.blockNext('steamFlow');
      final first = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final firstSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        first,
      );
      await harness.machine.opEntered!.future.timeout(
        const Duration(seconds: 2),
      );
      expect(harness.machine.hasSnapshotListener, isTrue);

      final replacement = WorkflowImportMockDe1(
        initialWorkflow: initial,
        serialNumber: harness.machine.serialNumber,
        deviceId: harness.machine.deviceId,
        readyState: false,
      );
      addTearDown(replacement.dispose);
      harness.de1.adoptDevice(replacement);
      await flushMicrotasks();
      expect(
        harness.machine.hasSnapshotListener,
        isFalse,
        reason: 'replacement must release the old connection observation',
      );

      replacement.emitStateAndSubstate(
        MachineState.steam,
        MachineSubstate.idle,
      );
      final second = workflowWith(
        id: initial.id,
        steamDuration: 30,
        steamFlow: 1.5,
      );
      final secondSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        second,
      );
      await flushMicrotasks();
      expect(
        replacement.hasSnapshotListener,
        isTrue,
        reason: 'pending work on the new connection must observe its machine',
      );
      expect(replacement.writes, isEmpty);

      harness.machine.opRelease!.complete();
      await pumpEventQueue(times: 20);
      expect(
        replacement.hasSnapshotListener,
        isTrue,
        reason: 'late completion of the old connection must not cancel the new observer',
      );
      expect(replacement.writes, isEmpty);

      replacement.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      replacement.setReady(true);
      await harness.de1.initSettled
          .firstWhere((generation) => generation != null)
          .timeout(const Duration(seconds: 2));
      await secondSync.timeout(const Duration(seconds: 2));
      await firstSync.timeout(const Duration(seconds: 2));
      await flushMicrotasks();

      expect(replacement.currentShotSettings.targetSteamDuration, 30);
      expect(replacement.actualSteamFlow, 1.5);
      expect(
        replacement.writes.where((write) => write.startsWith('steamFlow:')),
        ['steamFlow:1.5'],
      );
      expect(replacement.hasSnapshotListener, isFalse);
    });
  });

  group('offline and connection lifecycle', () {
    test('offline import succeeds and the next connection applies the latest workflow', () async {
      final initial = workflowWith();
      final devices = DeviceController([MockDeviceDiscoveryService()]);
      await devices.initialize();
      final workflow = WorkflowController()..setWorkflow(initial);
      final de1 = De1Controller(controller: devices);
      wireWorkflowImports(workflow, de1);
      final machine = WorkflowImportMockDe1(initialWorkflow: initial);
      addTearDown(() async {
        await de1.dispose();
        await machine.dispose();
        devices.dispose();
      });

      final updated = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
        hotWaterVolume: 120,
        rinseFlow: 4.5,
      );
      await applyImportedWorkflow(
        workflow,
        de1,
        updated,
      ).timeout(const Duration(seconds: 2));
      expect(de1.connectedDe1OrNull, isNull);
      expect(machine.writes, isEmpty);

      await connectWorkflowImportDe1(de1, machine);
      await pumpEventQueue(times: 20);

      expect(machine.currentShotSettings.targetSteamDuration, 42);
      expect(machine.actualSteamFlow, 2.0);
      expect(machine.currentShotSettings.targetHotWaterVolume, 120);
      expect(machine.actualRinseFlow, 4.5);
    });

    test(
      'disconnect invalidates pending writes for the old connection',
      () async {
        final harness = await connectHarness();
        harness.machine.emitStateAndSubstate(
          MachineState.espresso,
          MachineSubstate.pouring,
        );
        await flushMicrotasks();
        final updated = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamDuration: 42,
        );
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          updated,
        );
        await flushMicrotasks();
        expect(harness.machine.writes, isEmpty);

        harness.machine.setConnectionState(ConnectionState.disconnected);
        await sync.timeout(const Duration(seconds: 2));
        await flushMicrotasks();

        expect(harness.machine.writes, isEmpty);
        expect(harness.de1.connectedDe1OrNull, isNull);

        final replacement = WorkflowImportMockDe1(
          initialWorkflow: workflowWith(),
          serialNumber: harness.machine.serialNumber,
          deviceId: harness.machine.deviceId,
          readyState: false,
        );
        addTearDown(replacement.dispose);
        await harness.de1.connectToDe1(replacement);
        replacement.emitStateAndSubstate(
          MachineState.idle,
          MachineSubstate.idle,
        );
        await pumpEventQueue(times: 20);

        expect(replacement.writes, isEmpty);
        expect(harness.machine.writes, isEmpty);

        replacement.setReady(true);
        await harness.de1.initSettled
            .firstWhere((generation) => generation != null)
            .timeout(const Duration(seconds: 2));
        await pumpEventQueue(times: 20);

        expect(replacement.currentShotSettings.targetSteamDuration, 42);
        expect(harness.machine.writes, isEmpty);
      },
    );

    test('device replacement with the same serial invalidates pending writes for the old connection', () async {
      final initial = workflowWith();
      final harness = await connectHarness(initial: initial);
      harness.machine.emitStateAndSubstate(
        MachineState.steam,
        MachineSubstate.idle,
      );
      await flushMicrotasks();
      final updated = workflowWith(id: initial.id, steamDuration: 42);
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await flushMicrotasks();
      expect(harness.machine.writes, isEmpty);

      final replacement = WorkflowImportMockDe1(
        initialWorkflow: initial,
        serialNumber: harness.machine.serialNumber,
        deviceId: harness.machine.deviceId,
        readyState: false,
      );
      addTearDown(replacement.dispose);
      harness.de1.adoptDevice(replacement);
      await sync.timeout(const Duration(seconds: 2));
      replacement.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await pumpEventQueue(times: 20);

      expect(harness.machine.writes, isEmpty);
      expect(replacement.writes, isEmpty);

      replacement.setReady(true);
      await harness.de1.initSettled
          .firstWhere((generation) => generation != null)
          .timeout(const Duration(seconds: 2));
      await pumpEventQueue(times: 20);

      expect(replacement.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writes, isEmpty);
    });
  });

  group('busy idle and interleaving', () {
    test('busy machine persists without import writes and later applies latest values without syncing unrelated groups', () async {
      final harness = await connectHarness();
      harness.machine.emitStateAndSubstate(
        MachineState.espresso,
        MachineSubstate.pouring,
      );
      await flushMicrotasks();
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
        hotWaterVolume: 120,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await flushMicrotasks();

      expect(harness.workflow.currentWorkflow.steamSettings.duration, 42);
      expect(harness.machine.writes, isEmpty);

      final current = harness.workflow.currentWorkflow;
      harness.workflow.updateWorkflow(
        steamSettings: current.steamSettings.copyWith(flow: 2.0),
        rinseData: RinseData(targetTemperature: 92, duration: 8, flow: 4.5),
      );
      await flushMicrotasks();
      expect(harness.machine.writes, isEmpty);

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.actualSteamFlow, 2.0);
      expect(harness.machine.currentShotSettings.targetHotWaterVolume, 120);
      expect(harness.machine.actualRinseDuration, 10.0);
      expect(harness.machine.writeCounts['steamFlow'], 1);
      expect(harness.machine.writeCounts['shotSettings'], 2);
      expect(harness.machine.writeCounts['hotWaterFlow'], 1);
      expect(harness.machine.writeCounts['flushFlow'], isNull);
      expect(harness.machine.writeCounts['flushTimeout'], isNull);
      expect(harness.machine.writeCounts['flushTemp'], isNull);
      expect(
        harness.machine.writes.where((write) => write.contains('0.8')),
        isEmpty,
        reason: 'the older pending value must not be replayed',
      );
    });

    test(
      'a newer import while pending applies only the latest values',
      () async {
        final harness = await connectHarness();
        harness.machine.emitStateAndSubstate(
          MachineState.steam,
          MachineSubstate.idle,
        );
        await flushMicrotasks();
        final first = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamDuration: 42,
        );
        final second = workflowWith(
          id: harness.workflow.currentWorkflow.id,
          steamDuration: 30,
          steamFlow: 1.5,
        );
        applyImportedWorkflow(harness.workflow, harness.de1, first);
        await flushMicrotasks();
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          second,
        );
        await flushMicrotasks();

        expect(harness.machine.writes, isEmpty);

        harness.machine.emitStateAndSubstate(
          MachineState.idle,
          MachineSubstate.idle,
        );
        await sync.timeout(const Duration(seconds: 2));

        expect(harness.machine.currentShotSettings.targetSteamDuration, 30);
        expect(harness.machine.actualSteamFlow, 1.5);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 1);
        expect(
          harness.machine.writtenShotSettings.every(
            (settings) => settings.targetSteamDuration == 30,
          ),
          isTrue,
        );
      },
    );

    test('machine becoming busy after enqueue defers writes until it returns to idle', () async {
      final harness = await connectHarness();
      final started = Completer<void>();
      final release = Completer<void>();
      final active = harness.de1.runDeviceWrite((_) async {
        started.complete();
        await release.future;
      });
      await started.future;

      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await pumpEventQueue(times: 20);
      expect(harness.de1.pendingDeviceWriteCount, 1);

      harness.machine.emitStateAndSubstate(
        MachineState.espresso,
        MachineSubstate.pouring,
      );
      release.complete();
      await active;
      await pumpEventQueue(times: 20);

      expect(harness.machine.writes, isEmpty);

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writeCounts['steamFlow'], 1);
      expect(harness.machine.writeCounts['shotSettings'], 1);
    });

    test('machine becoming busy between awaits aborts the partial group and retries latest once idle', () async {
      final harness = await connectHarness();
      harness.machine.blockNext('steamFlow');
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await harness.machine.opEntered!.future.timeout(
        const Duration(seconds: 2),
      );
      harness.machine.emitStateAndSubstate(
        MachineState.steam,
        MachineSubstate.idle,
      );
      harness.machine.opRelease!.complete();
      await pumpEventQueue(times: 20);

      expect(harness.machine.currentShotSettings.targetSteamDuration, 50);
      expect(harness.machine.writeCounts['steamFlow'], 1);
      expect(harness.machine.writeCounts['shotSettings'], isNull);

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.actualSteamFlow, 2.0);
      expect(harness.machine.writeCounts['steamFlow'], 2);
      expect(harness.machine.writeCounts['shotSettings'], 1);
    });

    test('admission restoration defers import writes until host writes are admitted again', () async {
      final admission = DeviceOperationAdmission();
      final harness = await connectHarness(admission: admission);
      final restoration = admission.tryAcquireRestoration().value!;
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
      );

      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await pumpEventQueue(times: 20);
      expect(harness.machine.writes, isEmpty);

      admission.release(restoration);
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writeCounts['steamFlow'], 1);
    });

    test('restoration deferral waits for completion without retrying the refused write', () async {
      final admission = _CountingRestorationAdmission();
      final harness = await connectHarness(admission: admission);
      final restoration = admission.tryAcquireRestoration().value!;
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
      );

      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await pumpEventQueue(times: 5);
      final refusedAttempts = admission.refusedMachineWriteAttempts;
      expect(refusedAttempts, lessThanOrEqualTo(2));
      await pumpEventQueue(times: 40);
      expect(harness.machine.writes, isEmpty);
      expect(
        admission.refusedMachineWriteAttempts,
        refusedAttempts,
        reason:
            'restoration deferral must wait for the admission completion '
            'signal instead of spinning on timers',
      );
      for (var i = 0; i < 10; i++) {
        harness.machine.emitStateAndSubstate(
          MachineState.idle,
          MachineSubstate.idle,
        );
        await pumpEventQueue(times: 2);
      }
      expect(
        admission.refusedMachineWriteAttempts,
        refusedAttempts,
        reason:
            'continuously reporting idle snapshots must not reattempt '
            'admission while restoration remains active',
      );

      admission.release(restoration);
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writeCounts['steamFlow'], 1);
      expect(admission.refusedMachineWriteAttempts, refusedAttempts);
    });

    test('a restoration completion before the wait is not lost', () async {
      final admission = _CountingRestorationAdmission();
      final harness = await connectHarness(admission: admission);
      final restoration = admission.tryAcquireRestoration().value!;
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      admission.release(restoration);
      await sync.timeout(const Duration(seconds: 2));
      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writeCounts['steamFlow'], 1);
    });

    test('queue-full deferral applies after the active write completes without another snapshot', () async {
      final harness = await connectHarness(maxPendingDeviceWrites: 0);
      final started = Completer<void>();
      final release = Completer<void>();
      final active = harness.de1.runDeviceWrite((_) async {
        started.complete();
        await release.future;
      });
      await started.future;
      final updated = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      release.complete();
      await active;
      await sync.timeout(const Duration(seconds: 2));
      expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
      expect(harness.machine.writeCounts['steamFlow'], 1);
    });

    test('a newer workflow revision during group I/O applies the latest values and never writes stale group values', () async {
      final harness = await connectHarness();
      harness.machine.blockNext('steamFlow');
      final imported = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        imported,
      );
      await harness.machine.opEntered!.future.timeout(
        const Duration(seconds: 2),
      );

      final current = harness.workflow.currentWorkflow;
      harness.workflow.updateWorkflow(
        steamSettings: current.steamSettings.copyWith(duration: 30, flow: 1.5),
      );
      harness.machine.opRelease!.complete();
      await sync.timeout(const Duration(seconds: 2));

      expect(harness.machine.currentShotSettings.targetSteamDuration, 30);
      expect(harness.machine.actualSteamFlow, 1.5);
      expect(
        harness.machine.writtenShotSettings.any(
          (settings) => settings.targetSteamDuration == 42,
        ),
        isFalse,
      );
      expect(harness.machine.writtenShotSettings.last.targetSteamDuration, 30);
    });
  });

  group('request ownership', () {
    test('an in-flight write invalidation on a replacement keeps a newer same-group import', () async {
      final initial = workflowWith();
      final harness = await connectHarness(initial: initial);
      harness.machine.blockNext('steamFlow');
      final first = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final firstSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        first,
      );
      await harness.machine.opEntered!.future.timeout(
        const Duration(seconds: 2),
      );

      final replacement = WorkflowImportMockDe1(
        initialWorkflow: initial,
        serialNumber: harness.machine.serialNumber,
        deviceId: harness.machine.deviceId,
        readyState: false,
      );
      addTearDown(replacement.dispose);
      harness.de1.adoptDevice(replacement);
      replacement.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      final second = workflowWith(
        id: initial.id,
        steamDuration: 30,
        steamFlow: 1.5,
      );
      final secondSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        second,
      );
      await pumpEventQueue(times: 20);
      expect(replacement.writes, isEmpty);

      harness.machine.opRelease!.complete();
      await pumpEventQueue(times: 20);
      replacement.setReady(true);
      await harness.de1.initSettled
          .firstWhere((generation) => generation != null)
          .timeout(const Duration(seconds: 2));
      await secondSync.timeout(const Duration(seconds: 2));
      await firstSync.timeout(const Duration(seconds: 2));
      await pumpEventQueue(times: 20);

      expect(replacement.currentShotSettings.targetSteamDuration, 30);
      expect(replacement.actualSteamFlow, 1.5);
      expect(
        replacement.writes.where((write) => write.startsWith('steamFlow:')),
        ['steamFlow:1.5'],
      );
      expect(replacement.writtenShotSettings.last.targetSteamDuration, 30);
    });

    test('a newer same-group import accepted during a failed write is still applied', () async {
      final harness = await connectHarness();
      harness.machine.blockNextAndFail('shotSettings');
      final first = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final firstSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        first,
      );
      await harness.machine.opEntered!.future.timeout(
        const Duration(seconds: 2),
      );

      final second = workflowWith(
        id: harness.workflow.currentWorkflow.id,
        steamDuration: 30,
        steamFlow: 1.5,
      );
      final secondSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        second,
      );
      await pumpEventQueue(times: 20);
      expect(harness.machine.writeCounts['shotSettings'], 1);

      harness.machine.opRelease!.complete();
      await secondSync.timeout(const Duration(seconds: 2));
      await firstSync.timeout(const Duration(seconds: 2));
      await pumpEventQueue(times: 20);

      expect(harness.machine.currentShotSettings.targetSteamDuration, 30);
      expect(harness.machine.actualSteamFlow, 1.5);
      expect(harness.machine.writtenShotSettings.last.targetSteamDuration, 30);
      expect(harness.machine.writeCounts['steamFlow'], 2);
      expect(harness.machine.writeCounts['shotSettings'], 2);
    });
  });

  group('startup and failure recovery', () {
    test('a reentrant workflow edit during import notification survives reconnect startup defaults', () async {
      final initial = workflowWith();
      final devices = DeviceController([MockDeviceDiscoveryService()]);
      await devices.initialize();
      final workflow = WorkflowController()..setWorkflow(initial);
      final de1 = De1Controller(controller: devices);
      wireWorkflowImports(workflow, de1);
      final machine = WorkflowImportMockDe1(initialWorkflow: initial);
      addTearDown(() async {
        await de1.dispose();
        await machine.dispose();
        devices.dispose();
      });

      var edited = false;
      workflow.addListener(() {
        if (edited) return;
        if (workflow.currentWorkflow.steamSettings.duration == 42) {
          edited = true;
          workflow.updateWorkflow(
            hotWaterData: workflow.currentWorkflow.hotWaterData.copyWith(
              volume: 120,
            ),
          );
        }
      });
      final imported = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      workflow.setWorkflowFromImport(imported);
      await pumpEventQueue(times: 20);
      expect(workflow.currentWorkflow.hotWaterData.volume, 120);
      expect(de1.defaultWorkflow?.hotWaterData.volume, 120);

      await connectWorkflowImportDe1(de1, machine);
      await pumpEventQueue(times: 20);

      expect(machine.currentShotSettings.targetSteamDuration, 42);
      expect(machine.currentShotSettings.targetHotWaterVolume, 120);
    });

    test('older startup defaults cannot overwrite imported values after startup and import settle', () async {
      final initial = workflowWith();
      final devices = DeviceController([MockDeviceDiscoveryService()]);
      await devices.initialize();
      final workflow = WorkflowController()..setWorkflow(initial);
      final de1 = De1Controller(controller: devices);
      wireWorkflowImports(workflow, de1);
      final machine = WorkflowImportMockDe1(initialWorkflow: initial);
      machine.blockNext('steamFlow');
      addTearDown(() async {
        await de1.dispose();
        await machine.dispose();
        devices.dispose();
      });

      final connectFuture = connectWorkflowImportDe1(de1, machine);
      await machine.opEntered!.future.timeout(const Duration(seconds: 2));

      final updated = workflowWith(
        id: initial.id,
        steamTemperature: 160,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(workflow, de1, updated);
      await flushMicrotasks();
      expect(machine.writes.where((write) => write.startsWith('steamFlow:')), [
        'steamFlow:0.8',
      ]);

      machine.opRelease!.complete();
      await connectFuture;
      await sync.timeout(const Duration(seconds: 2));
      await pumpEventQueue(times: 20);

      expect(machine.currentShotSettings.targetSteamTemp, 160);
      expect(machine.currentShotSettings.targetSteamDuration, 42);
      expect(machine.actualSteamFlow, 2.0);
      expect(machine.writes.where((write) => write.startsWith('steamFlow:')), [
        'steamFlow:0.8',
        'steamFlow:2.0',
      ]);
      expect(
        machine.writtenShotSettings.last.targetSteamDuration,
        42,
        reason: 'the imported steam settings must be the last written values',
      );
    });

    test('deferred startup observes the current workflow and does not duplicate an import-owned group', () async {
      final time = FakeTime();
      final initial = workflowWith();
      late DeviceController devices;
      late WorkflowController workflow;
      late De1Controller de1;
      late WorkflowImportMockDe1 machine;

      await time.run(() async {
        devices = DeviceController([MockDeviceDiscoveryService()]);
        await devices.initialize();
        workflow = WorkflowController()..setWorkflow(initial);
        de1 = De1Controller(controller: devices);
        wireWorkflowImports(workflow, de1);
        machine = WorkflowImportMockDe1(
          initialWorkflow: initial,
          seedShotSettings: false,
        );
        await de1.connectToDe1(machine);
      });
      addTearDown(() async {
        await de1.dispose();
        await machine.dispose();
        devices.dispose();
      });

      await time.elapse(
        ConnectionTimings.initialShotSettingsTimeout +
            const Duration(milliseconds: 200),
      );
      expect(de1.connectedDe1OrNull, same(machine));

      machine.blockNext('steamFlow');
      await time.run(() async {
        machine.emitShotSettings(machine.currentShotSettings);
      });
      await time.elapse(const Duration(milliseconds: 20));
      await machine.opEntered!.future.timeout(const Duration(seconds: 2));

      final updated = workflowWith(
        id: initial.id,
        steamTemperature: 160,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      late Future<void> sync;
      await time.run(() async {
        sync = applyImportedWorkflow(workflow, de1, updated);
        workflow.updateWorkflow(
          hotWaterData: workflow.currentWorkflow.hotWaterData.copyWith(
            volume: 120,
          ),
        );
      });
      machine.opRelease!.complete();
      await time.elapse(const Duration(milliseconds: 200));
      await sync.timeout(const Duration(seconds: 2));

      expect(machine.currentShotSettings.targetSteamTemp, 160);
      expect(machine.currentShotSettings.targetSteamDuration, 42);
      expect(machine.actualSteamFlow, 2.0);
      expect(machine.currentShotSettings.targetHotWaterVolume, 120);
      expect(machine.writeCounts['fan'], 1);
      expect(
        machine.writes.where((write) => write.startsWith('steamFlow:')),
        ['steamFlow:0.8', 'steamFlow:2.0'],
        reason: 'deferred startup aborted its old steam group once import claimed it',
      );
      expect(
        machine.writtenShotSettings.any(
          (settings) =>
              settings.targetSteamDuration == 50 &&
              settings.targetHotWaterVolume == 50,
        ),
        isFalse,
        reason: 'deferred startup must not write its stale steam group',
      );
      expect(machine.writtenShotSettings.last.targetSteamDuration, 42);
    });

    test('a deferred startup import read timeout leaves its claimed group for reconnect defaults', () async {
      final records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(() {
        subscription.cancel();
        Logger.root.level = previousLevel;
      });
      final time = FakeTime();
      final initial = workflowWith();
      late DeviceController devices;
      late WorkflowController workflow;
      late De1Controller de1;
      late WorkflowImportMockDe1 machine;

      await time.run(() async {
        devices = DeviceController([MockDeviceDiscoveryService()]);
        await devices.initialize();
        workflow = WorkflowController()..setWorkflow(initial);
        de1 = De1Controller(controller: devices);
        wireWorkflowImports(workflow, de1);
        machine = WorkflowImportMockDe1(
          initialWorkflow: initial,
          seedShotSettings: false,
        );
        await de1.connectToDe1(machine);
      });
      addTearDown(() async {
        await de1.dispose();
        await machine.dispose();
        devices.dispose();
      });

      await time.elapse(
        ConnectionTimings.initialShotSettingsTimeout +
            const Duration(milliseconds: 200),
      );
      expect(de1.connectedDe1OrNull, same(machine));

      final updated = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );
      late Future<void> sync;
      await time.run(() async {
        sync = applyImportedWorkflow(workflow, de1, updated);
      });
      await time.elapse(
        ConnectionTimings.initialShotSettingsTimeout +
            const Duration(milliseconds: 200),
      );
      await sync.timeout(const Duration(seconds: 2));

      expect(
        records.any(
          (record) =>
              record.loggerName == 'De1Controller' &&
              record.level >= Level.WARNING &&
              record.message.contains('Imported workflow steam write failed'),
        ),
        isTrue,
        reason: 'the pre-write read timeout is logged and settled',
      );

      await time.run(() async {
        machine.emitShotSettings(machine.currentShotSettings);
      });
      await time.elapse(const Duration(milliseconds: 200));
      await pumpEventQueue(times: 20);

      expect(machine.writeCounts['fan'], 1);
      expect(
        machine.writeCounts['steamFlow'],
        isNull,
        reason: 'deferred startup must not apply the claimed steam group',
      );
      expect(machine.currentShotSettings.targetSteamDuration, 50);

      machine.setConnectionState(ConnectionState.disconnected);
      await pumpEventQueue(times: 10);
      final replacement = WorkflowImportMockDe1(
        initialWorkflow: initial,
        serialNumber: machine.serialNumber,
        deviceId: machine.deviceId,
      );
      addTearDown(replacement.dispose);
      await time.run(() async {
        await connectWorkflowImportDe1(de1, replacement);
      });
      await pumpEventQueue(times: 20);

      expect(replacement.currentShotSettings.targetSteamDuration, 42);
      expect(replacement.actualSteamFlow, 2.0);
    });

    test('partial write failure is logged, not retried on the same link, and reconnect restores latest settings', () async {
      final records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(() {
        subscription.cancel();
        Logger.root.level = previousLevel;
      });

      final initial = workflowWith();
      final harness = await connectHarness(initial: initial);
      harness.machine.failNext('shotSettings');
      final updated = workflowWith(
        id: initial.id,
        steamDuration: 42,
        steamFlow: 2.0,
      );

      await applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      ).timeout(const Duration(seconds: 2));
      await pumpEventQueue(times: 20);

      expect(harness.workflow.currentWorkflow.steamSettings.duration, 42);
      expect(harness.machine.actualSteamFlow, 2.0);
      expect(
        harness.machine.currentShotSettings.targetSteamDuration,
        50,
        reason: 'the interrupted group did not apply its shot settings',
      );
      expect(harness.machine.writeCounts['steamFlow'], 1);
      expect(harness.machine.writeCounts['shotSettings'], 1);
      expect(
        records.any(
          (record) =>
              record.loggerName == 'De1Controller' &&
              record.level >= Level.WARNING &&
              (record.error?.toString().contains('Injected') ?? false),
        ),
        isTrue,
      );

      await pumpEventQueue(times: 20);
      expect(
        harness.machine.writeCounts['shotSettings'],
        1,
        reason: 'no unbounded same-link retry after the backend failure',
      );

      harness.machine.setConnectionState(ConnectionState.disconnected);
      await pumpEventQueue(times: 10);
      final replacement = WorkflowImportMockDe1(
        initialWorkflow: initial,
        serialNumber: harness.machine.serialNumber,
        deviceId: harness.machine.deviceId,
      );
      addTearDown(replacement.dispose);
      await connectWorkflowImportDe1(harness.de1, replacement);
      await pumpEventQueue(times: 20);

      expect(replacement.currentShotSettings.targetSteamDuration, 42);
      expect(replacement.actualSteamFlow, 2.0);
    });
  });
}
