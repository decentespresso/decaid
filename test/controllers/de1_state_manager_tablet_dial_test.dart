import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/de1_state_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';

import '../helpers/coffee_storage.dart';
import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/shot_event_storage.dart';
import '../helpers/test_de1.dart';
import '../helpers/test_scale.dart';
import '../helpers/test_scale_controller.dart';

class _De1Controller extends MockDe1Controller {
  final TestDe1 machine;

  _De1Controller(this.machine, {required super.controller});

  @override
  De1Interface connectedDe1() => machine;

  @override
  Future<T> runDeviceWrite<T>(
    Future<T> Function(De1Interface device) write, {
    De1ReplayPolicy replayPolicy = De1ReplayPolicy.never,
    bool firmwareDiagnostic = false,
  }) => write(machine);

  @override
  Future<void> requestMachineState(MachineState state) =>
      machine.requestState(state);
}

void main() {
  late TestDe1 machine;
  late TestScaleController scale;
  late WorkflowController workflow;
  late ShotEventStorage storage;
  late List<ShotDecision> decisions;
  late De1StateManager manager;
  late ConnectionManager connection;

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> pumpDial(
    WidgetTester tester, {
    FakeBeanStorage? beans,
    FakeGrinderStorage? grinders,
  }) async {
    tester.view.physicalSize = const Size(962, 601);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    machine = TestDe1(groupHeadControllerPresent: true);
    scale = TestScaleController(TestScale());
    workflow = WorkflowController()
      ..updateWorkflow(context: const WorkflowContext(targetDoseWeight: 18));
    storage = ShotEventStorage();
    decisions = [];
    final navigatorKey = GlobalKey<NavigatorState>();
    final devices = DeviceController([MockDeviceDiscoveryService()]);
    final de1 = _De1Controller(machine, controller: devices);
    final service = MockSettingsService();
    await service.updateGatewayMode(GatewayMode.tracking);
    final settings = SettingsController(service);
    await settings.loadSettings();
    connection = ConnectionManager(
      deviceScanner: devices,
      de1Controller: de1,
      scaleController: scale,
      settingsController: settings,
    );
    final persistence = PersistenceController(
      storageService: storage,
      grinderStorageService: grinders,
    );
    manager = De1StateManager(
      de1Controller: de1,
      scaleController: scale,
      workflowController: workflow,
      persistenceController: persistence,
      settingsController: settings,
      connectionManager: connection,
      navigatorKey: navigatorKey,
    );
    final events = de1.shotState.listen((event) {
      if (event.decision case final decision?) decisions.add(decision);
    });
    addTearDown(events.cancel);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        initialRoute: TabletShellView.routeName,
        onGenerateRoute: (route) => MaterialPageRoute<void>(
          settings: route,
          builder: (_) => TabletShellView(
            settingsController: settings,
            de1Controller: de1,
            scaleController: scale,
            workflowController: workflow,
            persistenceController: persistence,
            beanStorage: beans,
            grinderStorage: grinders,
            idleTimeout: null,
          ),
        ),
      ),
    );
    de1.de1Subject.add(machine);
    scale.emitWeight(0);
    await settle(tester);
  }

  Future<void> tearDownDial(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    manager.dispose();
    unawaited(connection.dispose());
    await tester.pump(const Duration(seconds: 30));
  }

  Future<void> startAtGroupHead(WidgetTester tester) async {
    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.preparingForShot,
    );
    await settle(tester);
    scale.emitWeight(0);
    await settle(tester);
    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.pouring,
    );
    await settle(tester);
    expect(find.byKey(const Key('live-brew-view')), findsOneWidget);
  }

  testWidgets('a group head shot with no stored yield stops at 36 g', (
    tester,
  ) async {
    await pumpDial(tester);
    expect(workflow.currentWorkflow.context?.targetYield, 36);

    await startAtGroupHead(tester);
    scale.emitWeight(20);
    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.pouring,
    );
    await settle(tester);
    expect(machine.requestedStates, isEmpty);

    scale.emitWeight(37);
    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.pouring,
    );
    await settle(tester);
    expect(machine.requestedStates, [MachineState.idle]);
    expect(
      decisions.map((decision) => decision.reason),
      contains(ShotDecisionReason.targetWeight),
    );
    await tearDownDial(tester);
  });

  testWidgets('Stop on the Dial stores the shot as appStop', (tester) async {
    await pumpDial(tester);
    await startAtGroupHead(tester);
    scale.emitWeight(12);
    await settle(tester);

    await tester.tap(find.byKey(const Key('dial-stop')));
    await tester.pump();
    expect(machine.requestedStates, [MachineState.idle]);
    for (var i = 0; i < 12 && storage.shots.isEmpty; i++) {
      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    }

    expect(storage.shots.values.single.stopReason, 'appStop');
    await tearDownDial(tester);
  });

  testWidgets('a backflush is never stored although the recipe is restored', (
    tester,
  ) async {
    await pumpDial(tester);
    final recipe = workflow.currentWorkflow.profile;
    await tester.tap(find.byKey(const Key('home-settings')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('maintenance-backflush')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('maintenance-start')));
    await settle(tester);
    await settle(tester);
    expect(
      workflow.currentWorkflow.profile.beverageType,
      BeverageType.cleaning,
    );

    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.preparingForShot,
    );
    await settle(tester);
    machine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.pouring,
    );
    await settle(tester);
    expect(find.byKey(const Key('maintenance-running')), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    }

    expect(workflow.currentWorkflow.profile, recipe);
    expect(storage.shots, isEmpty);
    await tearDownDial(tester);
  });

  testWidgets('a rating made while the shot is still settling is stored', (
    tester,
  ) async {
    await pumpDial(tester);
    await startAtGroupHead(tester);
    scale.emitWeight(12);
    await settle(tester);
    await tester.tap(find.byKey(const Key('dial-stop')));
    await tester.pump();
    machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
    await settle(tester);
    expect(storage.shots, isEmpty);
    await tester.tap(find.byKey(const Key('review-rate-8')));
    await tester.pump();

    for (var i = 0; i < 12 && storage.shots.isEmpty; i++) {
      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    }
    await settle(tester);

    final stored = storage.shots.values.single;
    expect(stored.annotations?.enjoyment, 8);
    expect(stored.measurements, isNotEmpty);
    await tearDownDial(tester);
  });

  testWidgets('a picked batch and grinder are recorded on the next shot', (
    tester,
  ) async {
    final beans = FakeBeanStorage()
      ..seed(testBean('bean'), [testBatch('batch', beanId: 'bean')]);
    final grinder = Grinder.create(model: 'Niche Zero', burrs: '63 mm');
    await pumpDial(
      tester,
      beans: beans,
      grinders: FakeGrinderStorage([grinder]),
    );
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
      await tester.pump();
    }

    await tap('home-recipe');
    await tap('recipes-coffee');
    await tap('coffee-batch-batch');
    await tap('recipes-grinder');
    await tap('grinder-${grinder.id}');
    await tap('recipes-grind-plus');
    await tap('recipes-apply');

    await startAtGroupHead(tester);
    scale.emitWeight(12);
    await settle(tester);
    await tap('dial-stop');
    for (var i = 0; i < 12 && storage.shots.isEmpty; i++) {
      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    }

    final context = storage.shots.values.single.workflow.context!;
    expect(context.beanBatchId, 'batch');
    expect(context.coffeeName, 'Monarch');
    expect(context.coffeeRoaster, 'Onyx');
    expect(context.grinderId, grinder.id);
    expect(context.grinderModel, 'Niche Zero');
    expect(context.grinderBurrs, '63 mm');
    expect(context.grinderSetting, '0.1');
    await tearDownDial(tester);
  });
}
