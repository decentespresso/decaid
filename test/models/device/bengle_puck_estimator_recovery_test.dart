import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/bengle_puck_estimator_bridge.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/sensor_controller.dart';
import 'package:reaprime/src/controllers/shot_sequencer.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_est_sample.dart'
    show bengleEstSampleBytes;
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/scan_filter.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/services/ble/ble_admission_transport.dart';
import 'package:reaprime/src/services/database/database.dart' hide ShotRecord;
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:rxdart/rxdart.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/test_de1.dart';
import '../../helpers/test_scale.dart';
import '../../helpers/test_scale_controller.dart';

final _sampleTime = DateTime(2026, 1, 15, 8, 0);

class _TimeoutOnceTransport extends FakeBleTransport {
  bool timeoutNextWrite = false;

  @override
  Future<void> disconnect() async {
    await super.disconnect();
    subscribers.clear();
  }

  @override
  Future<void> disconnectConfirmed() async {
    await super.disconnect();
    subscribers.clear();
  }

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (timeoutNextWrite) {
      timeoutNextWrite = false;
      throw BleTimeoutException('write');
    }
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
  }
}

class _NoDiscovery extends DeviceDiscoveryService {
  @override
  Stream<List<Device>> get devices => const Stream.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> scanForDevices({ScanFilter? filter}) async {}
}

class _MachineController extends De1Controller {
  _MachineController(DeviceController devices, De1Interface? machine)
    : _subject = BehaviorSubject.seeded(machine),
      super(controller: devices);

  final BehaviorSubject<De1Interface?> _subject;

  @override
  Stream<De1Interface?> get de1 => _subject.stream;

  @override
  De1Interface connectedDe1() => _subject.value!;

  void emit(De1Interface? machine) => _subject.add(machine);
}

enum _Path { raw, admission }

DataTransport _over(_Path path, _TimeoutOnceTransport t) => switch (path) {
  _Path.raw => t,
  _Path.admission => BleAdmissionTransport(
    transport: t,
    reserve: Object.new,
    release: (_) {},
  ),
};

List<int> _frame(int r1Raw) {
  final b = ByteData(bengleEstSampleBytes);
  b.setUint8(0, 1);
  b.setUint16(2, r1Raw, Endian.big);
  return b.buffer.asUint8List();
}

Profile _profile() => Profile(
  version: '2',
  title: 'Test Profile',
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  targetVolumeCountStart: 0,
  tankTemperature: 0,
  targetWeight: 36,
  steps: [
    ProfileStepPressure(
      name: 'step1',
      transition: TransitionType.fast,
      volume: 0,
      seconds: 30,
      temperature: 93,
      sensor: TemperatureSensor.coffee,
      pressure: 9,
    ),
  ],
);

void main() {
  for (final path in _Path.values) {
    _recoveryGroup(path);
  }
}

void _recoveryGroup(_Path path) {
  group('puck estimate across a BLE recovery (${path.name})', () {
    late AppDatabase db;
    late DeviceController devices;
    late SensorController sensors;
    late _MachineController bridgeMachine;
    late BenglePuckEstimatorBridge bridge;
    late TestDe1 testDe1;
    late TestScale testScale;
    late TestScaleController scaleController;
    late ShotSequencer sequencer;
    late List<ShotSnapshot> samples;
    late _TimeoutOnceTransport transport;
    late Bengle bengle;

    Sensor? estimator() => sensors.sensors.values
        .where((s) => s.deviceId.endsWith('-puckestimator'))
        .firstOrNull;

    Future<void> settle() => pumpEventQueue();

    Future<ShotSnapshot> takeSample() async {
      testDe1.emitSnapshot(
        testDe1.snapshotSubject.value.copyWith(
          timestamp: _sampleTime,
          state: const MachineStateSnapshot(
            state: MachineState.espresso,
            substate: MachineSubstate.pouring,
          ),
          pressure: 9,
        ),
      );
      await settle();
      return samples.last;
    }

    Future<void> emitFrame(int r1Raw) async {
      transport.emitNotification(Endpoint.estimator, _frame(r1Raw));
      await settle();
    }

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      devices = DeviceController([_NoDiscovery()]);
      await devices.initialize();
      sensors = SensorController(controller: devices);
      bridgeMachine = _MachineController(devices, null);
      bridge = BenglePuckEstimatorBridge(
        de1Controller: bridgeMachine,
        sensorController: sensors,
      );
      testDe1 = TestDe1();
      testScale = TestScale();
      scaleController = TestScaleController(testScale);
      sequencer = ShotSequencer(
        scaleController: scaleController,
        de1controller: _MachineController(devices, testDe1),
        persistenceController: PersistenceController(
          storageService: DriftStorageService(db),
        ),
        targetProfile: _profile(),
        sensorController: sensors,
        targetYield: 36,
        bypassSAW: true,
        blockOnNoScale: false,
        weightFlowMultiplier: 0,
        volumeFlowMultiplier: 0,
        stepExitArbiterEnabled: false,
      );
      samples = [];
      sequencer.rawData.listen(samples.add);

      transport = _TimeoutOnceTransport()
        ..presentCharacteristics = [Endpoint.estimator.uuid]
        ..queueOnConnectResponses(v13Model: 128, calFlowEst: 100)
        ..queuePaletteHydrationResponses();
      bengle = Bengle(transport: _over(path, transport));
      await bengle.onConnect();
      bridgeMachine.emit(bengle);
      await settle();
    });

    tearDown(() async {
      sequencer.dispose();
      await bridge.dispose();
      sensors.dispose();
      scaleController.dispose();
      testScale.dispose();
      testDe1.dispose();
      await bengle.dispose();
      await db.close();
    });

    test('a recovery that keeps A014 leaves no pre-recovery estimate in the '
        'sensor data or the shot snapshot until a new frame', () async {
      await emitFrame(450);
      final sensor = estimator();
      expect(sensor, isNotNull);
      await takeSample();
      await emitFrame(450);
      final before = await takeSample();
      expect(before.sensors![sensor!.deviceId]!['r1'], closeTo(4.5, 1e-9));

      transport.timeoutNextWrite = true;
      await bengle.requestState(MachineState.idle);
      await settle();

      expect(identical(estimator(), sensor), isTrue);
      expect((await takeSample()).sensors?[sensor.deviceId], isNull);
      final lateFrames = <Map<String, dynamic>>[];
      final lateSub = sensor.data.listen(lateFrames.add);
      addTearDown(lateSub.cancel);
      await settle();
      expect(lateFrames, isEmpty);

      await emitFrame(320);

      expect(lateFrames, hasLength(1));
      expect(lateFrames.single['r1'], closeTo(3.2, 1e-9));
      final after = await takeSample();
      expect(after.sensors![sensor.deviceId]!['r1'], closeTo(3.2, 1e-9));
      expect(identical(estimator(), sensor), isTrue);
    });

    test('a late frame from the link before the recovery is dropped', () async {
      await emitFrame(450);
      final sensor = estimator()!;
      final staleLink = transport.subscribers[Endpoint.estimator.uuid]!;

      transport.timeoutNextWrite = true;
      await bengle.requestState(MachineState.idle);
      await settle();

      final lateFrames = <Map<String, dynamic>>[];
      final lateSub = sensor.data.listen(lateFrames.add);
      addTearDown(lateSub.cancel);
      staleLink(Uint8List.fromList(_frame(990)));
      await settle();

      expect(lateFrames, isEmpty);
      expect((await takeSample()).sensors?[sensor.deviceId], isNull);

      await emitFrame(320);

      expect(lateFrames, hasLength(1));
      expect(lateFrames.single['r1'], closeTo(3.2, 1e-9));
    });

    test('a frame before any recovery still reaches a late listener', () async {
      await emitFrame(450);
      final sensor = estimator()!;
      await emitFrame(410);

      final frames = <Map<String, dynamic>>[];
      final sub = sensor.data.listen(frames.add);
      addTearDown(sub.cancel);
      await settle();

      expect(frames, hasLength(1));
      expect(frames.single['r1'], closeTo(4.1, 1e-9));
    });
  });
}
