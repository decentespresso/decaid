import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/de1_state_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/realtime_shot_feature/realtime_shot_feature.dart';
import 'package:reaprime/src/realtime_steam_feature/realtime_steam_feature.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';
import 'package:rxdart/rxdart.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/shot_event_storage.dart';
import '../helpers/test_de1.dart';

class _TestDe1Controller extends De1Controller {
  final BehaviorSubject<De1Interface?> de1Subject = BehaviorSubject.seeded(
    null,
  );
  De1Interface? current;

  _TestDe1Controller({required super.controller});

  @override
  Stream<De1Interface?> get de1 => de1Subject.stream;

  @override
  De1Interface connectedDe1() {
    final de1 = current;
    if (de1 == null) throw 'no de1 connected';
    return de1;
  }

  void connect(De1Interface de1) {
    current = de1;
    de1Subject.add(de1);
  }
}

class _PushRecorder extends NavigatorObserver {
  final List<String?> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route.settings.name);
  }
}

void main() {
  late TestDe1 machine;
  late GlobalKey<NavigatorState> navigatorKey;
  late _PushRecorder recorder;
  late List<ShotStateEvent> events;
  late De1StateManager manager;
  late StreamSubscription<ShotStateEvent> eventsSub;

  setUp(() async {
    machine = TestDe1();
    navigatorKey = GlobalKey<NavigatorState>();
    recorder = _PushRecorder();
    events = [];
    final deviceController = DeviceController([MockDeviceDiscoveryService()]);
    await deviceController.initialize();
    final de1Controller = _TestDe1Controller(controller: deviceController);
    final scaleController = ScaleController();
    final settingsService = MockSettingsService();
    await settingsService.updateGatewayMode(GatewayMode.disabled);
    final settingsController = SettingsController(settingsService);
    await settingsController.loadSettings();
    manager = De1StateManager(
      de1Controller: de1Controller,
      scaleController: scaleController,
      workflowController: WorkflowController(),
      persistenceController: PersistenceController(
        storageService: ShotEventStorage(),
      ),
      settingsController: settingsController,
      connectionManager: ConnectionManager(
        deviceScanner: deviceController,
        de1Controller: de1Controller,
        scaleController: scaleController,
        settingsController: settingsController,
      ),
      navigatorKey: navigatorKey,
    );
    eventsSub = de1Controller.shotState.listen(events.add);
    de1Controller.connect(machine);
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
    await Future<void>.delayed(Duration.zero);
    await eventsSub.cancel();
    manager.dispose();
    await machine.dispose();
  });

  List<ShotState?> shotStates() =>
      events.where((e) => e.event == 'state').map((e) => e.state).toList();

  Future<void> showRoute(WidgetTester tester, String routeName) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [recorder],
        initialRoute: routeName,
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    recorder.pushed.clear();
  }

  Future<void> emit(
    WidgetTester tester,
    MachineState state,
    MachineSubstate substate,
  ) async {
    machine.emitStateAndSubstate(state, substate);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  testWidgets(
    'tablet shell: espresso starts the shot sequencer without pushing the '
    'realtime shot page, even in disabled gateway mode',
    (tester) async {
      await showRoute(tester, TabletShellView.routeName);
      await emit(
        tester,
        MachineState.espresso,
        MachineSubstate.preparingForShot,
      );

      expect(shotStates(), contains(ShotState.preheating));
      expect(recorder.pushed, isNot(contains(RealtimeShotFeature.routeName)));
    },
  );

  testWidgets('tablet shell: steam does not push the realtime steam page', (
    tester,
  ) async {
    await showRoute(tester, TabletShellView.routeName);
    await emit(tester, MachineState.steam, MachineSubstate.pouring);

    expect(recorder.pushed, isNot(contains(RealtimeSteamFeature.routeName)));
  });

  testWidgets(
    'control: the launcher route still pushes the realtime shot page',
    (tester) async {
      await showRoute(tester, LauncherView.routeName);
      await emit(
        tester,
        MachineState.espresso,
        MachineSubstate.preparingForShot,
      );

      expect(shotStates(), contains(ShotState.preheating));
      expect(recorder.pushed, contains(RealtimeShotFeature.routeName));
    },
  );
}
