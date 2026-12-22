import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/device/de1_rawmessage.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/scan_filter.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/remembered_device.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:rxdart/subjects.dart';

import '../helpers/mock_settings_service.dart';

class _FakeDiscoveryService implements DeviceDiscoveryService {
  @override
  Stream<List<Device>> get devices => const Stream.empty();
  @override
  Future<void> initialize() async {}
  @override
  Future<void> scanForDevices({ScanFilter? filter}) async {}
  @override
  void stopScan() {}

  @override
  Future<Device?> tryQuickConnect(RememberedDevice remembered) async => null;
}

class _TestDe1 implements De1Interface {
  final BehaviorSubject<MachineSnapshot> _snapshotSubject =
      BehaviorSubject.seeded(
        MachineSnapshot(
          timestamp: DateTime(2026, 1, 15, 8, 0),
          state: const MachineStateSnapshot(
            state: MachineState.idle,
            substate: MachineSubstate.idle,
          ),
          flow: 0,
          pressure: 0,
          targetFlow: 0,
          targetPressure: 0,
          mixTemperature: 90,
          groupTemperature: 90,
          targetMixTemperature: 93,
          targetGroupTemperature: 93,
          profileFrame: 0,
          steamTemperature: 0,
        ),
      );

  int sendUserPresentCount = 0;
  final List<MachineState> requestedStates = [];
  bool emitStateOnRequest = true;

  void emitState(MachineState state) {
    final current = _snapshotSubject.value;
    _snapshotSubject.add(
      current.copyWith(
        state: MachineStateSnapshot(
          state: state,
          substate: MachineSubstate.idle,
        ),
      ),
    );
  }

  @override
  Stream<MachineSnapshot> get currentSnapshot => _snapshotSubject.stream;

  @override
  Future<void> sendUserPresent() async {
    sendUserPresentCount++;
  }

  @override
  Future<void> requestState(MachineState newState) async {
    requestedStates.add(newState);
    if (emitStateOnRequest) emitState(newState);
  }

  @override
  String get deviceId => 'test-de1';
  @override
  String get name => 'TestDe1';
  @override
  DeviceType get type => DeviceType.machine;

  @override
  DeviceImplementation get implementation => deviceImplementation;

  @override
  TransportType get transportType => TransportType.unknown;
  @override
  Future<void> onConnect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<ConnectionState> get connectionState =>
      BehaviorSubject.seeded(ConnectionState.connected).stream;
  @override
  Stream<bool> get ready => Stream.value(true);

  String fwBuild = '1';
  DeviceImplementation deviceImplementation = DeviceImplementation.unifiedDe1;

  @override
  MachineInfo get machineInfo => MachineInfo(
    version: fwBuild,
    model: '1',
    serialNumber: '1',
    groupHeadControllerPresent: false,
    extra: {},
  );
  @override
  Stream<De1ShotSettings> get shotSettings => const Stream.empty();
  @override
  Future<void> updateShotSettings(De1ShotSettings newSettings) async {}
  @override
  Stream<De1WaterLevels> get waterLevels => const Stream.empty();
  @override
  Future<void> setRefillLevel(int newRefillLevel) async {}
  @override
  Future<void> setProfile(Profile profile) async {}
  @override
  Future<void> setFanThreshhold(int temp) async {}
  @override
  Future<int> getFanThreshhold() async => 0;
  @override
  Future<int> getTankTempThreshold() async => 0;
  @override
  Future<void> setTankTempThreshold(int temp) async {}
  @override
  Future<void> setSteamFlow(double newFlow) async {}
  @override
  Future<double> getSteamFlow() async => 0;
  @override
  Future<void> setHotWaterFlow(double newFlow) async {}
  @override
  Future<double> getHotWaterFlow() async => 0;
  @override
  Future<void> setFlushFlow(double newFlow) async {}
  @override
  Future<double> getFlushFlow() async => 0;
  @override
  Future<void> setFlushTimeout(double newTimeout) async {}
  @override
  Future<double> getFlushTimeout() async => 0;
  @override
  Future<double> getFlushTemperature() async => 0;
  @override
  Future<void> setFlushTemperature(double newTemp) async {}
  @override
  Future<double> getFlowEstimation() async => 1.0;
  @override
  double? get cachedFlowEstimation => 1.0;
  @override
  Future<void> setFlowEstimation(double multiplier) async {}
  @override
  Future<De1Calibration> readCalibration(
    De1CalibrationTarget target, {
    De1CalibrationSource source = De1CalibrationSource.current,
  }) async =>
      De1Calibration(target: target, de1ReportedValue: 1.0, measuredValue: 1.0);
  @override
  Future<void> writeCalibration(De1Calibration calibration) async {}
  @override
  Future<bool> getUsbChargerMode() async => false;
  @override
  Future<void> setUsbChargerMode(bool t) async {}
  @override
  Future<void> setSteamPurgeMode(int mode) async {}
  @override
  Future<int> getSteamPurgeMode() async => 0;
  @override
  Future<void> enableUserPresenceFeature() async {}
  @override
  Stream<De1RawMessage> get rawOutStream => const Stream.empty();
  @override
  void sendRawMessage(De1RawMessage message) {}
  @override
  Future<double> getHeaterPhase1Flow() async => 0;
  @override
  Future<void> setHeaterPhase1Flow(double val) async {}
  @override
  Future<double> getHeaterPhase2Flow() async => 0;
  @override
  Future<void> setHeaterPhase2Flow(double val) async {}
  @override
  Future<double> getHeaterPhase2Timeout() async => 0;
  @override
  Future<void> setHeaterPhase2Timeout(double val) async {}
  @override
  Future<double> getHeaterIdleTemp() async => 0;
  @override
  Future<void> setHeaterIdleTemp(double val) async {}
  @override
  FirmwareUpdateState get firmwareUpdateState => FirmwareUpdateState.idle;
  @override
  Future<void> updateFirmware(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
  }) async {}
  @override
  Future<void> cancelFirmwareUpload() async {}
  @override
  Future<De1HeaterVoltage> getHeaterVoltage() async => .v110;
  @override
  Future<De1RefillKitSettings> getRefillKitSettings() async => .auto;
  @override
  Future<void> setHeaterVoltage(De1HeaterVoltage voltage) async {}
  @override
  Future<void> setRefillKitSettings(De1RefillKitSettings settings) async {}

  @override
  Future<void> dispose() async {}
}

class _TestDe1Controller extends De1Controller {
  final BehaviorSubject<De1Interface?> _de1Subject = BehaviorSubject.seeded(
    null,
  );

  _TestDe1Controller({required super.controller});

  int failNextStateRequests = 0;
  int stateRequestAttempts = 0;
  Completer<void>? stateRequestEntered;
  Completer<void>? stateRequestRelease;

  @override
  Stream<De1Interface?> get de1 => _de1Subject.stream;

  void setDe1(De1Interface? de1) {
    _de1Subject.add(de1);
  }

  @override
  Future<void> requestMachineState(MachineState state) {
    stateRequestAttempts++;
    if (failNextStateRequests > 0) {
      failNextStateRequests--;
      return Future.error(const De1WriteQueueFullException(0));
    }
    final de1 = _de1Subject.valueOrNull;
    if (de1 == null) throw const DeviceNotConnectedException.machine();
    return de1.requestState(state);
  }

  @override
  Future<bool> requestMachineStateIf(
    MachineState state,
    bool Function() stillApplicable,
  ) async {
    stateRequestAttempts++;
    if (failNextStateRequests > 0) {
      failNextStateRequests--;
      throw const De1WriteQueueFullException(0);
    }
    stateRequestEntered?.complete();
    await stateRequestRelease?.future;
    if (!stillApplicable()) return false;
    final de1 = _de1Subject.valueOrNull;
    if (de1 == null) throw const DeviceNotConnectedException.machine();
    await de1.requestState(state);
    return true;
  }

  @override
  Future<void> sendUserPresent() async {
    final de1 = _de1Subject.valueOrNull;
    if (de1 == null) throw const DeviceNotConnectedException.machine();
    await de1.sendUserPresent();
  }
}

void main() {
  late _TestDe1Controller de1Controller;
  late SettingsController settingsController;
  late _TestDe1 testDe1;

  setUp(() async {
    final discoveryService = _FakeDiscoveryService();
    final deviceController = DeviceController([discoveryService]);
    de1Controller = _TestDe1Controller(controller: deviceController);

    final mockSettings = MockSettingsService();
    settingsController = SettingsController(mockSettings);
    await settingsController.loadSettings();

    testDe1 = _TestDe1();
  });

  group('heartbeat() throttling', () {
    test('two calls within 5s = only 1 sendUserPresent() call', () {
      fakeAsync((async) {
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);

        async.flushMicrotasks();

        controller.heartbeat();
        async.elapse(const Duration(seconds: 3));
        controller.heartbeat();
        async.elapse(const Duration(seconds: 5));

        expect(testDe1.sendUserPresentCount, 1);

        controller.dispose();
      });
    });

    test('second call after 5s is allowed, total = 2 sendUserPresent()', () {
      fakeAsync((async) {
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.elapse(const Duration(seconds: 31));
        controller.heartbeat();
        async.elapse(const Duration(seconds: 1));

        expect(testDe1.sendUserPresentCount, 2);

        controller.dispose();
      });
    });
  });

  group('sleep timeout', () {
    test('waking into schedIdle arms automatic sleep', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.sleeping);
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.schedIdle);
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 2));
        testDe1.emitState(MachineState.schedIdle);
        async.elapse(const Duration(minutes: 2));
        testDe1.emitState(MachineState.schedIdle);
        async.elapse(const Duration(seconds: 59));
        expect(testDe1.requestedStates, isEmpty);
        async.elapse(const Duration(seconds: 2));

        expect(testDe1.requestedStates, contains(MachineState.sleeping));
        controller.dispose();
      });
    });

    test('non-sleepable timeout re-arms with the full timeout', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.needsWater);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));
        expect(testDe1.requestedStates, isEmpty);

        testDe1.fwBuild = '1357';
        async.elapse(const Duration(minutes: 4, seconds: 58));
        expect(
          testDe1.requestedStates,
          isEmpty,
          reason: 'Retry must wait the full configured timeout',
        );
        async.elapse(const Duration(seconds: 3));
        expect(testDe1.requestedStates, contains(MachineState.sleeping));
        controller.dispose();
      });
    });

    test('declined guarded sleep request re-arms the timer', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        controller.heartbeat();
        async.flushMicrotasks();
        de1Controller.stateRequestEntered = Completer<void>();
        de1Controller.stateRequestRelease = Completer<void>();

        async.elapse(const Duration(minutes: 5, seconds: 1));
        async.flushMicrotasks();
        expect(de1Controller.stateRequestEntered!.isCompleted, isTrue);

        testDe1.emitState(MachineState.needsWater);
        async.flushMicrotasks();
        de1Controller.stateRequestRelease!.complete();
        async.flushMicrotasks();
        de1Controller.stateRequestEntered = null;
        de1Controller.stateRequestRelease = null;
        testDe1.fwBuild = '1357';
        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(testDe1.requestedStates, contains(MachineState.sleeping));
        controller.dispose();
      });
    });

    test('successful automatic sleep does not re-arm', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));
        expect(testDe1.requestedStates, [MachineState.sleeping]);
        expect(
          async.nonPeriodicTimerCount,
          0,
          reason: 'Successful sleep must not leave a timer armed',
        );
        async.elapse(const Duration(hours: 1));
        expect(testDe1.requestedStates, [MachineState.sleeping]);
        controller.dispose();
      });
    });

    test('accepted sleep request without a sleeping snapshot re-arms', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitStateOnRequest = false;

        async.elapse(const Duration(minutes: 5, seconds: 1));
        expect(testDe1.requestedStates, [MachineState.sleeping]);

        async.elapse(const Duration(minutes: 4, seconds: 58));
        expect(testDe1.requestedStates, [MachineState.sleeping]);
        async.elapse(const Duration(seconds: 3));
        expect(testDe1.requestedStates, [
          MachineState.sleeping,
          MachineState.sleeping,
        ]);

        testDe1.emitStateOnRequest = true;
        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();
        async.elapse(const Duration(hours: 1));
        expect(testDe1.requestedStates, [
          MachineState.sleeping,
          MachineState.sleeping,
        ]);
        controller.dispose();
      });
    });

    test('manual sleep cancels the armed idle timer', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        expect(
          async.nonPeriodicTimerCount,
          0,
          reason: 'Sleeping must cancel the idle sleep timer',
        );
        async.elapse(const Duration(hours: 1));
        expect(testDe1.requestedStates, isEmpty);
        controller.dispose();
      });
    });

    test('disposed controller does not re-arm after a declined request', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        controller.heartbeat();
        async.flushMicrotasks();
        de1Controller.stateRequestEntered = Completer<void>();
        de1Controller.stateRequestRelease = Completer<void>();

        async.elapse(const Duration(minutes: 5, seconds: 1));
        async.flushMicrotasks();
        expect(de1Controller.stateRequestEntered!.isCompleted, isTrue);

        controller.dispose();
        de1Controller.stateRequestRelease!.complete();
        async.flushMicrotasks();

        expect(testDe1.requestedStates, isEmpty);
        expect(
          async.nonPeriodicTimerCount,
          0,
          reason: 'A disposed controller must not re-arm the sleep timer',
        );
      });
    });

    test('heartbeat cancels an admitted sleep request', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        de1Controller.stateRequestEntered = Completer<void>();
        de1Controller.stateRequestRelease = Completer<void>();
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.idle);
        controller.heartbeat();

        async.elapse(const Duration(minutes: 5, seconds: 1));
        async.flushMicrotasks();
        expect(de1Controller.stateRequestEntered!.isCompleted, isTrue);

        controller.heartbeat();
        de1Controller.stateRequestRelease!.complete();
        async.flushMicrotasks();

        expect(testDe1.requestedStates, isEmpty);
        controller.dispose();
      });
    });

    test('queue saturation re-arms the sleep timer', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();
        de1Controller.failNextStateRequests = 1;

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();

        controller.heartbeat();
        async.elapse(const Duration(minutes: 5, seconds: 1));
        async.flushMicrotasks();
        expect(testDe1.requestedStates, isEmpty);

        async.elapse(const Duration(minutes: 5, seconds: 1));
        async.flushMicrotasks();
        expect(testDe1.requestedStates, [MachineState.sleeping]);
        expect(de1Controller.stateRequestAttempts, 2);
        controller.dispose();
      });
    });

    test(
      'heartbeat resets sleep timer - no sleep if heartbeat before timeout',
      () {
        fakeAsync((async) {
          settingsController.setSleepTimeoutMinutes(5);
          async.flushMicrotasks();

          final controller = PresenceController(
            de1Controller: de1Controller,
            settingsController: settingsController,
            clock: () => clock.now(),
          );
          controller.initialize();
          de1Controller.setDe1(testDe1);
          async.flushMicrotasks();

          controller.heartbeat();
          async.flushMicrotasks();

          async.elapse(const Duration(minutes: 4, seconds: 50));
          expect(testDe1.requestedStates, isEmpty);

          controller.heartbeat();
          async.flushMicrotasks();

          async.elapse(const Duration(seconds: 20));
          expect(
            testDe1.requestedStates.contains(MachineState.sleeping),
            isFalse,
            reason: 'heartbeat should have reset the timer',
          );

          controller.dispose();
        });
      },
    );

    test(
      'no heartbeat for configured minutes sends requestState(sleeping)',
      () {
        fakeAsync((async) {
          settingsController.setSleepTimeoutMinutes(5);
          async.flushMicrotasks();

          final controller = PresenceController(
            de1Controller: de1Controller,
            settingsController: settingsController,
            clock: () => clock.now(),
          );
          controller.initialize();
          de1Controller.setDe1(testDe1);
          async.flushMicrotasks();

          controller.heartbeat();
          async.flushMicrotasks();

          async.elapse(const Duration(minutes: 5, seconds: 1));

          expect(testDe1.requestedStates, contains(MachineState.sleeping));

          controller.dispose();
        });
      },
    );

    test('timeout = 0 means disabled — no sleep even after long time', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(0);
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        async.elapse(const Duration(hours: 2));

        expect(testDe1.requestedStates, isEmpty);

        controller.dispose();
      });
    });

    test('sleep timeout paused during espresso — timer restarts instead', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        testDe1.emitState(MachineState.espresso);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(
          testDe1.requestedStates.where((s) => s == MachineState.sleeping),
          isEmpty,
          reason: 'Machine in espresso should not be put to sleep',
        );

        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(testDe1.requestedStates, contains(MachineState.sleeping));

        controller.dispose();
      });
    });

    for (final state in [MachineState.airPurge, MachineState.steamRinse]) {
      test('a pending sleep is dropped once ${state.name} begins', () {
        fakeAsync((async) {
          settingsController.setSleepTimeoutMinutes(5);
          async.flushMicrotasks();
          final controller = PresenceController(
            de1Controller: de1Controller,
            settingsController: settingsController,
            clock: () => clock.now(),
          );
          controller.initialize();
          de1Controller.setDe1(testDe1);
          async.flushMicrotasks();

          testDe1.emitState(state);
          async.elapse(const Duration(minutes: 11));
          expect(testDe1.requestedStates, isEmpty);

          testDe1.emitState(MachineState.idle);
          async.elapse(const Duration(minutes: 5, seconds: 1));
          expect(testDe1.requestedStates, contains(MachineState.sleeping));
          controller.dispose();
        });
      });
    }

    test(
      'sleep countdown restarts when a shot ends, not from the last heartbeat',
      () {
        fakeAsync((async) {
          settingsController.setSleepTimeoutMinutes(5);
          async.flushMicrotasks();

          final controller = PresenceController(
            de1Controller: de1Controller,
            settingsController: settingsController,
            clock: () => clock.now(),
          );
          controller.initialize();
          de1Controller.setDe1(testDe1);
          async.flushMicrotasks();

          controller.heartbeat();
          async.flushMicrotasks();

          async.elapse(const Duration(minutes: 1));
          testDe1.emitState(MachineState.espresso);
          async.flushMicrotasks();
          async.elapse(const Duration(minutes: 1));
          testDe1.emitState(MachineState.idle);
          async.flushMicrotasks();

          async.elapse(const Duration(minutes: 3, seconds: 30));
          expect(
            testDe1.requestedStates.where((s) => s == MachineState.sleeping),
            isEmpty,
            reason: 'Shot end should have restarted the sleep countdown',
          );

          async.elapse(const Duration(minutes: 2));
          expect(testDe1.requestedStates, contains(MachineState.sleeping));

          controller.dispose();
        });
      },
    );

    test('needsWater on FW >= 1357 sleeps after timeout', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        testDe1.fwBuild = '1357';
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        testDe1.emitState(MachineState.needsWater);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(
          testDe1.requestedStates,
          contains(MachineState.sleeping),
          reason: 'FW >= 1357 honors sleep while in refill',
        );

        controller.dispose();
      });
    });

    test('needsWater on FW < 1357 does NOT sleep after timeout', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        testDe1.emitState(MachineState.needsWater);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(
          testDe1.requestedStates.where((s) => s == MachineState.sleeping),
          isEmpty,
          reason: 'FW < 1357 latches the request; must not send sleep from needsWater',
        );

        controller.heartbeat();
        async.flushMicrotasks();
        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 5, seconds: 1));
        expect(testDe1.requestedStates, contains(MachineState.sleeping));

        controller.dispose();
      });
    });

    test('needsWater on Bengle does NOT sleep even on FW >= 1357', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        testDe1.fwBuild = '1357';
        testDe1.deviceImplementation = DeviceImplementation.bengle;
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        testDe1.emitState(MachineState.needsWater);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(
          testDe1.requestedStates.where((s) => s == MachineState.sleeping),
          isEmpty,
          reason: 'sleep-from-needsWater is DE1-only',
        );

        controller.dispose();
      });
    });
  });

  group('scheduled wake', () {
    test('queued wake expires when the matching minute ends', () {
      fakeAsync((async) {
        var now = DateTime(2026, 1, 15, 7);
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'expires',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
            ),
          ]),
        );
        async.flushMicrotasks();
        de1Controller.stateRequestEntered = Completer<void>();
        de1Controller.stateRequestRelease = Completer<void>();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => now,
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 31));
        async.flushMicrotasks();
        expect(de1Controller.stateRequestEntered!.isCompleted, isTrue);

        now = DateTime(2026, 1, 15, 7, 1);
        de1Controller.stateRequestRelease!.complete();
        async.flushMicrotasks();

        expect(testDe1.requestedStates, isEmpty);
        controller.dispose();
      });
    });

    test('queue saturation retries within the matching minute', () {
      fakeAsync((async) {
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'retry',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
            ),
          ]),
        );
        async.flushMicrotasks();
        de1Controller.failNextStateRequests = 1;

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 31));
        async.flushMicrotasks();
        expect(testDe1.requestedStates, isEmpty);

        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(testDe1.requestedStates, [MachineState.schedIdle]);
        expect(de1Controller.stateRequestAttempts, 2);
        controller.dispose();
      });
    });

    test('wakes sleeping machine at matching schedule time', () {
      fakeAsync((async) {
        final schedule = WakeSchedule(
          id: 'test-1',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));

        expect(testDe1.requestedStates, contains(MachineState.schedIdle));

        controller.dispose();
      });
    });

    test('schedule does not wake non-sleeping machine', () {
      fakeAsync((async) {
        final schedule = WakeSchedule(
          id: 'test-2',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 0),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 61));

        expect(
          testDe1.requestedStates.where((s) => s == MachineState.schedIdle),
          isEmpty,
          reason: 'Schedule should not wake a machine that is not in sleeping state',
        );

        controller.dispose();
      });
    });
  });

  group('disconnected DE1', () {
    test('heartbeat returns -1 when no DE1 connected', () {
      fakeAsync((async) {
        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        async.flushMicrotasks();

        final result = controller.heartbeat();
        expect(result, -1);

        controller.dispose();
      });
    });

    test('heartbeat returns -1 when presence not enabled', () {
      fakeAsync((async) {
        settingsController.setUserPresenceEnabled(false);
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        final result = controller.heartbeat();
        expect(result, -1);

        controller.dispose();
      });
    });
  });

  group('settings change', () {
    test('changing sleepTimeoutMinutes resets the active timer', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => clock.now(),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        controller.heartbeat();
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 4));
        expect(testDe1.requestedStates, isEmpty);

        settingsController.setSleepTimeoutMinutes(10);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 6));
        expect(
          testDe1.requestedStates.contains(MachineState.sleeping),
          isFalse,
          reason:
              'Timer should have been reset to 10 min when settings changed',
        );

        async.elapse(const Duration(minutes: 4, seconds: 1));
        expect(testDe1.requestedStates, contains(MachineState.sleeping));

        controller.dispose();
      });
    });
  });

  group('keep-awake window', () {
    test('schedule with keepAwakeFor suppresses sleep timeout', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final schedule = WakeSchedule(
          id: 'keep-awake-1',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
          keepAwakeFor: 60,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));

        expect(testDe1.requestedStates, contains(MachineState.schedIdle));

        controller.heartbeat();
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 6);
        async.elapse(const Duration(minutes: 5, seconds: 1));

        expect(
          testDe1.requestedStates.where((s) => s == MachineState.sleeping),
          isEmpty,
          reason: 'Keep-awake window should suppress sleep timeout',
        );

        controller.dispose();
      });
    });

    test('sleep timeout fires after keep-awake window expires', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final schedule = WakeSchedule(
          id: 'keep-awake-2',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
          keepAwakeFor: 10,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));
        expect(testDe1.requestedStates, contains(MachineState.schedIdle));

        controller.heartbeat();
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 16);
        async.elapse(const Duration(minutes: 15, seconds: 1));

        expect(testDe1.requestedStates, contains(MachineState.sleeping));

        controller.dispose();
      });
    });

    test('manual sleep during keep-awake clears the window', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final schedule = WakeSchedule(
          id: 'keep-awake-3',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
          keepAwakeFor: 60,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));

        expect(controller.keepAwakeUntil, isNotNull);

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, isNull);

        controller.dispose();
      });
    });

    test('schedule without keepAwakeFor does not set keep-awake', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final schedule = WakeSchedule(
          id: 'no-keep-awake',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));

        expect(controller.keepAwakeUntil, isNull);

        controller.dispose();
      });
    });

    test('later schedule extends keep-awake if expiry is further', () {
      fakeAsync((async) {
        settingsController.setSleepTimeoutMinutes(5);
        async.flushMicrotasks();

        final schedules = [
          WakeSchedule(
            id: 'short',
            hour: 7,
            minute: 0,
            daysOfWeek: {},
            enabled: true,
            keepAwakeFor: 30,
          ),
          WakeSchedule(
            id: 'long',
            hour: 7,
            minute: 1,
            daysOfWeek: {},
            enabled: true,
            keepAwakeFor: 120,
          ),
        ];
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList(schedules),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 6, 59),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 0);
        async.elapse(const Duration(seconds: 31));

        final firstExpiry = controller.keepAwakeUntil;
        expect(firstExpiry, isNotNull);

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();

        controller.clockOverride = () => DateTime(2026, 1, 15, 7, 1);
        async.elapse(const Duration(seconds: 31));

        final secondExpiry = controller.keepAwakeUntil;
        expect(secondExpiry, isNotNull);
        expect(secondExpiry!.isAfter(firstExpiry!), isTrue);

        controller.dispose();
      });
    });

    test(
      'already-awake machine keeps the occurrence after its start minute',
      () {
        fakeAsync((async) {
          settingsController.setSleepTimeoutMinutes(30);
          settingsController.setWakeSchedules(
            WakeSchedule.serializeList([
              const WakeSchedule(
                id: 'already-awake',
                hour: 5,
                minute: 30,
                daysOfWeek: {1, 2, 3, 4, 5},
                enabled: true,
                keepAwakeFor: 90,
              ),
            ]),
          );
          async.flushMicrotasks();

          final controller = PresenceController(
            de1Controller: de1Controller,
            settingsController: settingsController,
            clock: () => DateTime(2026, 1, 15, 6),
          );
          controller.initialize();
          de1Controller.setDe1(testDe1);
          async.flushMicrotasks();

          controller.heartbeat();
          async.elapse(const Duration(minutes: 30, seconds: 1));

          expect(controller.keepAwakeUntil, DateTime(2026, 1, 15, 7));
          expect(
            testDe1.requestedStates,
            isNot(contains(MachineState.sleeping)),
          );

          controller.clockOverride = () => DateTime(2026, 1, 15, 7, 1);
          async.elapse(const Duration(minutes: 30, seconds: 1));

          expect(testDe1.requestedStates, contains(MachineState.sleeping));
          controller.dispose();
        });
      },
    );

    test('reconnecting during an occurrence preserves keep-awake', () {
      fakeAsync((async) {
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'reconnect',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
              keepAwakeFor: 60,
            ),
          ]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();
        de1Controller.setDe1(null);
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, isNull);

        final reconnected = _TestDe1();
        de1Controller.setDe1(reconnected);
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, DateTime(2026, 1, 15, 8));
        controller.dispose();
      });
    });

    test('new controller derives an occurrence already in progress', () {
      fakeAsync((async) {
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'restart',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
              keepAwakeFor: 60,
            ),
          ]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, DateTime(2026, 1, 15, 8));
        controller.dispose();
      });
    });

    test('waking again does not restore a manually cancelled occurrence', () {
      fakeAsync((async) {
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'manual-cancel',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
              keepAwakeFor: 60,
            ),
          ]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();
        expect(controller.keepAwakeUntil, isNull);

        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();
        expect(controller.keepAwakeUntil, isNull);

        controller.dispose();
      });
    });

    test('changing a schedule does not restore a cancelled occurrence', () {
      fakeAsync((async) {
        const schedule = WakeSchedule(
          id: 'changed',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
          keepAwakeFor: 60,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();
        expect(controller.keepAwakeUntil, isNull);

        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule.copyWith(keepAwakeFor: 120)]),
        );
        async.flushMicrotasks();

        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();
        expect(controller.keepAwakeUntil, isNull);
        controller.dispose();
      });
    });

    test('a later concrete occurrence works after cancellation', () {
      fakeAsync((async) {
        const schedule = WakeSchedule(
          id: 'recurring',
          hour: 7,
          minute: 0,
          daysOfWeek: {},
          enabled: true,
          keepAwakeFor: 60,
        );
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([schedule]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        de1Controller.setDe1(testDe1);
        async.flushMicrotasks();

        testDe1.emitState(MachineState.sleeping);
        async.flushMicrotasks();
        expect(controller.keepAwakeUntil, isNull);

        controller.clockOverride = () => DateTime(2026, 1, 16, 7, 30);
        testDe1.emitState(MachineState.idle);
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, DateTime(2026, 1, 16, 8));
        controller.dispose();
      });
    });

    test('keepAwakeUntil is null without a connected machine', () {
      fakeAsync((async) {
        settingsController.setWakeSchedules(
          WakeSchedule.serializeList([
            const WakeSchedule(
              id: 'disconnected',
              hour: 7,
              minute: 0,
              daysOfWeek: {},
              enabled: true,
              keepAwakeFor: 60,
            ),
          ]),
        );
        async.flushMicrotasks();

        final controller = PresenceController(
          de1Controller: de1Controller,
          settingsController: settingsController,
          clock: () => DateTime(2026, 1, 15, 7, 30),
        );
        controller.initialize();
        async.flushMicrotasks();

        expect(controller.keepAwakeUntil, isNull);
        controller.dispose();
      });
    });
  });
}
