import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';

import '../../helpers/fake_ble_transport.dart';

const Map<int, String> _purgeStageNames = {
  1: 'purgeCheck',
  2: 'purgeOpen',
  3: 'purgeFill',
  4: 'purgeFast',
  5: 'purgeBottom',
  6: 'purgeRetractM1',
  7: 'purgeWalkM1',
  8: 'purgeSeatM1',
  9: 'purgeRetractM2',
  10: 'purgeWalkM2',
  11: 'purgeSeatM2',
  12: 'purgeRetractSlow',
  13: 'purgeFlush',
  14: 'purgeDone',
};

class _PurgeCodecMachine extends UnifiedDe1 {
  _PurgeCodecMachine({required super.transport, required this.bengle});

  final bool bengle;

  @override
  DeviceImplementation get implementation =>
      bengle ? DeviceImplementation.bengle : DeviceImplementation.unifiedDe1;

  @override
  Future<void> onConnect() async {
    await super.onConnect();
    if (bengle) await enableBengleShotSample();
  }
}

Uint8List _sample(bool bengle) {
  if (bengle) {
    return ByteData(bengleShotSampleLength).buffer.asUint8List();
  }
  return ByteData(19).buffer.asUint8List();
}

class _Harness {
  _Harness(this.transport, this.machine, this.bengle);

  final FakeBleTransport transport;
  final _PurgeCodecMachine machine;
  final bool bengle;

  Endpoint get _sampleEndpoint =>
      bengle ? Endpoint.bengleShotSample : Endpoint.shotSample;

  static Future<_Harness> open({
    required bool bengle,
    List<int>? initialState,
  }) async {
    final transport = FakeBleTransport()..queueOnConnectResponses();
    if (initialState != null) {
      transport.queueRead(
        Endpoint.stateInfo.uuid,
        Uint8List.fromList(initialState),
      );
    }
    final machine = _PurgeCodecMachine(transport: transport, bengle: bengle);
    addTearDown(machine.dispose);
    await machine.onConnect();
    return _Harness(transport, machine, bengle);
  }

  Future<void> emitSample() async {
    transport.emitNotification(_sampleEndpoint, _sample(bengle));
    await pumpEventQueue();
  }

  Future<void> emitState(int state, int substate) async {
    transport.emitNotification(Endpoint.stateInfo, [state, substate]);
    await pumpEventQueue();
    await emitSample();
  }

  Iterable<FakeBleWrite> get requestedStateWrites => transport.writes.where(
    (write) => write.characteristicUUID == Endpoint.requestedState.uuid,
  );
}

MachineSnapshot _jsonSnapshot({
  required String state,
  required String substate,
}) {
  return MachineSnapshot.fromJson({
    'timestamp': '2026-09-09T00:00:00.000Z',
    'state': {'state': state, 'substate': substate},
    'flow': 0.0,
    'pressure': 0.0,
    'targetFlow': 0.0,
    'targetPressure': 0.0,
    'mixTemperature': 0.0,
    'groupTemperature': 0.0,
    'targetMixTemperature': 0.0,
    'targetGroupTemperature': 0.0,
    'profileFrame': 0,
    'steamTemperature': 0,
  });
}

void main() {
  group('purge codec enum surface', () {
    test('publishes pistonPurge and purge-prefixed public substates', () {
      expect(
        MachineState.values.map((state) => state.name),
        contains('pistonPurge'),
      );
      expect(
        MachineState.values.map((state) => state.name),
        contains('airPurge'),
      );
      expect(
        MachineSubstate.values.map((substate) => substate.name),
        containsAll([
          'pumpPurgeNeeded',
          ..._purgeStageNames.values,
          'purgeUnknown',
        ]),
      );
      expect(
        MachineSubstate.values.map((substate) => substate.name),
        containsAll([
          'idle',
          'preparingForShot',
          'preinfusion',
          'pouring',
          'pouringDone',
          'cleaningGroup',
          'refillStopped',
          'pausedSteam',
          'puffing',
        ]),
      );
    });

    test('0x17 decodes to pistonPurge while legacy wire codes stay intact', () {
      final purge = De1StateEnum.fromHexValue(0x17);
      expect(purge.name, 'pistonPurge');
      expect(purge.hexValue, 0x17);
      expect(De1StateEnum.fromHexValue(0x14), De1StateEnum.airPurge);
      expect(De1StateEnum.fromHexValue(0x16), De1StateEnum.fwUpgrade);
      expect(De1StateEnum.fromHexValue(0x02), De1StateEnum.idle);
      expect(De1StateEnum.fromHexValue(0x0D), De1StateEnum.noRequest);
    });
  });

  group('snapshot serialization shape', () {
    test('round-trips pistonPurge and purgeFlush names', () {
      final snapshot = _jsonSnapshot(
        state: 'pistonPurge',
        substate: 'purgeFlush',
      );
      final encoded = snapshot.toJson();

      expect(
        encoded.keys,
        unorderedEquals([
          'timestamp',
          'state',
          'flow',
          'pressure',
          'targetFlow',
          'targetPressure',
          'mixTemperature',
          'groupTemperature',
          'targetMixTemperature',
          'targetGroupTemperature',
          'profileFrame',
          'steamTemperature',
        ]),
      );
      expect(encoded, isNot(contains('pumpPurgeRequired')));
      expect(encoded['state'], {
        'state': 'pistonPurge',
        'substate': 'purgeFlush',
      });
      final restored = MachineSnapshot.fromJson(encoded);
      expect(restored.state.state.name, 'pistonPurge');
      expect(restored.state.substate.name, 'purgeFlush');
    });

    test('preserves legacy airPurge and idle snapshot shape', () {
      final snapshot = _jsonSnapshot(state: 'airPurge', substate: 'idle');
      final encoded = snapshot.toJson();

      expect(encoded['state'], {'state': 'airPurge', 'substate': 'idle'});
      expect(encoded, isNot(contains('pumpPurgeRequired')));
      final restored = MachineSnapshot.fromJson(encoded);
      expect(restored.state.state.name, 'airPurge');
      expect(restored.state.substate.name, 'idle');
      expect(restored.pumpPurgeRequired, isNull);
    });

    test('unknown pumpPurgeRequired is omitted by default and explicit on '
        'request', () {
      final unknown = _jsonSnapshot(state: 'idle', substate: 'idle');
      expect(unknown.toJson(), isNot(contains('pumpPurgeRequired')));
      final explicit = unknown.toJson(includeUnknownPumpPurgeRequired: true);
      expect(explicit, contains('pumpPurgeRequired'));
      expect(explicit['pumpPurgeRequired'], isNull);
      expect(MachineSnapshot.fromJson(explicit).pumpPurgeRequired, isNull);
      for (final value in [true, false]) {
        final known = unknown.copyWith(pumpPurgeRequired: value);
        expect(known.toJson()['pumpPurgeRequired'], value);
        expect(
          known.toJson(
            includeUnknownPumpPurgeRequired: true,
          )['pumpPurgeRequired'],
          value,
        );
        expect(
          MachineSnapshot.fromJson(known.toJson()).pumpPurgeRequired,
          value,
        );
      }
    });

    test('legacy snapshot without pumpPurgeRequired reads null', () {
      final restored = MachineSnapshot.fromJson({
        'timestamp': '2026-09-09T00:00:00.000Z',
        'state': {'state': 'idle', 'substate': 'idle'},
        'flow': 0.0,
        'pressure': 0.0,
        'targetFlow': 0.0,
        'targetPressure': 0.0,
        'mixTemperature': 0.0,
        'groupTemperature': 0.0,
        'targetMixTemperature': 0.0,
        'targetGroupTemperature': 0.0,
        'profileFrame': 0,
        'steamTemperature': 0,
      });
      expect(restored.pumpPurgeRequired, isNull);
    });

    test('pumpPurgeRequired round-trips true and false', () {
      for (final value in [true, false]) {
        final base = _jsonSnapshot(state: 'idle', substate: 'idle');
        final updated = base.copyWith(pumpPurgeRequired: value);
        expect(updated.pumpPurgeRequired, value);
        final restored = MachineSnapshot.fromJson(updated.toJson());
        expect(restored.pumpPurgeRequired, value);
      }
    });

    test('copyWith preserves and explicitly clears pumpPurgeRequired', () {
      final base = _jsonSnapshot(
        state: 'idle',
        substate: 'idle',
      ).copyWith(pumpPurgeRequired: true);
      expect(base.pumpPurgeRequired, isTrue);
      expect(base.copyWith(flow: 1.0).pumpPurgeRequired, isTrue);
      expect(base.copyWith(pumpPurgeRequired: null).pumpPurgeRequired, isNull);
      final cleared = base.copyWith(pumpPurgeRequired: null);
      expect(cleared.copyWith(flow: 2.0).pumpPurgeRequired, isNull);
      final legacy = MachineSnapshot.fromJson(
        _jsonSnapshot(state: 'idle', substate: 'idle').toJson(),
      );
      expect(legacy.copyWith(flow: 3.0).pumpPurgeRequired, isNull);
    });
  });

  group('production parser initial raw StateInfo snapshots', () {
    for (final bengle in [false, true]) {
      test('bengle=$bengle decodes initial 0x17 StateInfo read', () async {
        final harness = await _Harness.open(
          bengle: bengle,
          initialState: [0x17, 0x0D],
        );
        final snapshots = <MachineSnapshot>[];
        final subscription = harness.machine.currentSnapshot.listen(
          snapshots.add,
        );
        addTearDown(subscription.cancel);
        await pumpEventQueue();
        await harness.emitSample();

        expect(snapshots, hasLength(1));
        final snapshot = snapshots.single;
        expect(snapshot.flow, 0.0);
        if (bengle) {
          expect(snapshot.state.state.name, 'pistonPurge');
          expect(snapshot.state.substate.name, 'purgeFlush');
        } else {
          expect(snapshot.state.state.name, 'error');
          expect(snapshot.state.substate.name, 'cleaningStart');
        }
      });
    }
  });

  group('production parser streamed raw StateInfo updates', () {
    test(
      'maps every stage byte under 0x17 with repeats and unknown fallback',
      () async {
        final harness = await _Harness.open(bengle: true);
        final snapshots = <MachineSnapshot>[];
        final subscription = harness.machine.currentSnapshot.listen(
          snapshots.add,
        );
        addTearDown(subscription.cancel);
        await pumpEventQueue();

        final stages = [
          1,
          1,
          2,
          3,
          4,
          5,
          5,
          6,
          7,
          8,
          9,
          10,
          11,
          12,
          13,
          14,
          14,
        ];
        for (final stage in stages) {
          await harness.emitState(0x17, stage);
        }

        expect(
          snapshots.map((snapshot) => snapshot.state.state.name).toList(),
          List.filled(stages.length, 'pistonPurge'),
        );
        expect(
          snapshots.map((snapshot) => snapshot.state.substate.name).toList(),
          stages.map((stage) => _purgeStageNames[stage]).toList(),
        );

        snapshots.clear();
        for (final unknown in [0, 15, 26, 200]) {
          await harness.emitState(0x17, unknown);
        }
        expect(
          snapshots.map((snapshot) => snapshot.state.state.name).toList(),
          List.filled(4, 'pistonPurge'),
        );
        expect(
          snapshots.map((snapshot) => snapshot.state.substate.name).toList(),
          List.filled(4, 'purgeUnknown'),
        );
      },
    );

    test(
      'stage bytes do not collide with ordinary substate meanings',
      () async {
        final harness = await _Harness.open(bengle: true);
        final snapshots = <MachineSnapshot>[];
        final subscription = harness.machine.currentSnapshot.listen(
          snapshots.add,
        );
        addTearDown(subscription.cancel);
        await pumpEventQueue();

        await harness.emitState(0x17, 1);
        await harness.emitState(0x17, 5);
        await harness.emitState(0x17, 7);
        await harness.emitState(0x17, 13);
        await harness.emitState(0x17, 14);

        expect(
          snapshots.map((snapshot) => snapshot.state.substate.name).toList(),
          [
            'purgeCheck',
            'purgeBottom',
            'purgeWalkM1',
            'purgeFlush',
            'purgeDone',
          ],
        );
      },
    );

    test('raw Idle + 26 is pumpPurgeNeeded only on Bengle raw Idle', () async {
      for (final bengle in [false, true]) {
        final harness = await _Harness.open(bengle: bengle);
        final snapshots = <MachineSnapshot>[];
        final subscription = harness.machine.currentSnapshot.listen(
          snapshots.add,
        );
        addTearDown(subscription.cancel);
        await pumpEventQueue();

        await harness.emitState(0x02, 26);
        await harness.emitState(0x0D, 26);
        await harness.emitState(0x0D, 0);
        await harness.emitState(0x17, 26);

        final states = snapshots
            .map((snapshot) => snapshot.state.state.name)
            .toList();
        final substates = snapshots
            .map((snapshot) => snapshot.state.substate.name)
            .toList();
        if (bengle) {
          expect(states, ['idle', 'idle', 'idle', 'pistonPurge']);
          expect(substates, [
            'pumpPurgeNeeded',
            'idle',
            'idle',
            'purgeUnknown',
          ]);
        } else {
          expect(states, ['idle', 'idle', 'idle', 'error']);
          expect(substates, ['idle', 'idle', 'idle', 'idle']);
        }
        await subscription.cancel();
      }
    });

    test(
      'ordinary states and substates are never reinterpreted as purge',
      () async {
        for (final bengle in [false, true]) {
          final harness = await _Harness.open(bengle: bengle);
          final snapshots = <MachineSnapshot>[];
          final subscription = harness.machine.currentSnapshot.listen(
            snapshots.add,
          );
          addTearDown(subscription.cancel);
          await pumpEventQueue();

          await harness.emitState(0x02, 1);
          await harness.emitState(0x02, 5);
          await harness.emitState(0x04, 5);
          await harness.emitState(0x12, 14);
          await harness.emitState(0x11, 17);
          await harness.emitState(0x0B, 202);
          await harness.emitState(0x14, 0);
          await harness.emitState(0x7F, 0);
          await harness.emitState(0x02, 99);

          expect(
            snapshots.map((snapshot) => snapshot.state.state.name).toList(),
            [
              'idle',
              'idle',
              'espresso',
              'cleaning',
              'needsWater',
              'error',
              'airPurge',
              'error',
              'idle',
            ],
          );
          expect(
            snapshots.map((snapshot) => snapshot.state.substate.name).toList(),
            [
              'preparingForShot',
              'pouring',
              'pouring',
              'cleaningGroup',
              'refillStopped',
              'errorGeneric',
              'idle',
              'idle',
              'idle',
            ],
          );
          await subscription.cancel();
        }
      },
    );

    test('latestMachineState uses the same state-aware decode', () async {
      for (final bengle in [false, true]) {
        final harness = await _Harness.open(bengle: bengle);
        harness.transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
        await pumpEventQueue();
        expect(
          harness.machine.latestMachineState?.name,
          bengle ? 'pistonPurge' : 'error',
        );
      }
    });

    test(
      'purge state and interim typed request do not write requested state',
      () async {
        final harness = await _Harness.open(bengle: true);
        final subscription = harness.machine.currentSnapshot.listen((_) {});
        addTearDown(subscription.cancel);
        await pumpEventQueue();
        harness.transport.writes.clear();

        await harness.emitState(0x17, 0x01);
        expect(harness.requestedStateWrites, isEmpty);

        final purge = MachineState.values.byName('pistonPurge');
        await expectLater(
          harness.machine.requestState(purge),
          throwsA(anything),
        );
        expect(harness.requestedStateWrites, isEmpty);
      },
    );
  });
}
