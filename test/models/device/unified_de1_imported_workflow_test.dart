import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/mock_device_discovery_service.dart';
import '../../helpers/workflow_import_mock_de1.dart';

const _watchdog = Duration(seconds: 3);

List<int> _shotSettingsFrame({
  int steamTemp = 150,
  int steamDuration = 50,
  int hotWaterTemp = 75,
  int hotWaterVolume = 50,
  int hotWaterDuration = 30,
}) => [
  0,
  steamTemp,
  steamDuration,
  hotWaterTemp,
  hotWaterVolume,
  hotWaterDuration,
  36,
  0x5e,
  0,
];

class _ImportDispatchTransport extends FakeBleTransport {
  static const int idleStateByte = 0x02;
  static const int espressoStateByte = 0x04;

  _ImportDispatchTransport() {
    machineWords.addAll({
      MMRItem.v13Model.address: 1,
      MMRItem.ghcInfo.address: 0,
      MMRItem.serialN.address: 12345,
      MMRItem.cpuFirmwareBuild.address: 1300,
      MMRItem.heaterV.address: 230,
      MMRItem.refillKitPresent.address: 0,
      MMRItem.calFlowEst.address: 1000,
      MMRItem.targetSteamFlow.address: 80,
      MMRItem.hotWaterFlowRate.address: 100,
      MMRItem.flushFlowRate.address: 60,
      MMRItem.flushTemp.address: 900,
      MMRItem.flushTimeout.address: 100,
    });
  }

  int stateByte = idleStateByte;
  List<int> machineShotSettings = _shotSettingsFrame();
  final Map<int, int> machineWords = {};

  int pendingMmrWriteTimeouts = 0;
  int pendingMmrReadTimeouts = 0;
  bool timeoutNextShotSettings = false;
  final Completer<void> reconnected = Completer<void>();
  final Completer<void> mmrWriteTimedOut = Completer<void>();
  final Completer<void> shotSettingsTimedOut = Completer<void>();

  String? gateEndpointUuid;
  int? gateAddress;
  int gateSkip = 0;
  Completer<void>? gateEntered;
  Completer<void>? gateRelease;
  Completer<void>? connectGateEntered;
  Completer<void>? connectGateRelease;

  MMRItem? _mmrItemForAddress(int address) {
    for (final item in MMRItem.values) {
      if (item.address == address) return item;
    }
    return null;
  }

  int _addressOf(Uint8List data) => (data[1] << 16) | (data[2] << 8) | data[3];

  Future<void> _awaitGate(String characteristicUUID, int? address) async {
    if (characteristicUUID != gateEndpointUuid) return;
    if (gateAddress != null && address != gateAddress) return;
    if (gateSkip > 0) {
      gateSkip--;
      return;
    }
    gateEndpointUuid = null;
    gateAddress = null;
    final entered = gateEntered;
    final release = gateRelease;
    gateEntered = null;
    gateRelease = null;
    if (entered != null && !entered.isCompleted) entered.complete();
    if (release != null) await release.future;
  }

  @override
  Future<void> connect() async {
    final entered = connectGateEntered;
    final release = connectGateRelease;
    if (entered != null && release != null) {
      connectGateEntered = null;
      connectGateRelease = null;
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    await super.connect();
    if (connectCalls > 1 && !reconnected.isCompleted) {
      reconnected.complete();
    }
  }

  @override
  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.stateInfo.uuid) {
      final frame = Uint8List(20);
      frame[0] = stateByte;
      return frame;
    }
    if (characteristicUUID == Endpoint.shotSettings.uuid) {
      return Uint8List.fromList(machineShotSettings);
    }
    return super.read(serviceUUID, characteristicUUID, timeout: timeout);
  }

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    final isMmrRead =
        characteristicUUID == Endpoint.readFromMMR.uuid && data.length >= 4;
    final isMmrWrite =
        characteristicUUID == Endpoint.writeToMMR.uuid && data.length >= 8;
    final address = isMmrRead || isMmrWrite ? _addressOf(data) : null;
    await _awaitGate(characteristicUUID, address);
    if (isMmrRead) {
      final item = _mmrItemForAddress(address!);
      final value = machineWords[address];
      if (item != null && value != null) {
        queueMmrResponseInt(item, value);
      }
    }
    if (isMmrWrite) {
      machineWords[address!] = ByteData.sublistView(data)
          .getUint32(4, Endian.little);
    }
    if (characteristicUUID == Endpoint.shotSettings.uuid && data.length >= 9) {
      machineShotSettings = List<int>.of(data);
    }
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
    if (isMmrWrite && pendingMmrWriteTimeouts > 0) {
      pendingMmrWriteTimeouts--;
      if (!mmrWriteTimedOut.isCompleted) mmrWriteTimedOut.complete();
      throw BleTimeoutException('injected MMR write timeout');
    }
    if (isMmrRead && pendingMmrReadTimeouts > 0) {
      pendingMmrReadTimeouts--;
      throw BleTimeoutException('injected MMR read timeout');
    }
    if (characteristicUUID == Endpoint.shotSettings.uuid &&
        timeoutNextShotSettings) {
      timeoutNextShotSettings = false;
      if (!shotSettingsTimedOut.isCompleted) shotSettingsTimedOut.complete();
      throw BleTimeoutException('injected shot settings timeout');
    }
  }

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    final address =
        characteristicUUID == Endpoint.writeToMMR.uuid && data.length >= 8
        ? _addressOf(data)
        : null;
    await _awaitGate(characteristicUUID, address);
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
  }

  void emitState(int state) {
    stateByte = state;
    final frame = Uint8List(20);
    frame[0] = state;
    emitNotification(Endpoint.stateInfo, frame);
    emitNotification(Endpoint.shotSample, List<int>.filled(19, 0));
  }

  List<int> mmrWriteValues(int address) => [
    for (final write in writes)
      if (write.characteristicUUID == Endpoint.writeToMMR.uuid &&
          write.data.length >= 8 &&
          _addressOf(write.data) == address)
        ByteData.sublistView(write.data).getUint32(4, Endian.little),
  ];

  List<int> get targetSteamFlowWrites =>
      mmrWriteValues(MMRItem.targetSteamFlow.address);

  List<List<int>> get shotSettingsWrites => [
    for (final write in writes)
      if (write.characteristicUUID == Endpoint.shotSettings.uuid)
        List<int>.of(write.data),
  ];
}

class _Harness {
  _Harness({
    required this.devices,
    required this.de1,
    required this.workflow,
    required this.machine,
    required this.transport,
  });

  final DeviceController devices;
  final De1Controller de1;
  final WorkflowController workflow;
  final UnifiedDe1 machine;
  final _ImportDispatchTransport transport;
  var _disposed = false;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await de1.dispose();
    await machine.dispose();
    devices.dispose();
  }
}

Future<void> _pumpUntil(bool Function() condition, String label) async {
  for (var turn = 0; turn < 200; turn++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('condition not met: $label');
}

Future<_Harness> _connectHarness() async {
  final transport = _ImportDispatchTransport();
  final machine = UnifiedDe1(
    transport: transport,
    calibrationTimeout: const Duration(milliseconds: 200),
  );
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final initial = workflowWith();
  final workflow = WorkflowController()..setWorkflow(initial);
  final de1 = De1Controller(controller: devices);
  wireWorkflowImports(workflow, de1);
  await de1.connectToDe1(machine);
  await de1.initSettled
      .firstWhere((generation) => generation != null)
      .timeout(_watchdog);
  await pumpEventQueue(times: 20);
  transport.writes.clear();
  final harness = _Harness(
    devices: devices,
    de1: de1,
    workflow: workflow,
    machine: machine,
    transport: transport,
  );
  addTearDown(harness.dispose);
  return harness;
}

void main() {
  group('UnifiedDe1 imported workflow dispatch recovery', () {
    test('timeout recovery does not replay the admitted payload and applies newer work only after idle', () async {
      final harness = await _connectHarness();
      harness.transport.stateByte = _ImportDispatchTransport.espressoStateByte;
      harness.transport.pendingMmrWriteTimeouts = 1;

      final oldWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final oldSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        oldWorkflow,
      );
      await harness.transport.mmrWriteTimedOut.future.timeout(_watchdog);

      final newerWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 30,
        steamFlow: 1.5,
      );
      final newerSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        newerWorkflow,
      );
      await harness.transport.reconnected.future.timeout(_watchdog);
      await pumpEventQueue(times: 40);

      expect(
        harness.machine.latestMachineState,
        MachineState.espresso,
        reason: 'the recovered session must report the busy state',
      );
      expect(harness.transport.targetSteamFlowWrites, [
        200,
      ], reason: 'the timed-out admitted payload must not be retried');
      expect(harness.transport.shotSettingsWrites, isEmpty);

      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await Future.wait([oldSync, newerSync]).timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(harness.transport.targetSteamFlowWrites, [200, 150]);
      final frames = harness.transport.shotSettingsWrites;
      expect(frames, hasLength(1));
      expect(frames.single[2], 30);
      expect(
        frames.any((frame) => frame[2] == 42),
        isFalse,
        reason: 'the stale admitted shot settings must never be written',
      );
    });

    test('a backend dispatch delayed while state changes is rejected at the dispatch boundary', () async {
      final harness = await _connectHarness();
      final gateEntered = Completer<void>();
      final gateRelease = Completer<void>();
      harness.transport.gateEndpointUuid = Endpoint.writeToMMR.uuid;
      harness.transport.gateEntered = gateEntered;
      harness.transport.gateRelease = gateRelease;

      final updated = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await gateEntered.future.timeout(_watchdog);

      harness.transport.emitState(_ImportDispatchTransport.espressoStateByte);
      await pumpEventQueue(times: 10);
      gateRelease.complete();
      await pumpEventQueue(times: 30);

      expect(
        harness.transport.targetSteamFlowWrites,
        isEmpty,
        reason: 'the busy state observed before the backend edge must fence dispatch',
      );

      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await sync.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(harness.transport.targetSteamFlowWrites, [200]);
      final frames = harness.transport.shotSettingsWrites;
      expect(frames, hasLength(1));
      expect(frames.single[2], 42);
    });

    test(
      'read-side recovery before a setter does not dispatch old-session work',
      () async {
        final harness = await _connectHarness();
        harness.transport.pendingMmrReadTimeouts = 1;

        final updated = workflowWith(
          id: 'workflow-1',
          steamDuration: 42,
          steamFlow: 2.0,
        );
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          updated,
        );
        await sync.timeout(_watchdog);
        await pumpEventQueue(times: 20);

        expect(harness.transport.connectCalls, greaterThan(1));
        expect(
          harness.transport.targetSteamFlowWrites,
          isEmpty,
          reason:
              'a recovered read session must not inherit the old plan write',
        );
        expect(harness.transport.shotSettingsWrites, isEmpty);
      },
    );

    test(
      'shot-settings timeout recovery does not replay the admitted frame',
      () async {
        final harness = await _connectHarness();
        harness.transport.timeoutNextShotSettings = true;

        final updated = workflowWith(
          id: 'workflow-1',
          steamDuration: 42,
          steamFlow: 2.0,
        );
        final sync = applyImportedWorkflow(
          harness.workflow,
          harness.de1,
          updated,
        );
        await harness.transport.shotSettingsTimedOut.future.timeout(_watchdog);
        await sync.timeout(_watchdog);
        await pumpEventQueue(times: 20);

        expect(harness.transport.connectCalls, greaterThan(1));
        expect(
          harness.transport.shotSettingsWrites,
          hasLength(1),
          reason: 'a timed-out shot-settings frame must not be replayed after recovery',
        );
        expect(harness.transport.shotSettingsWrites.single[2], 42);
      },
    );

    test('a queued old-session import expires after hidden recovery and newer work resolves latest values', () async {
      final harness = await _connectHarness();
      final generation = harness.de1.connectionGeneration;
      final sessionBefore = harness.machine.transportSessionGeneration;

      final activeStarted = Completer<void>();
      final activeRelease = Completer<void>();
      final active = harness.de1.runDeviceWrite((_) async {
        activeStarted.complete();
        await activeRelease.future;
      });
      await activeStarted.future.timeout(_watchdog);

      final oldWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final oldSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        oldWorkflow,
      );
      await _pumpUntil(
        () => harness.de1.pendingDeviceWriteCount == 1,
        'old steam import queued behind active write',
      );

      harness.transport.pendingMmrReadTimeouts = 1;
      await harness.machine.getSteamFlow().timeout(_watchdog);
      await pumpEventQueue(times: 20);
      expect(harness.transport.connectCalls, greaterThan(1));
      expect(
        harness.machine.transportSessionGeneration,
        isNot(sessionBefore),
        reason: 'the hidden recovery advances the native session generation',
      );
      expect(
        harness.de1.connectionGeneration,
        generation,
        reason: 'the hidden recovery keeps the logical controller generation',
      );

      final recoveredWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
        rinseDuration: 8,
        rinseFlow: 4.5,
        rinseTemperature: 92,
      );
      final recoveredSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        recoveredWorkflow,
      );
      harness.workflow.updateWorkflow(
        rinseData: RinseData(targetTemperature: 92, duration: 6, flow: 5.5),
      );

      activeRelease.complete();
      await active;
      await Future.wait([oldSync, recoveredSync]).timeout(_watchdog);
      await pumpEventQueue(times: 40);

      expect(
        harness.transport.targetSteamFlowWrites,
        isEmpty,
        reason:
            'the queued old-session steam payload must expire after recovery',
      );
      expect(harness.transport.shotSettingsWrites, isEmpty);
      expect(harness.transport.mmrWriteValues(MMRItem.flushTimeout.address), [
        60,
      ]);
      expect(harness.transport.mmrWriteValues(MMRItem.flushFlowRate.address), [
        55,
      ]);
      expect(harness.transport.mmrWriteValues(MMRItem.flushTemp.address), [
        920,
      ]);
    });

    test('a pending old-session import waiting for idle expires after hidden recovery', () async {
      final harness = await _connectHarness();
      final generation = harness.de1.connectionGeneration;
      final sessionBefore = harness.machine.transportSessionGeneration;
      harness.transport.emitState(_ImportDispatchTransport.espressoStateByte);
      await pumpEventQueue(times: 10);
      expect(harness.machine.latestMachineState, MachineState.espresso);

      final oldWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final oldSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        oldWorkflow,
      );
      await pumpEventQueue(times: 20);
      expect(harness.de1.pendingDeviceWriteCount, 0);
      expect(harness.transport.targetSteamFlowWrites, isEmpty);

      harness.transport.pendingMmrReadTimeouts = 1;
      await harness.machine.getSteamFlow().timeout(_watchdog);
      await pumpEventQueue(times: 20);
      expect(harness.transport.connectCalls, greaterThan(1));
      expect(
        harness.machine.transportSessionGeneration,
        isNot(sessionBefore),
        reason: 'the hidden recovery advances the native session generation',
      );
      expect(
        harness.de1.connectionGeneration,
        generation,
        reason: 'the hidden recovery keeps the logical controller generation',
      );
      expect(harness.machine.latestMachineState, MachineState.espresso);

      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await oldSync.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(
        harness.transport.targetSteamFlowWrites,
        isEmpty,
        reason:
            'the waiting old-session steam payload must expire after recovery',
      );
      expect(harness.transport.shotSettingsWrites, isEmpty);
    });

    test('read-side recovery invalidation keeps different-group work accepted on the recovered link', () async {
      final harness = await _connectHarness();
      final generation = harness.de1.connectionGeneration;
      final sessionBefore = harness.machine.transportSessionGeneration;
      final gateEntered = Completer<void>();
      final gateRelease = Completer<void>();
      harness.transport
        ..gateEndpointUuid = Endpoint.readFromMMR.uuid
        ..gateAddress = MMRItem.targetSteamFlow.address
        ..gateSkip = 1
        ..gateEntered = gateEntered
        ..gateRelease = gateRelease;
      harness.transport.pendingMmrReadTimeouts = 1;

      final oldWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final oldSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        oldWorkflow,
      );
      await gateEntered.future.timeout(_watchdog);
      expect(harness.transport.connectCalls, greaterThan(1));
      expect(
        harness.machine.transportSessionGeneration,
        isNot(sessionBefore),
        reason: 'the read timeout recovery advances the native session',
      );
      expect(
        harness.de1.connectionGeneration,
        generation,
        reason: 'the read timeout recovery keeps the logical generation',
      );

      final recoveredWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
        rinseDuration: 8,
        rinseFlow: 4.5,
        rinseTemperature: 92,
      );
      final recoveredSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        recoveredWorkflow,
      );
      harness.workflow.updateWorkflow(
        rinseData: RinseData(targetTemperature: 92, duration: 6, flow: 5.5),
      );

      gateRelease.complete();
      await Future.wait([oldSync, recoveredSync]).timeout(_watchdog);
      await pumpEventQueue(times: 40);

      expect(
        harness.transport.targetSteamFlowWrites,
        isEmpty,
        reason: 'the recovered read session must not write the old steam plan',
      );
      expect(harness.transport.shotSettingsWrites, isEmpty);
      expect(harness.transport.mmrWriteValues(MMRItem.flushTimeout.address), [
        60,
      ]);
      expect(harness.transport.mmrWriteValues(MMRItem.flushFlowRate.address), [
        55,
      ]);
      expect(harness.transport.mmrWriteValues(MMRItem.flushTemp.address), [
        920,
      ]);
    });

    test('unknown-state admission expires across a second hidden recovery before idle', () async {
      final harness = await _connectHarness();
      final connectGateEntered = Completer<void>();
      final connectGateRelease = Completer<void>();
      harness.transport
        ..connectGateEntered = connectGateEntered
        ..connectGateRelease = connectGateRelease
        ..pendingMmrReadTimeouts = 1;

      final firstRecovery = harness.machine.getSteamFlow();
      firstRecovery.ignore();
      await connectGateEntered.future.timeout(_watchdog);
      expect(
        harness.machine.latestMachineState,
        isNull,
        reason:
            'the hidden recovery clears the native state before reconnecting',
      );

      final oldWorkflow = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final oldSync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        oldWorkflow,
      );
      await pumpEventQueue(times: 10);
      expect(harness.de1.pendingDeviceWriteCount, 0);

      harness.transport.stateByte = _ImportDispatchTransport.espressoStateByte;
      connectGateRelease.complete();
      await firstRecovery.timeout(_watchdog);
      await pumpEventQueue(times: 20);
      harness.transport.emitState(_ImportDispatchTransport.espressoStateByte);
      await pumpEventQueue(times: 10);
      expect(harness.machine.latestMachineState, MachineState.espresso);
      expect(harness.transport.targetSteamFlowWrites, isEmpty);

      harness.transport.pendingMmrReadTimeouts = 1;
      final secondRecovery = harness.machine.getSteamFlow();
      secondRecovery.ignore();
      await secondRecovery.timeout(_watchdog);
      await pumpEventQueue(times: 20);
      expect(
        harness.transport.connectCalls,
        greaterThanOrEqualTo(3),
        reason: 'the second hidden recovery reconnected the native link',
      );
      expect(harness.machine.latestMachineState, MachineState.espresso);

      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await oldSync.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(
        harness.transport.targetSteamFlowWrites,
        isEmpty,
        reason: 'admission before the second recovery must not write on it',
      );
      expect(harness.transport.shotSettingsWrites, isEmpty);
      expect(harness.de1.pendingDeviceWriteCount, 0);
    });

    test('multi-group unknown-state admission expires remaining groups when the first read recovers', () async {
      final harness = await _connectHarness();
      final connectGateEntered = Completer<void>();
      final connectGateRelease = Completer<void>();
      harness.transport
        ..connectGateEntered = connectGateEntered
        ..connectGateRelease = connectGateRelease
        ..pendingMmrReadTimeouts = 1;

      final firstRecovery = harness.machine.getSteamFlow();
      firstRecovery.ignore();
      await connectGateEntered.future.timeout(_watchdog);
      expect(harness.machine.latestMachineState, isNull);

      final multiGroup = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
        rinseDuration: 8,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        multiGroup,
      );
      await pumpEventQueue(times: 10);
      expect(harness.de1.pendingDeviceWriteCount, 0);

      connectGateRelease.complete();
      await firstRecovery.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      harness.transport.pendingMmrReadTimeouts = 1;
      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await sync.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(
        harness.transport.connectCalls,
        greaterThanOrEqualTo(3),
        reason: 'the first group read timeout recovered the native link again',
      );
      expect(harness.transport.targetSteamFlowWrites, isEmpty);
      expect(harness.transport.shotSettingsWrites, isEmpty);
      expect(
        harness.transport.mmrWriteValues(MMRItem.flushTimeout.address),
        isEmpty,
      );
      expect(
        harness.transport.mmrWriteValues(MMRItem.flushFlowRate.address),
        isEmpty,
      );
      expect(
        harness.transport.mmrWriteValues(MMRItem.flushTemp.address),
        isEmpty,
      );
      expect(harness.de1.pendingDeviceWriteCount, 0);
    });

    test('new work admitted during a single recovery applies after that recovery reaches idle', () async {
      final harness = await _connectHarness();
      final connectGateEntered = Completer<void>();
      final connectGateRelease = Completer<void>();
      harness.transport
        ..connectGateEntered = connectGateEntered
        ..connectGateRelease = connectGateRelease
        ..pendingMmrReadTimeouts = 1;

      final recovery = harness.machine.getSteamFlow();
      recovery.ignore();
      await connectGateEntered.future.timeout(_watchdog);
      expect(harness.machine.latestMachineState, isNull);

      final updated = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      final sync = applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      );
      await pumpEventQueue(times: 10);

      connectGateRelease.complete();
      await recovery.timeout(_watchdog);
      await pumpEventQueue(times: 20);
      harness.transport.emitState(_ImportDispatchTransport.idleStateByte);
      await sync.timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(harness.transport.connectCalls, 2);
      expect(harness.transport.targetSteamFlowWrites, [200]);
      final frames = harness.transport.shotSettingsWrites;
      expect(frames, hasLength(1));
      expect(frames.single[2], 42);
      expect(harness.de1.pendingDeviceWriteCount, 0);
    });

    test('idle steam import writes one MMR flow endpoint and one shot-settings frame', () async {
      final harness = await _connectHarness();

      final updated = workflowWith(
        id: 'workflow-1',
        steamDuration: 42,
        steamFlow: 2.0,
      );
      await applyImportedWorkflow(
        harness.workflow,
        harness.de1,
        updated,
      ).timeout(_watchdog);
      await pumpEventQueue(times: 20);

      expect(harness.transport.targetSteamFlowWrites, [200]);
      expect(harness.transport.shotSettingsWrites, hasLength(1));
      final frame = harness.transport.shotSettingsWrites.single;
      expect(frame[1], 150);
      expect(frame[2], 42);
    });
  });
}
