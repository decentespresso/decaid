import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_settings_committer.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/home/quick_editors.dart';
import 'package:reaprime/src/tablet_ui/home/tank_gauge.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';

import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_de1.dart';
import '../helpers/test_scale.dart';
import '../helpers/test_scale_controller.dart';

class _Machine extends TestDe1 {
  bool placeholder = false;
  bool purgeModeFails = false;

  _Machine({super.groupHeadControllerPresent, super.name});

  @override
  MachineInfo get machineInfo => placeholder
      ? MachineInfo(
          version: '0',
          model: 'Unknown',
          serialNumber: '0',
          groupHeadControllerPresent: false,
          extra: {},
        )
      : super.machineInfo;

  @override
  Future<int> getSteamPurgeMode() async =>
      purgeModeFails ? throw StateError('unsupported') : 0;
}

class _De1Controller extends MockDe1Controller {
  De1Interface? connected;
  final List<MachineState> requested = [];
  final List<(Workflow, Workflow)> settingsWrites = [];
  final List<int> purgeModes = [];
  final List<int> refillLevels = [];
  bool failWrites = false;

  _De1Controller() : super(controller: DeviceController([]));

  @override
  De1Interface? get connectedDe1OrNull => connected;

  @override
  Future<void> requestMachineState(MachineState state) async =>
      requested.add(state);

  @override
  Future<void> updateWorkflowSettings(
    Workflow previous,
    Workflow updated,
  ) async {
    settingsWrites.add((previous, updated));
    if (failWrites) throw StateError('write failed');
  }

  @override
  Future<void> updateMachineSettings({
    bool? usb,
    int? fan,
    double? flushTemp,
    double? flushFlow,
    double? flushTimeout,
    double? hotWaterFlow,
    double? steamFlow,
    int? tankTemp,
    int? steamPurgeMode,
  }) async {
    if (failWrites) throw StateError('write failed');
    purgeModes.add(steamPurgeMode!);
  }

  @override
  Future<void> updateRefillLevel(int? refillLevel) async {
    if (failWrites) throw StateError('write failed');
    refillLevels.add(refillLevel!);
  }
}

class _ZeroingScale extends TestScale {
  late TestScaleController controller;
  double afterTare = 0;

  @override
  Future<void> tare() async {
    await super.tare();
    controller.emitWeight(afterTare);
  }
}

class _Presence extends PresenceController {
  int heartbeats = 0;

  _Presence({required super.de1Controller, required super.settingsController});

  @override
  int heartbeat() => ++heartbeats;
}

class _Dial {
  final settings = SettingsController(MockSettingsService());
  final de1 = _De1Controller();
  final scaleDevice = _ZeroingScale();
  late final scale = TestScaleController(scaleDevice);
  final workflow = WorkflowController();
  late final presence = _Presence(
    de1Controller: de1,
    settingsController: settings,
  );
  final _Machine machine;

  _Dial({bool groupHead = true, String name = 'DE1XL'})
    : machine = _Machine(groupHeadControllerPresent: groupHead, name: name) {
    scaleDevice.controller = scale;
  }

  Workflow get current => workflow.currentWorkflow;
}

Finder _key(String key) => find.byKey(Key(key));

String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(_key(key)).data!;

const _committed = Duration(milliseconds: 450);

Future<void> _pump(
  WidgetTester tester,
  _Dial dial, {
  bool connectMachine = true,
  bool connectScale = false,
}) async {
  tester.view.physicalSize = const Size(962, 601);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (!connectScale) dial.scale.simulateDisconnect();
  await tester.pumpWidget(
    MaterialApp(
      home: TabletShellView(
        settingsController: dial.settings,
        de1Controller: dial.de1,
        scaleController: dial.scale,
        workflowController: dial.workflow,
        presenceController: dial.presence,
        clock: () => DateTime(2026, 12, 21, 7, 42),
        idleTimeout: null,
      ),
    ),
  );
  if (connectMachine) {
    dial.de1.connected = dial.machine;
    dial.de1.de1Subject.add(dial.machine);
  }
  await tester.pump();
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(_key(key));
  await tester.pump();
  await tester.pump();
}

Future<void> _emit(
  WidgetTester tester,
  _Dial dial,
  MachineState state, [
  MachineSubstate substate = MachineSubstate.idle,
]) async {
  dial.machine.emitStateAndSubstate(state, substate);
  await tester.pump();
  await tester.pump();
}

Profile _withBeverage(Profile profile, BeverageType type) =>
    profile.copyWith(beverageType: type);

void main() {
  group('starting', () {
    testWidgets('a group head machine offers no start anywhere on Home', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);

      expect(_key('dial-brew'), findsNothing);
      expect(_text(tester, 'dial-plaque-title'), 'Ready');
      expect(_text(tester, 'dial-plaque-detail'), 'Press the group head');
      await tester.tap(_key('dial-plaque'), warnIfMissed: false);
      await tester.pump();

      for (final (row, editor) in [
        ('home-steam', 'steam'),
        ('home-hot-water', 'hotWater'),
        ('home-flush', 'flush'),
      ]) {
        expect(_key('$row-start'), findsNothing);
        await _tap(tester, row);
        expect(_key('quick-editor-$editor'), findsOneWidget);
        expect(_text(tester, 'editor-hint'), contains('on the group head'));
        await _tap(tester, 'editor-done');
      }
      expect(dial.de1.requested, isEmpty);
    });

    testWidgets('each play button starts exactly its own operation', (
      tester,
    ) async {
      final dial = _Dial(groupHead: false);
      await _pump(tester, dial);

      for (final (key, state) in [
        ('dial-brew', MachineState.espresso),
        ('home-steam-start', MachineState.steam),
        ('home-hot-water-start', MachineState.hotWater),
        ('home-flush-start', MachineState.flush),
      ]) {
        dial.de1.requested.clear();
        await _tap(tester, key);
        expect(dial.de1.requested, [state], reason: key);
      }
    });

    testWidgets('row taps edit without starting on a tablet-start machine', (
      tester,
    ) async {
      final dial = _Dial(groupHead: false);
      await _pump(tester, dial);
      for (final row in ['home-steam', 'home-hot-water', 'home-flush']) {
        await _tap(tester, row);
        expect(_key('editor-title'), findsOneWidget);
        await _tap(tester, 'editor-back');
      }
      expect(dial.de1.requested, isEmpty);
    });

    testWidgets('an unidentified machine is checked, then offers Brew', (
      tester,
    ) async {
      final dial = _Dial(groupHead: false);
      dial.machine.placeholder = true;
      await _pump(tester, dial);
      expect(_text(tester, 'dial-plaque-title'), 'Checking machine');
      expect(_key('dial-brew'), findsNothing);
      expect(_key('home-steam-start'), findsNothing);

      dial.machine.placeholder = false;
      await _emit(tester, dial, MachineState.idle);
      expect(_key('dial-brew'), findsOneWidget);
    });

    testWidgets('no machine shows no start controls', (tester) async {
      await _pump(tester, _Dial(), connectMachine: false);
      expect(_text(tester, 'dial-plaque-title'), 'Machine offline');
      for (final key in ['dial-brew', 'home-tank', 'home-sleep', 'home-wake']) {
        expect(_key(key), findsNothing);
      }
    });

    testWidgets('steam that is switched off cannot be started', (tester) async {
      final dial = _Dial(groupHead: false);
      dial.workflow.updateWorkflow(
        steamSettings: dial.current.steamSettings.copyWith(
          targetTemperature: 0,
        ),
      );
      await _pump(tester, dial);
      expect(_text(tester, 'home-steam-detail'), 'Off');
      expect(_key('home-steam-start'), findsNothing);
      expect(_key('home-flush-start'), findsOneWidget);
    });
  });

  group('target yield safeguard', () {
    testWidgets('36 g is saved on mount and on every workflow change', (
      tester,
    ) async {
      final dial = _Dial();
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(targetDoseWeight: 17),
      );
      await _pump(tester, dial);
      expect(dial.current.context!.targetYield, 36);
      expect(dial.current.context!.targetDoseWeight, 17);

      final revision = dial.workflow.revision;
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(targetYield: 0),
      );
      expect(dial.current.context!.targetYield, 36);
      expect(dial.workflow.revision, revision + 2);

      dial.workflow.updateWorkflow(
        context: const WorkflowContext(targetYield: 42),
      );
      expect(dial.current.context!.targetYield, 42);
      expect(dial.workflow.revision, revision + 3);
    });

    for (final type in [BeverageType.cleaning, BeverageType.calibrate]) {
      testWidgets('${type.name} profiles are left alone', (tester) async {
        final dial = _Dial();
        dial.workflow.updateWorkflow(
          profile: _withBeverage(dial.current.profile, type),
          context: const WorkflowContext(),
        );
        final revision = dial.workflow.revision;
        await _pump(tester, dial);
        expect(dial.workflow.revision, revision);
        expect(dial.current.context!.targetYield, isNull);
      });
    }
  });

  testWidgets('touching the Dial counts as presence', (tester) async {
    final dial = _Dial();
    await _pump(tester, dial);
    expect(dial.presence.heartbeats, 0);
    await tester.tapAt(const Offset(270, 270));
    expect(dial.presence.heartbeats, 1);
    await _tap(tester, 'home-settings');
    expect(dial.presence.heartbeats, 2);
  });

  testWidgets('Stop records appStop for espresso only', (tester) async {
    final dial = _Dial();
    await _pump(tester, dial);
    await _emit(tester, dial, MachineState.espresso, MachineSubstate.pouring);
    await _tap(tester, 'dial-stop');
    expect(dial.de1.requested, [MachineState.idle]);
    expect(dial.de1.consumeStopIntent(), ShotDecisionReason.appStop);

    await _emit(tester, dial, MachineState.idle);
    await _emit(tester, dial, MachineState.steam, MachineSubstate.pouring);
    await _tap(tester, 'dial-stop');
    expect(dial.de1.requested, [MachineState.idle, MachineState.idle]);
    expect(dial.de1.consumeStopIntent(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the keyboard does not resize the Dial', (tester) async {
    await _pump(tester, _Dial());
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).resizeToAvoidBottomInset,
      isFalse,
    );
  });

  group('quick editors', () {
    testWidgets('steppers coalesce into one write and update Home', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-flush');
      for (var i = 0; i < 4; i++) {
        await _tap(tester, 'flush-time-plus');
      }
      expect(_text(tester, 'flush-time-value'), '14 s');
      expect(dial.de1.settingsWrites, isEmpty);

      await tester.pump(_committed);
      await tester.pump();
      expect(dial.de1.settingsWrites, hasLength(1));
      expect(dial.current.rinseData.duration, 14);
      await _tap(tester, 'editor-done');
      expect(_text(tester, 'home-flush-detail'), '14 s · 90°C');
    });

    testWidgets('a failed write rolls the editor back and says so', (
      tester,
    ) async {
      final dial = _Dial();
      dial.de1.failWrites = true;
      await _pump(tester, dial);
      await _tap(tester, 'home-hot-water');
      await _tap(tester, 'water-volume-plus');
      expect(_text(tester, 'water-volume-value'), '55 ml');
      await tester.pump(_committed);
      await tester.pump();
      expect(_text(tester, 'water-volume-value'), '50 ml');
      expect(dial.current.hotWaterData.volume, 50);
      expect(
        find.text('The machine did not save that. Try again.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('Done saves without waiting for the delay', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-hot-water');
      await _tap(tester, 'water-temperature-minus');
      await _tap(tester, 'editor-done');
      expect(dial.current.hotWaterData.targetTemperature, 74);
      expect(_text(tester, 'home-hot-water-detail'), '50 ml · 74°C');
    });

    testWidgets('an operation starting saves changes and takes over', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-steam');
      await _tap(tester, 'steam-time-plus');
      await _emit(tester, dial, MachineState.steam, MachineSubstate.pouring);
      expect(_key('live-brew-view'), findsOneWidget);
      expect(dial.current.steamSettings.duration, 55);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('steam switches off, remembers its temperature, and back on', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-steam');
      await _tap(tester, 'steam-temperature-plus');
      await _tap(tester, 'steam-enabled');
      expect(_key('steam-temperature-value'), findsNothing);
      await tester.pump(_committed);
      await tester.pump();
      expect(dial.current.steamSettings.targetTemperature, 0);
      await _tap(tester, 'steam-enabled');
      expect(_text(tester, 'steam-temperature-value'), '151°C');
      await tester.pump(_committed);
      expect(dial.current.steamSettings.targetTemperature, 151);
    });

    testWidgets('two-tap stop writes the purge mode and rolls back', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-steam');
      Switch toggle() => tester.widget<Switch>(
        find.descendant(
          of: _key('steam-two-tap'),
          matching: find.byType(Switch),
        ),
      );
      await _tap(tester, 'steam-two-tap');
      await tester.pump(_committed);
      expect(dial.de1.purgeModes, [1]);
      expect(toggle().value, isTrue);

      dial.de1.failWrites = true;
      await _tap(tester, 'steam-two-tap');
      expect(toggle().value, isFalse);
      await tester.pump(_committed);
      await tester.pump();
      expect(toggle().value, isTrue);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('two-tap stop is hidden when the machine cannot report it', (
      tester,
    ) async {
      final dial = _Dial();
      dial.machine.purgeModeFails = true;
      await _pump(tester, dial);
      await _tap(tester, 'home-steam');
      expect(_key('steam-two-tap'), findsNothing);
      expect(_key('steam-flow-value'), findsOneWidget);
    });

    testWidgets('holding a stepper repeats and stops at the limit', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      await _tap(tester, 'home-flush');
      final hold = await tester.startGesture(
        tester.getCenter(_key('flush-time-minus')),
      );
      await tester.pump(const Duration(milliseconds: 510));
      expect(_text(tester, 'flush-time-value'), '9 s');
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 125));
      }
      expect(_text(tester, 'flush-time-value'), '6 s');
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 125));
      }
      expect(_text(tester, 'flush-time-value'), '3 s');
      await hold.up();
      await tester.pump(const Duration(seconds: 1));
      expect(dial.current.rinseData.duration, 3);
    });
  });

  group('scale strip', () {
    testWidgets('is absent without a scale and leaves with it', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial, connectScale: true);
      dial.scale.emitWeight(18.24);
      await tester.pump();
      await tester.pump();
      expect(_text(tester, 'home-scale-weight-value'), '18.2 g');
      expect(_key('home-tare'), findsOneWidget);

      dial.scale.simulateDisconnect();
      await tester.pump();
      await tester.pump();
      expect(_key('home-tare'), findsNothing);
      expect(_key('home-scale-weight'), findsNothing);
    });

    testWidgets('Tare confirms once the scale reads zero', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial, connectScale: true);
      dial.scale.emitWeight(18.2);
      await tester.pump();
      await _tap(tester, 'home-tare');
      expect(dial.scaleDevice.tareCallCount, 1);
      expect(_key('home-tare-done'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(_key('home-tare-done'), findsNothing);
      expect(find.text('Tare'), findsOneWidget);
    });

    testWidgets('Tare reports a scale that never reaches zero', (tester) async {
      final dial = _Dial();
      dial.scaleDevice.afterTare = 18.2;
      await _pump(tester, dial, connectScale: true);
      dial.scale.emitWeight(18.2);
      await tester.pump();
      await _tap(tester, 'home-tare');
      expect(_key('home-tare-done'), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Scale did not zero. Try again.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the weight can become the dose and keeps the yield', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial, connectScale: true);
      dial.scale.emitWeight(3);
      await tester.pump();
      await _tap(tester, 'home-scale-weight');
      await tester.tap(_key('dose-use'), warnIfMissed: false);
      expect(dial.current.context!.targetDoseWeight, 18);

      dial.scale.emitWeight(19.46);
      await tester.pump();
      await tester.pump();
      expect(find.text('Use 19.5 g as dose'), findsOneWidget);
      await _tap(tester, 'dose-use');
      expect(dial.current.context!.targetDoseWeight, 19.5);
      expect(dial.current.context!.targetYield, 36);
      expect(_key('quick-editor-dose'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('tank', () {
    testWidgets('gauge warns near refill and opens the editor', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial);
      dial.machine.emitWaterLevels(
        De1WaterLevels(currentLevel: 38, refillLevel: 5),
      );
      await tester.pump();
      await tester.pump();
      expect(_key('home-tank-low'), findsNothing);

      await _tap(tester, 'home-tank');
      expect(_text(tester, 'tank-litres'), 'About 1.2 litres');
      expect(_text(tester, 'tank-refill-value'), '5 mm');
      await _tap(tester, 'tank-refill-plus');
      await _tap(tester, 'tank-refill-plus');
      await tester.pump(_committed);
      expect(dial.de1.refillLevels, [7]);
      expect(_text(tester, 'tank-refill-value'), '7 mm');

      dial.de1.failWrites = true;
      await _tap(tester, 'tank-refill-plus');
      await tester.pump(_committed);
      await tester.pump();
      expect(_text(tester, 'tank-refill-value'), '7 mm');
      await _tap(tester, 'editor-done');

      dial.machine.emitWaterLevels(
        De1WaterLevels(currentLevel: 9.5, refillLevel: 5),
      );
      await tester.pump();
      await tester.pump();
      expect(_key('home-tank-low'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    test('low means within 5 mm of the refill point', () {
      bool low(double level) =>
          isTankLow(De1WaterLevels(currentLevel: level, refillLevel: 5));
      expect(low(10), isTrue);
      expect(low(10.1), isFalse);
    });

    testWidgets('an empty tank replaces the start prompt', (tester) async {
      final dial = _Dial(groupHead: false);
      await _pump(tester, dial);
      await _emit(tester, dial, MachineState.needsWater);
      expect(_text(tester, 'dial-plaque-title'), 'Add water');
      expect(_text(tester, 'home-readiness'), 'Add water');
      expect(_key('dial-brew'), findsNothing);
    });
  });

  group('sleep, wake and warm-up', () {
    testWidgets('sleep and wake swap places with the machine state', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      expect(_key('home-wake'), findsNothing);
      await _tap(tester, 'home-sleep');
      expect(dial.de1.requested, [MachineState.sleeping]);

      await _emit(tester, dial, MachineState.sleeping);
      expect(_key('home-sleep'), findsNothing);
      await _tap(tester, 'home-wake');
      await _tap(tester, 'dial-wake');
      expect(dial.de1.requested, [
        MachineState.sleeping,
        MachineState.idle,
        MachineState.idle,
      ]);
    });

    testWidgets('neither is offered while the machine is busy', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial);
      dial.machine.emitWaterLevels(
        De1WaterLevels(currentLevel: 2, refillLevel: 5),
      );
      await _emit(tester, dial, MachineState.selfTest);
      expect(_key('home-sleep'), findsNothing);
      expect(_key('home-wake'), findsNothing);
      expect(_text(tester, 'dial-plaque-title'), 'Busy');
    });

    testWidgets('a sleeping machine with little water can still be woken', (
      tester,
    ) async {
      final dial = _Dial();
      await _pump(tester, dial);
      dial.machine.emitWaterLevels(
        De1WaterLevels(currentLevel: 2, refillLevel: 5),
      );
      await _emit(tester, dial, MachineState.sleeping);
      expect(_key('home-wake'), findsOneWidget);
    });

    testWidgets('warm-up shows current and target temperature', (tester) async {
      final dial = _Dial();
      await _pump(tester, dial);
      dial.machine.emitSnapshot(
        dial.machine.snapshotSubject.value.copyWith(
          state: const MachineStateSnapshot(
            state: MachineState.idle,
            substate: MachineSubstate.preparingForShot,
          ),
          groupTemperature: 71.2,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(_text(tester, 'home-readiness'), 'Warming 71 → 93°C');
      expect(_text(tester, 'dial-plaque-title'), 'Warming up');
      expect(_text(tester, 'dial-plaque-detail'), '71 of 93°C');
    });

    test('the profile temperature fills in for a missing target', () {
      final snapshot = TestDe1().snapshotSubject.value.copyWith(
        state: const MachineStateSnapshot(
          state: MachineState.heating,
          substate: MachineSubstate.idle,
        ),
        groupTemperature: 60,
        targetGroupTemperature: 0,
      );
      MachineReadiness resolve(double fallback) => MachineReadiness.resolve(
        machineName: 'DE1XL',
        snapshot: snapshot,
        fallbackTargetTemperature: fallback,
      );
      expect(resolve(88).label, 'Warming 60 → 88°C');
      expect(resolve(0).label, 'Warming · 60°C');
    });
  });

  testWidgets('every editor fits all finishes with 48 dp targets', (
    tester,
  ) async {
    final dial = _Dial(groupHead: false, name: 'Machine ${'X' * 112}');
    final longTitle = 'Unbroken${'X' * 112}';
    dial.workflow.updateWorkflow(
      profile: dial.current.profile.copyWith(title: longTitle),
    );
    await _pump(tester, dial, connectScale: true);
    dial.scale.emitWeight(-1234.5);
    dial.machine.emitWaterLevels(
      De1WaterLevels(currentLevel: 8, refillLevel: 5),
    );
    await tester.pump();
    await tester.pump();

    void check(String screen) {
      expect(tester.takeException(), isNull, reason: screen);
      expect(find.byType(BackdropFilter), findsNothing, reason: screen);
      final targets = find.byWidgetPredicate(
        (widget) =>
            (widget is InkWell && widget.onTap != null) || widget is Switch,
      );
      expect(targets, findsWidgets, reason: screen);
      for (final element in targets.evaluate()) {
        final size = (element.renderObject! as RenderBox).size;
        expect(
          size.shortestSide,
          greaterThanOrEqualTo(48),
          reason: '$screen: ${element.widget} is $size',
        );
      }
    }

    for (final finish in DialFinish.values) {
      await dial.settings.setDialThemeFinish(finish.wireName);
      await tester.pump();
      check('${finish.label} home');
      for (final (opener, editor) in [
        ('home-steam', QuickEditor.steam),
        ('home-hot-water', QuickEditor.hotWater),
        ('home-flush', QuickEditor.flush),
        ('home-tank', QuickEditor.tank),
        ('home-scale-weight', QuickEditor.dose),
      ]) {
        await _tap(tester, opener);
        expect(_key('quick-editor-${editor.name}'), findsOneWidget);
        check('${finish.label} ${editor.name}');
        await _tap(tester, 'editor-back');
      }
    }
    await dial.settings.setDialAutoDayNight(true);
    await tester.pump();
    check('auto day/night');
  });

  test('commit results expose their error', () {
    expect(const CommitResult.saved().isSaved, isTrue);
    expect(const CommitResult.failed('x').isSaved, isFalse);
  });
}
