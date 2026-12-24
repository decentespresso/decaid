import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_error.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_device_sync.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/errors.dart';

import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/fake_ble_transport.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_de1.dart';

Profile _profile(String title) => Profile(
  version: '2',
  title: title,
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: const [],
  targetVolumeCountStart: 0,
  tankTemperature: 0,
);

Profile _limiterProfile(String title) => Profile(
  version: '2',
  title: title,
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: const [
    ProfileStepPressure(
      name: 'unlimited',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
    ProfileStepPressure(
      name: 'authored-zero',
      pressure: 6.0,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0.6),
    ),
    ProfileStepFlow(
      name: 'flow-unlimited',
      flow: 3.5,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 0,
);

class _RecordingDe1 extends TestDe1 {
  _RecordingDe1({super.deviceId});
  final List<Profile> setProfileCalls = [];

  @override
  Future<void> setProfile(Profile profile) async {
    setProfileCalls.add(profile);
  }
}

class _FlakyDe1 extends TestDe1 {
  _FlakyDe1({this.failures = 1});
  int failures;
  int totalCalls = 0;
  final List<Profile> setProfileCalls = [];
  final Completer<void> landed = Completer<void>();

  @override
  Future<void> setProfile(Profile profile) async {
    totalCalls++;
    if (failures > 0) {
      failures--;
      throw Exception('simulated BLE write timeout');
    }
    setProfileCalls.add(profile);
    if (!landed.isCompleted) landed.complete();
  }
}

class _GatedDe1 extends TestDe1 {
  final List<Profile> setProfileCalls = [];
  final List<Completer<void>> _gates = [];
  int _inFlight = 0;
  int maxInFlight = 0;

  int get pendingUploads => _gates.length;

  void completeNext() => _gates.removeAt(0).complete();

  @override
  Future<void> setProfile(Profile profile) async {
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    setProfileCalls.add(profile);
    final gate = Completer<void>();
    _gates.add(gate);
    try {
      await gate.future;
    } finally {
      _inFlight--;
    }
  }
}

class _FailNthDe1 extends TestDe1 {
  _FailNthDe1(this.failOnCalls);
  final Set<int> failOnCalls;
  int totalCalls = 0;
  final List<Profile> setProfileCalls = [];

  @override
  Future<void> setProfile(Profile profile) async {
    totalCalls++;
    if (failOnCalls.contains(totalCalls)) {
      throw Exception('simulated failure on call #$totalCalls');
    }
    setProfileCalls.add(profile);
  }
}

Future<void> settleInit(De1Controller controller, TestDe1 de1) async {
  de1.emitShotSettings(
    De1ShotSettings(
      steamSetting: 0,
      targetSteamTemp: 150,
      targetSteamDuration: 30,
      targetHotWaterTemp: 75,
      targetHotWaterVolume: 50,
      targetHotWaterDuration: 30,
      targetShotVolume: 36,
      groupTemp: 94.0,
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 10));
}

class _FanFailsDe1 extends _RecordingDe1 {
  @override
  Future<void> setFanThreshhold(int temp) async {
    throw Exception('fan threshold write failed');
  }
}

class _BlockingDefaultsDe1 extends TestDe1 {
  _BlockingDefaultsDe1({super.deviceId});

  final List<String> operations = [];
  final Completer<void> fanWriteStarted = Completer<void>();
  final Completer<void> releaseFanWrite = Completer<void>();
  final List<Profile> setProfileCalls = [];

  static final De1ShotSettings _defaultShotSettings = De1ShotSettings(
    steamSetting: 0,
    targetSteamTemp: 0,
    targetSteamDuration: 0,
    targetHotWaterTemp: 0,
    targetHotWaterVolume: 0,
    targetHotWaterDuration: 0,
    targetShotVolume: 36,
    groupTemp: 94.0,
  );

  @override
  Future<void> setFanThreshhold(int temp) async {
    operations.add('$deviceId:setFanThreshhold');
    fanWriteStarted.complete();
    await releaseFanWrite.future;
  }

  @override
  Future<void> setSteamFlow(double value) async {
    operations.add('$deviceId:setSteamFlow');
  }

  @override
  Future<void> updateShotSettings(De1ShotSettings settings) async {
    operations.add('$deviceId:updateShotSettings');
  }

  @override
  Future<void> setHotWaterFlow(double value) async {
    operations.add('$deviceId:setHotWaterFlow');
  }

  @override
  Future<void> setFlushFlow(double value) async {
    operations.add('$deviceId:setFlushFlow');
  }

  @override
  Future<void> setFlushTimeout(double value) async {
    operations.add('$deviceId:setFlushTimeout');
  }

  @override
  Future<void> setFlushTemperature(double value) async {
    operations.add('$deviceId:setFlushTemperature');
  }

  @override
  Future<void> setProfile(Profile profile) async {
    operations.add('$deviceId:setProfile:${profile.title}');
    setProfileCalls.add(profile);
  }

  @override
  Stream<De1ShotSettings> get shotSettings =>
      Stream<De1ShotSettings>.value(_defaultShotSettings);

  @override
  Future<double> getSteamFlow() async {
    operations.add('$deviceId:getSteamFlow');
    return 0;
  }

  @override
  Future<double> getHotWaterFlow() async {
    operations.add('$deviceId:getHotWaterFlow');
    return 0;
  }

  @override
  Future<double> getFlushFlow() async {
    operations.add('$deviceId:getFlushFlow');
    return 0;
  }

  @override
  Future<double> getFlushTimeout() async {
    operations.add('$deviceId:getFlushTimeout');
    return 0;
  }

  @override
  Future<double> getFlushTemperature() async {
    operations.add('$deviceId:getFlushTemperature');
    return 0;
  }
}

class _NotConnectedDe1 extends TestDe1 {
  int totalCalls = 0;

  @override
  Future<void> setProfile(Profile profile) async {
    totalCalls++;
    throw const DeviceNotConnectedException.machine();
  }
}

/// Refuses (permanently, per the capability gate) any profile whose title
/// matches [refuseTitle]; accepts everything else. Mirrors
/// `UnifiedDe1._assertProfileModeSupported` throwing before any BLE write, so
/// the workflow-sync path must PARK instead of retrying forever.
class _RefusingDe1 extends TestDe1 {
  _RefusingDe1({required this.refuseTitle, this.transientFailures = 0});
  final String refuseTitle;
  int transientFailures;
  int totalCalls = 0;
  final List<Profile> setProfileCalls = [];

  @override
  Future<void> setProfile(Profile profile) async {
    totalCalls++;
    setProfileCalls.add(profile);
    if (profile.title != refuseTitle && transientFailures > 0) {
      transientFailures--;
      throw Exception('simulated BLE write timeout');
    }
    if (profile.title == refuseTitle) {
      throw const ProfileModeUnsupportedException(
        'This machine does not support the Lever pump mode used by this '
        'profile.',
      );
    }
  }
}

class _GatedRefusingDe1 extends TestDe1 {
  _GatedRefusingDe1({required this.refuseTitle});
  final String refuseTitle;
  final List<Profile> setProfileCalls = [];
  final List<Completer<void>> _gates = [];

  int get pendingUploads => _gates.length;

  void completeNext() => _gates.removeAt(0).complete();

  @override
  Future<void> setProfile(Profile profile) async {
    setProfileCalls.add(profile);
    final gate = Completer<void>();
    _gates.add(gate);
    await gate.future;
    if (profile.title == refuseTitle) {
      throw const ProfileModeUnsupportedException(
        'This machine does not support the Lever pump mode used by this '
        'profile.',
      );
    }
  }
}

void main() {
  late WorkflowController workflow;
  late DeviceController deviceController;
  late De1Controller de1Controller;
  late _RecordingDe1 de1;
  late WorkflowDeviceSync sync;

  setUp(() async {
    workflow = WorkflowController();
    deviceController = DeviceController([MockDeviceDiscoveryService()]);
    await deviceController.initialize();
    de1Controller = De1Controller(controller: deviceController);
    de1 = _RecordingDe1();
    await de1Controller.connectToDe1(de1);
    await settleInit(de1Controller, de1);
    sync = WorkflowDeviceSync(
      workflowController: workflow,
      de1Controller: de1Controller,
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    de1.setProfileCalls.clear();
  });

  tearDown(() {
    sync.dispose();
    de1.dispose();
  });

  test('profile change triggers exactly one setProfile on the DE1', () async {
    final initial = workflow.currentWorkflow;
    workflow.setWorkflow(initial.copyWith(profile: _profile('Adaptive v2')));
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(de1.setProfileCalls.length, equals(1));
    expect(de1.setProfileCalls.single.title, equals('Adaptive v2'));
  });

  test('setWorkflow with identical profile does not push again', () async {
    final initial = workflow.currentWorkflow;
    final next = initial.copyWith(profile: _profile('Adaptive v2'));
    workflow.setWorkflow(next);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(de1.setProfileCalls.length, equals(1));

    workflow.setWorkflow(next.copyWith(profile: _profile('Adaptive v2')));
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(
      de1.setProfileCalls.length,
      equals(1),
      reason: 'equal profile value must not trigger a second BLE upload',
    );
  });

  test('non-profile workflow changes do not trigger setProfile', () async {
    final initial = workflow.currentWorkflow;
    workflow.setWorkflow(initial.copyWith(name: 'renamed'));
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(de1.setProfileCalls, isEmpty);
  });

  test('a failed setProfile is not marked pushed — the same profile still '
      'lands via the automatic retry', () async {
    final wf = WorkflowController();
    final dc = DeviceController([MockDeviceDiscoveryService()]);
    await dc.initialize();
    final controller = De1Controller(controller: dc);
    final flaky = _FlakyDe1(failures: 0);
    await controller.connectToDe1(flaky);
    await settleInit(controller, flaky);
    final flakySync = WorkflowDeviceSync(
      workflowController: wf,
      de1Controller: controller,
      retryDelays: const [Duration(milliseconds: 20)],
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    flaky.setProfileCalls.clear();
    flaky.failures = 1;

    wf.setWorkflow(wf.currentWorkflow.copyWith(profile: _profile('Cleaning')));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(flaky.setProfileCalls, isEmpty);

    wf.setWorkflow(wf.currentWorkflow.copyWith(profile: _profile('Cleaning')));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(flaky.setProfileCalls.length, equals(1));
    expect(flaky.setProfileCalls.single.title, equals('Cleaning'));

    flakySync.dispose();
  });

  test(
    'dispose removes the listener — later workflow changes are ignored',
    () async {
      final initial = workflow.currentWorkflow;
      sync.dispose();

      workflow.setWorkflow(
        initial.copyWith(profile: _profile('After dispose')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1.setProfileCalls, isEmpty);
    },
  );

  group('serialized coalescing push with retry', () {
    const retryDelays = [
      Duration(milliseconds: 20),
      Duration(milliseconds: 40),
    ];

    late WorkflowController wf;
    WorkflowDeviceSync? activeSync;

    Future<De1Controller> connect(TestDe1 testDe1) async {
      final dc = DeviceController([MockDeviceDiscoveryService()]);
      await dc.initialize();
      final controller = De1Controller(controller: dc);
      await controller.connectToDe1(testDe1);
      await settleInit(controller, testDe1);
      return controller;
    }

    WorkflowDeviceSync buildSync(De1Controller controller) {
      final s = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: controller,
        retryDelays: retryDelays,
      );
      activeSync = s;
      return s;
    }

    Future<void> settleConnectPush({_GatedDe1? gated}) async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (gated != null) {
        gated.completeNext();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    void applyProfile(String title) {
      wf.setWorkflow(wf.currentWorkflow.copyWith(profile: _profile(title)));
    }

    setUp(() {
      wf = WorkflowController();
      activeSync = null;
    });

    tearDown(() {
      activeSync?.dispose();
    });

    test(
      'uploads never overlap and intermediate profiles are skipped',
      () async {
        final gated = _GatedDe1();
        final controller = await connect(gated);
        buildSync(controller);
        await settleConnectPush(gated: gated);
        gated.setProfileCalls.clear();

        applyProfile('A');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(gated.setProfileCalls.map((p) => p.title), [
          'A',
        ], reason: 'first change starts an upload immediately');

        applyProfile('B');
        applyProfile('C');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(
          gated.setProfileCalls.length,
          1,
          reason: 'no second upload may start while A is in flight',
        );

        gated.completeNext();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(gated.setProfileCalls.map((p) => p.title), [
          'A',
          'C',
        ], reason: 'B was superseded by C before its upload started');

        gated.completeNext();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(
          gated.maxInFlight,
          1,
          reason: 'profile uploads must be strictly serialized',
        );
        expect(gated.pendingUploads, 0);
      },
    );

    test(
      'a failed upload is retried automatically, no workflow change needed',
      () async {
        final flaky = _FlakyDe1(failures: 0);
        final controller = await connect(flaky);
        buildSync(controller);
        await settleConnectPush();
        flaky.setProfileCalls.clear();
        flaky.failures = 1;

        applyProfile('Cleaning');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(
          flaky.setProfileCalls,
          isEmpty,
          reason: 'first attempt fails; retry not due yet',
        );

        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(flaky.setProfileCalls.map((p) => p.title), [
          'Cleaning',
        ], reason: 'retry must fire without any further workflow change');
      },
    );

    test('a pending retry pushes the latest desired profile', () async {
      final flaky = _FlakyDe1(failures: 0);
      final controller = await connect(flaky);
      buildSync(controller);
      await settleConnectPush();
      flaky.setProfileCalls.clear();
      flaky.failures = 1;

      applyProfile('A');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      applyProfile('B');

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(flaky.setProfileCalls.map((p) => p.title), [
        'B',
      ], reason: 'superseded profile A must never be uploaded');
    });

    test('backoff walks the delay list until the upload lands', () async {
      final flaky = _FlakyDe1(failures: 0);
      final controller = await connect(flaky);
      buildSync(controller);
      await settleConnectPush();
      flaky.setProfileCalls.clear();
      flaky.totalCalls = 0;
      flaky.failures = 2;

      applyProfile('Stubborn');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        flaky.setProfileCalls,
        isEmpty,
        reason: 'second retry is not due before 60ms',
      );

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(flaky.setProfileCalls.map((p) => p.title), ['Stubborn']);
      expect(flaky.totalCalls, 3);
    });

    test('machine disconnect cancels a pending retry', () async {
      final flaky = _FlakyDe1(failures: 0);
      final controller = await connect(flaky);
      buildSync(controller);
      await settleConnectPush();
      flaky.totalCalls = 0;
      flaky.failures = 100;

      applyProfile('Doomed');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(flaky.totalCalls, 1);

      flaky.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        flaky.totalCalls,
        1,
        reason: 'no retry may fire after the machine disconnected',
      );
    });

    test('DeviceNotConnectedException does not schedule a retry', () async {
      final gone = _NotConnectedDe1();
      final controller = await connect(gone);
      buildSync(controller);
      await settleConnectPush();
      gone.totalCalls = 0;

      applyProfile('Unreachable');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        gone.totalCalls,
        1,
        reason: 'reconnect path owns the re-upload; no retry timer',
      );
    });

    test('dispose cancels a pending retry', () async {
      final flaky = _FlakyDe1(failures: 0);
      final controller = await connect(flaky);
      final s = buildSync(controller);
      await settleConnectPush();
      flaky.totalCalls = 0;
      flaky.failures = 100;

      applyProfile('Doomed');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(flaky.totalCalls, 1);

      s.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(flaky.totalCalls, 1);
    });

    test('reverting to the last-pushed profile while another upload is in '
        'flight still converges to the reverted profile', () async {
      final gated = _GatedDe1();
      final controller = await connect(gated);
      buildSync(controller);
      await settleConnectPush(gated: gated);
      gated.setProfileCalls.clear();

      applyProfile('P1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      gated.completeNext();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      applyProfile('P2');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      applyProfile('P1');
      gated.completeNext();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(gated.setProfileCalls.map((p) => p.title), [
        'P1',
        'P2',
        'P1',
      ], reason: 'device must converge to the workflow profile, not P2');

      gated.completeNext();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(gated.maxInFlight, 1);
    });

    test('a workflow change with the same profile leaves a pending retry\'s '
        'backoff undisturbed', () async {
      final flaky = _FlakyDe1(failures: 0);
      final controller = await connect(flaky);
      buildSync(controller);
      await settleConnectPush();
      flaky.totalCalls = 0;
      flaky.failures = 100;

      applyProfile('Same');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(flaky.totalCalls, 1);

      applyProfile('Same');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(
        flaky.totalCalls,
        1,
        reason: 'identical content must not reset the backoff to now',
      );

      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        flaky.totalCalls,
        greaterThanOrEqualTo(2),
        reason: 'the pending retry must survive the duplicate change',
      );
    });

    test('failed upload invalidates last-pushed — reverting to the previous '
        'profile re-uploads instead of short-circuiting', () async {
      final de1 = _FailNthDe1({3});
      final controller = await connect(de1);
      buildSync(controller);
      await settleConnectPush();
      de1.setProfileCalls.clear();

      applyProfile('P1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(de1.setProfileCalls.map((p) => p.title), ['P1']);

      applyProfile('P2');
      await Future<void>.delayed(const Duration(milliseconds: 5));

      applyProfile('P1');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(de1.setProfileCalls.map((p) => p.title), ['P1', 'P1']);
    });
  });

  group('on-connect profile push via initSettled', () {
    late WorkflowController wf;
    WorkflowDeviceSync? activeSync;

    setUp(() {
      wf = WorkflowController();
      wf.setWorkflow(
        wf.currentWorkflow.copyWith(profile: _profile('Persisted')),
      );
      activeSync = null;
    });

    tearDown(() {
      activeSync?.dispose();
    });

    Future<De1Controller> freshController() async {
      final dc = DeviceController([MockDeviceDiscoveryService()]);
      await dc.initialize();
      return De1Controller(controller: dc);
    }

    WorkflowDeviceSync buildSync(
      De1Controller controller, {
      void Function(ConnectionError)? onUploadError,
      void Function()? onUploadErrorCleared,
    }) {
      final s = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: onUploadError,
        onUploadErrorCleared: onUploadErrorCleared,
      );
      activeSync = s;
      return s;
    }

    test('connecting a machine pushes the current workflow profile', () async {
      final controller = await freshController();
      buildSync(controller);
      final de1 = _RecordingDe1();

      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1.setProfileCalls.map((p) => p.title), ['Persisted']);
    });

    test(
      'a machine already connected at construction still gets the profile',
      () async {
        final controller = await freshController();
        final de1 = _RecordingDe1();
        await controller.connectToDe1(de1);
        await settleInit(controller, de1);

        buildSync(controller);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(de1.setProfileCalls.map((p) => p.title), ['Persisted']);
      },
    );

    test('reconnect re-pushes the same profile', () async {
      final controller = await freshController();
      buildSync(controller);
      final de1 = _RecordingDe1();
      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(de1.setProfileCalls.length, 1);

      de1.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      de1.setConnectionState(ConnectionState.connected);

      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1.setProfileCalls.map((p) => p.title), [
        'Persisted',
        'Persisted',
      ]);
    });

    test(
      'a failed on-connect push retries with backoff until it lands',
      () async {
        final controller = await freshController();
        buildSync(controller);
        final flaky = _FlakyDe1(failures: 1);

        await controller.connectToDe1(flaky);
        await settleInit(controller, flaky);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(flaky.setProfileCalls.map((p) => p.title), ['Persisted']);
      },
    );

    test(
      'a retried upload hands over the authored profile unmodified',
      () async {
        final authored = _limiterProfile('Retried');
        final jsonBefore = jsonEncode(authored.toJson());
        final limitersBefore = [
          for (final step in authored.steps) step.limiter,
        ];
        wf.setWorkflow(wf.currentWorkflow.copyWith(profile: authored));

        final controller = await freshController();
        buildSync(controller);
        final flaky = _FlakyDe1(failures: 1);

        await controller.connectToDe1(flaky);
        await settleInit(controller, flaky);
        await flaky.landed.future;

        expect(flaky.setProfileCalls, hasLength(1));
        expect(
          identical(flaky.setProfileCalls.single, authored),
          isTrue,
          reason: 'the sync must not substitute a defaulted profile',
        );
        expect(jsonEncode(authored.toJson()), jsonBefore);
        expect([
          for (final step in authored.steps) step.limiter,
        ], limitersBefore);
        expect(identical(authored.steps[0].limiter, null), isTrue);
        expect(
          authored.steps[1].limiter,
          const StepLimiter(value: 0, range: 0.6),
        );
      },
    );

    test('upload failure surfaces once via onUploadError and clears via '
        'onUploadErrorCleared when a retry lands', () async {
      final errors = <ConnectionError>[];
      var cleared = 0;
      final controller = await freshController();
      buildSync(
        controller,
        onUploadError: errors.add,
        onUploadErrorCleared: () => cleared++,
      );
      final flaky = _FlakyDe1(failures: 2);

      await controller.connectToDe1(flaky);
      await settleInit(controller, flaky);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(errors.length, 1);
      expect(errors.single.kind, ConnectionErrorKind.profileUploadFailed);
      expect(errors.single.severity, ConnectionErrorSeverity.warning);
      expect(cleared, 0);

      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(errors.length, 1);

      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(flaky.setProfileCalls.map((p) => p.title), ['Persisted']);
      expect(cleared, 1);
    });

    test('no profile push before init settles', () async {
      final controller = await freshController();
      final de1 = _RecordingDe1();
      buildSync(controller);

      await controller.connectToDe1(de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1.setProfileCalls, isEmpty);

      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(de1.setProfileCalls.map((p) => p.title), ['Persisted']);
    });

    test('dispose clears the error when still current', () async {
      var cleared = 0;
      final controller = await freshController();
      final de1 = _FlakyDe1(failures: 100);
      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final syncUnderTest = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: (_) {},
        onUploadErrorCleared: () => cleared++,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(cleared, 0);

      syncUnderTest.dispose();
      expect(cleared, 1);
    });

    test('disconnect clears error via onUploadErrorCleared', () async {
      var cleared = 0;
      final controller = await freshController();
      final de1 = _FlakyDe1(failures: 100);
      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // ignore: unused_local_variable
      final syncUnderTest = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: (_) {},
        onUploadErrorCleared: () => cleared++,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(cleared, 0);

      de1.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(cleared, 1);
    });

    test('startup-default failure does not strand profile recovery', () async {
      final controller = await freshController();
      final de1 = _FanFailsDe1();
      buildSync(controller);

      await controller.connectToDe1(de1);
      await settleInit(controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1.setProfileCalls.map((p) => p.title), ['Persisted']);
    });

    test('stale A init does not mutate B-facing state', () async {
      final controller = await freshController();
      buildSync(controller);
      final steamEvents = <SteamSettings>[];
      final hotWaterEvents = <HotWaterData>[];
      final rinseEvents = <RinseData>[];
      final steamSub = controller.steamData.listen(steamEvents.add);
      final hotWaterSub = controller.hotWaterData.listen(hotWaterEvents.add);
      final rinseSub = controller.rinseData.listen(rinseEvents.add);
      addTearDown(steamSub.cancel);
      addTearDown(hotWaterSub.cancel);
      addTearDown(rinseSub.cancel);

      final de1A = _BlockingDefaultsDe1(deviceId: 'de1-A');
      await controller.connectToDe1(de1A);
      await de1A.fanWriteStarted.future;

      de1A.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      controller.defaultWorkflow = wf.currentWorkflow;
      final de1B = _BlockingDefaultsDe1(deviceId: 'de1-B');
      await controller.connectToDe1(de1B);
      await de1B.fanWriteStarted.future;
      final bGeneration = controller.connectionGeneration;
      de1B.releaseFanWrite.complete();
      await controller.initSettled.firstWhere((value) => value == bGeneration);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final bOperationsAfterInit = List<String>.of(de1B.operations);
      final steamEventCountAfterBInit = steamEvents.length;
      final hotWaterEventCountAfterBInit = hotWaterEvents.length;
      final rinseEventCountAfterBInit = rinseEvents.length;

      de1A.releaseFanWrite.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(de1B.operations, bOperationsAfterInit);
      expect(steamEvents, hasLength(steamEventCountAfterBInit));
      expect(hotWaterEvents, hasLength(hotWaterEventCountAfterBInit));
      expect(rinseEvents, hasLength(rinseEventCountAfterBInit));
      expect(de1B.setProfileCalls.map((p) => p.title), [
        'Persisted',
      ], reason: 'B should receive the profile via initSettled');
    });

    test('stale init does not emit B\'s generation', () async {
      final controller = await freshController();
      final initGenerations = <int?>[];
      controller.initSettled.listen(initGenerations.add);

      final de1A = _BlockingDefaultsDe1(deviceId: 'de1-A');
      await controller.connectToDe1(de1A);
      await de1A.fanWriteStarted.future;

      de1A.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final de1B = _RecordingDe1(deviceId: 'de1-B');
      controller.defaultWorkflow = wf.currentWorkflow;
      await controller.connectToDe1(de1B);
      await settleInit(controller, de1B);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        initGenerations.where((g) => g != null).length,
        1,
        reason:
            'B should be the only init that emits a generation '
            '(A\'s stale init must not emit)',
      );

      de1A.releaseFanWrite.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        initGenerations.where((g) => g != null).length,
        1,
        reason:
            'A\'s stale init must not emit initSettled '
            'after releasing the block',
      );
    });

    test('stale init does not cause extra B profile push', () async {
      final controller = await freshController();
      buildSync(controller);

      final de1A = _BlockingDefaultsDe1(deviceId: 'de1-A');
      await controller.connectToDe1(de1A);
      await de1A.fanWriteStarted.future;

      de1A.setConnectionState(ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final de1B = _RecordingDe1(deviceId: 'de1-B');
      controller.defaultWorkflow = wf.currentWorkflow;
      await controller.connectToDe1(de1B);
      await settleInit(controller, de1B);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        de1B.setProfileCalls.length,
        1,
        reason: 'B should receive exactly one on-connect profile push',
      );

      de1A.releaseFanWrite.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        de1B.setProfileCalls.length,
        1,
        reason: 'A resuming must not trigger another B profile push',
      );
    });
  });

  group('WorkflowDeviceSync integration with ConnectionManager', () {
    late ConnectionManager connectionManager;
    late MockDeviceScanner mockScanner;
    late MockScaleController mockScaleController;
    late MockSettingsService mockSettingsService;
    late SettingsController settingsController;
    late WorkflowController wf;
    late De1Controller de1Controller;
    WorkflowDeviceSync? activeSync;

    setUp(() async {
      wf = WorkflowController();
      wf.setWorkflow(
        wf.currentWorkflow.copyWith(profile: _profile('Persisted')),
      );
      mockScanner = MockDeviceScanner();
      mockScaleController = MockScaleController();
      mockSettingsService = MockSettingsService();
      settingsController = SettingsController(mockSettingsService);
      await settingsController.loadSettings();

      final dc = DeviceController([MockDeviceDiscoveryService()]);
      await dc.initialize();
      de1Controller = De1Controller(controller: dc);
      de1Controller.defaultWorkflow = wf.currentWorkflow;

      connectionManager = ConnectionManager(
        deviceScanner: mockScanner,
        de1Controller: de1Controller,
        scaleController: mockScaleController,
        settingsController: settingsController,
      );
    });

    tearDown(() async {
      activeSync?.dispose();
      connectionManager.dispose();
      mockScanner.dispose();
    });

    test(
      'wired path: WorkflowDeviceSync -> reportError -> status.error',
      () async {
        final de1 = _FlakyDe1(failures: 100);

        activeSync = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: de1Controller,
          retryDelays: const [Duration(milliseconds: 20)],
          onUploadError: (err) => connectionManager.reportError(err),
          onUploadErrorCleared: () => connectionManager.clearErrorOfKind(
            ConnectionErrorKind.profileUploadFailed,
          ),
        );

        await de1Controller.connectToDe1(de1);
        await settleInit(de1Controller, de1);
        await Future<void>.delayed(const Duration(milliseconds: 15));

        expect(
          connectionManager.currentStatus.error?.kind,
          ConnectionErrorKind.profileUploadFailed,
          reason:
              'profile upload failure must surface on ConnectionManager.status',
        );

        expect(
          de1.totalCalls,
          greaterThanOrEqualTo(1),
          reason: 'retries must have been attempted',
        );
      },
    );

    test('clearErrorOfKind is kind-specific', () async {
      final de1 = _FlakyDe1(failures: 100);

      activeSync = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: de1Controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: (err) => connectionManager.reportError(err),
        onUploadErrorCleared: () => connectionManager.clearErrorOfKind(
          ConnectionErrorKind.profileUploadFailed,
        ),
      );

      await de1Controller.connectToDe1(de1);
      await settleInit(de1Controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      connectionManager.debugEmitError(
        kind: ConnectionErrorKind.machineConnectFailed,
        severity: 'error',
        message: 'machine failed',
      );

      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.machineConnectFailed,
        reason: 'new error must replace profileUploadFailed',
      );

      connectionManager.clearErrorOfKind(
        ConnectionErrorKind.profileUploadFailed,
      );

      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.machineConnectFailed,
        reason:
            'clearErrorOfKind for profileUploadFailed must not clear '
            'the unrelated machineConnectFailed',
      );
    });

    test('clearErrorOfKind clears when still current', () async {
      final de1 = _FlakyDe1(failures: 100);

      activeSync = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: de1Controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: (err) => connectionManager.reportError(err),
        onUploadErrorCleared: () => connectionManager.clearErrorOfKind(
          ConnectionErrorKind.profileUploadFailed,
        ),
      );

      await de1Controller.connectToDe1(de1);
      await settleInit(de1Controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.profileUploadFailed,
      );

      connectionManager.clearErrorOfKind(
        ConnectionErrorKind.profileUploadFailed,
      );

      expect(
        connectionManager.currentStatus.error,
        isNull,
        reason: 'clearErrorOfKind must clear matching error',
      );
    });

    test('phasePersistent survives debug phase transitions', () async {
      final de1 = _FlakyDe1(failures: 100);

      activeSync = WorkflowDeviceSync(
        workflowController: wf,
        de1Controller: de1Controller,
        retryDelays: const [Duration(milliseconds: 20)],
        onUploadError: (err) => connectionManager.reportError(err),
        onUploadErrorCleared: () => connectionManager.clearErrorOfKind(
          ConnectionErrorKind.profileUploadFailed,
        ),
      );

      await de1Controller.connectToDe1(de1);
      await settleInit(de1Controller, de1);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.profileUploadFailed,
      );

      connectionManager.debugSetPhase(ConnectionPhase.scanning);
      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.profileUploadFailed,
        reason: 'phasePersistent error must survive scanning',
      );

      connectionManager.debugSetPhase(ConnectionPhase.connectingMachine);
      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.profileUploadFailed,
        reason: 'phasePersistent error must survive connectingMachine',
      );

      connectionManager.debugSetPhase(ConnectionPhase.ready);
      expect(
        connectionManager.currentStatus.error?.kind,
        ConnectionErrorKind.profileUploadFailed,
        reason: 'phasePersistent error must survive ready',
      );
    });
  });

  group('UnifiedDe1 production cache invalidation', () {
    test('reconnect clears _currentProfile so same-profile upload is not '
        'skipped', () async {
      final transport = FakeBleTransport();
      transport.queueOnConnectResponses();

      final de1 = UnifiedDe1(transport: transport);
      await de1.onConnect();

      final profile = _profile('TestProfile');
      await de1.setProfile(profile);
      final writesAfterFirst = transport.writes.length;

      await de1.disconnect();
      transport.queueOnConnectResponses();
      await de1.onConnect();

      await de1.setProfile(profile);
      final writesAfterReconnect = transport.writes.length;

      expect(
        writesAfterReconnect,
        greaterThan(writesAfterFirst),
        reason: 'same-profile upload after reconnect must write',
      );

      final writesBeforeDedup = transport.writes.length;
      await de1.setProfile(profile);
      expect(
        transport.writes.length,
        writesBeforeDedup,
        reason: 'same-profile upload without reconnect must deduplicate',
      );
    });
  });

  // A capability refusal (missing ProfileModeCaps / not a Bengle) is PERMANENT
  // for the connection — the gate throws ProfileModeUnsupportedException before
  // any BLE write, so nothing is wedged and retrying can never succeed. The
  // sync must PARK on it (no retry timer) and re-attempt only when the workflow
  // profile changes or the machine reconnects.
  group('capability refusal parks (no retry loop)', () {
    late WorkflowController wf;
    WorkflowDeviceSync? activeSync;

    setUp(() {
      wf = WorkflowController();
      activeSync = null;
    });

    tearDown(() {
      activeSync?.dispose();
    });

    Future<De1Controller> connect(TestDe1 testDe1) async {
      final dc = DeviceController([MockDeviceDiscoveryService()]);
      await dc.initialize();
      final controller = De1Controller(controller: dc);
      await controller.connectToDe1(testDe1);
      testDe1.emitShotSettings(
        De1ShotSettings(
          steamSetting: 0,
          targetSteamTemp: 150,
          targetSteamDuration: 30,
          targetHotWaterTemp: 75,
          targetHotWaterVolume: 50,
          targetHotWaterDuration: 30,
          targetShotVolume: 36,
          groupTemp: 94.0,
        ),
      );
      await _elapse(const Duration(milliseconds: 150));
      return controller;
    }

    test(
      'a refused profile parks: attempted once, no auto-retry, and a '
      'workflow change re-attempts',
      () => _runInFakeTime(() async {
        final refusing = _RefusingDe1(refuseTitle: 'Lever demo');
        final controller = await connect(refusing);
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [
            Duration(milliseconds: 20),
            Duration(milliseconds: 40),
          ],
        );
        activeSync = s;
        // Attaching to an already-connected machine triggers the on-connect push
        // (the current workflow profile) once via initSettled. Let it land, then
        // reset the counter so this test measures only the refusal cycle.
        await _elapse(const Duration(milliseconds: 10));
        refusing.totalCalls = 0;
        refusing.setProfileCalls.clear();
        // Select the unsupported lever profile — refused once at the gate.
        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.totalCalls, 1, reason: 'attempted exactly once');

        // Wait past every backoff delay: a permanent refusal must NOT retry.
        await _elapse(const Duration(milliseconds: 120));
        expect(
          refusing.totalCalls,
          1,
          reason: 'a permanent capability refusal must never be retried',
        );

        // A genuine workflow-profile change clears the park and re-attempts.
        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Adaptive')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.setProfileCalls.map((p) => p.title), [
          'Lever demo',
          'Adaptive',
        ], reason: 'a workflow change triggers a fresh attempt');
      }),
    );

    test(
      're-selecting the same refused profile does not re-attempt',
      () => _runInFakeTime(() async {
        final refusing = _RefusingDe1(refuseTitle: 'Lever demo');
        final controller = await connect(refusing);
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [Duration(milliseconds: 20)],
        );
        activeSync = s;
        // Let the on-connect push (current workflow profile) land, then reset so
        // this test measures only the refusal cycle.
        await _elapse(const Duration(milliseconds: 10));
        refusing.totalCalls = 0;
        refusing.setProfileCalls.clear();

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.totalCalls, 1);

        // Re-select the SAME (still-refused) profile: no new attempt.
        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 60));
        expect(
          refusing.totalCalls,
          1,
          reason: 'parked on the same refused profile — no re-attempt',
        );
      }),
    );

    test(
      'a power-exit refusal parks identically (the park is exception-driven, '
      'so it inherits for a power exit with no park-side change)',
      () => _runInFakeTime(() async {
        // The gate throws the same ProfileModeUnsupportedException for a power
        // exit as for a lever step, so the park path needs no per-reason branch.
        final refusing = _RefusingDe1(refuseTitle: 'Power exit demo');
        final controller = await connect(refusing);
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [
            Duration(milliseconds: 20),
            Duration(milliseconds: 40),
          ],
        );
        activeSync = s;
        await _elapse(const Duration(milliseconds: 10));
        refusing.totalCalls = 0;
        refusing.setProfileCalls.clear();

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Power exit demo')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.totalCalls, 1, reason: 'attempted exactly once');

        await _elapse(const Duration(milliseconds: 120));
        expect(
          refusing.totalCalls,
          1,
          reason: 'a permanent power-exit refusal must never be retried',
        );

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Adaptive')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.setProfileCalls.map((p) => p.title), [
          'Power exit demo',
          'Adaptive',
        ], reason: 'a workflow change clears the park and re-attempts');
      }),
    );

    test(
      'a refusal of an in-flight profile still uploads the newer '
      'selection',
      () => _runInFakeTime(() async {
        final gated = _GatedRefusingDe1(refuseTitle: 'Lever demo');
        final controller = await connect(gated);
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [Duration(milliseconds: 20)],
        );
        activeSync = s;
        await _elapse(const Duration(milliseconds: 10));
        while (gated.pendingUploads > 0) {
          gated.completeNext();
          await _elapse(const Duration(milliseconds: 10));
        }
        gated.setProfileCalls.clear();

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(gated.setProfileCalls.map((p) => p.title), ['Lever demo']);

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Adaptive')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(gated.setProfileCalls.length, 1);

        gated.completeNext();
        await _elapse(const Duration(milliseconds: 10));
        expect(gated.setProfileCalls.map((p) => p.title), [
          'Lever demo',
          'Adaptive',
        ], reason: 'the newer selection must not be stranded by the refusal');

        gated.completeNext();
        await _elapse(const Duration(milliseconds: 60));
        expect(gated.setProfileCalls.map((p) => p.title), [
          'Lever demo',
          'Adaptive',
        ], reason: 'Adaptive uploads once and Lever demo is not retried');
        expect(gated.pendingUploads, 0);
      }),
    );

    test(
      'a refusal surfaces once via onUploadError with its reason, is not '
      'retried, and a good selection clears it',
      () => _runInFakeTime(() async {
        final refusing = _RefusingDe1(refuseTitle: 'Lever demo');
        final controller = await connect(refusing);
        final errors = <ConnectionError>[];
        var cleared = 0;
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [
            Duration(milliseconds: 20),
            Duration(milliseconds: 40),
          ],
          onUploadError: errors.add,
          onUploadErrorCleared: () => cleared++,
        );
        activeSync = s;
        await _elapse(const Duration(milliseconds: 10));
        refusing.totalCalls = 0;
        refusing.setProfileCalls.clear();

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 120));
        expect(refusing.totalCalls, 1, reason: 'no retry of a refusal');
        expect(errors.length, 1, reason: 'the refusal is shown exactly once');
        expect(errors.single.kind, ConnectionErrorKind.profileUploadFailed);
        expect(
          errors.single.message,
          contains('does not support the Lever pump mode'),
        );
        expect(cleared, 0);

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Adaptive')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(refusing.setProfileCalls.map((p) => p.title), [
          'Lever demo',
          'Adaptive',
        ]);
        expect(cleared, 1);
        expect(errors.length, 1);
      }),
    );

    test(
      'a transient failure after a refusal replaces the refusal '
      'message',
      () => _runInFakeTime(() async {
        final refusing = _RefusingDe1(refuseTitle: 'Lever demo');
        final controller = await connect(refusing);
        final errors = <ConnectionError>[];
        var cleared = 0;
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [Duration(milliseconds: 20)],
          onUploadError: errors.add,
          onUploadErrorCleared: () => cleared++,
        );
        activeSync = s;
        await _elapse(const Duration(milliseconds: 10));

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(errors.length, 1);

        refusing.transientFailures = 1;
        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Adaptive')),
        );
        await _elapse(const Duration(milliseconds: 10));
        expect(errors.length, 2, reason: 'the stale refusal must not hide it');
        expect(errors.last.message, contains('retrying automatically'));
        expect(cleared, 0);

        await _elapse(const Duration(milliseconds: 40));
        expect(refusing.setProfileCalls.last.title, 'Adaptive');
        expect(cleared, 1);
        expect(errors.length, 2);
      }),
    );

    test(
      'a transient failure then a refusal shows the refusal, and a '
      'disconnect clears it',
      () => _runInFakeTime(() async {
        final refusing = _RefusingDe1(
          refuseTitle: 'Lever demo',
          transientFailures: 1,
        );
        final controller = await connect(refusing);
        final errors = <ConnectionError>[];
        var cleared = 0;
        final s = WorkflowDeviceSync(
          workflowController: wf,
          de1Controller: controller,
          retryDelays: const [Duration(milliseconds: 20)],
          onUploadError: errors.add,
          onUploadErrorCleared: () => cleared++,
        );
        activeSync = s;
        await _elapse(const Duration(milliseconds: 5));
        expect(errors.length, 1, reason: 'the on-connect push failed once');

        wf.setWorkflow(
          wf.currentWorkflow.copyWith(profile: _profile('Lever demo')),
        );
        await _elapse(const Duration(milliseconds: 60));
        expect(errors.length, 2);
        expect(
          errors.last.message,
          contains('does not support the Lever pump mode'),
        );
        expect(cleared, 0);

        refusing.setConnectionState(ConnectionState.disconnected);
        await _elapse(const Duration(milliseconds: 10));
        expect(cleared, 1);
      }),
    );
  });
}

Future<void> _elapse(Duration duration) {
  // real-time-test: virtual time; every caller runs inside _runInFakeTime
  return Future<void>.delayed(duration);
}

void _runInFakeTime(Future<void> Function() body) {
  fakeAsync((async) {
    var finished = false;
    Object? failure;
    StackTrace? failureStack;
    body().then(
      (_) => finished = true,
      onError: (Object error, StackTrace stack) {
        failure = error;
        failureStack = stack;
        finished = true;
      },
    );
    final deadline = async.elapsed + const Duration(seconds: 30);
    while (!finished && async.elapsed < deadline) {
      async.elapse(const Duration(milliseconds: 1));
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack!);
    }
    expect(finished, isTrue, reason: 'the body must finish in virtual time');
  });
}
