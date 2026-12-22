import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';

import 'coffee_storage.dart';
import 'mock_de1_controller.dart';
import 'mock_settings_service.dart';
import 'shot_event_storage.dart';
import 'test_de1.dart';
import 'test_scale.dart';
import 'test_scale_controller.dart';

class DialShotStorage extends ShotEventStorage {
  final deleted = <String>[];
  final searches = <String?>[];
  final gates = <String, Completer<void>>{};
  bool failDeletes = false;

  @override
  Future<List<domain.ShotRecord>> getShotsPaginated({
    int limit = 20,
    int offset = 0,
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
    bool ascending = false,
  }) async {
    searches.add(search);
    await gates[search]?.future;
    bool matches(domain.ShotRecord shot) {
      final context = shot.workflow.context;
      final title = shot.workflow.profile.title;
      final notes = shot.annotations?.espressoNotes ?? '';
      return (search == null ||
              '$title $notes'.toLowerCase().contains(search.toLowerCase())) &&
          (profileTitle == null || title == profileTitle) &&
          (beanBatchId == null || context?.beanBatchId == beanBatchId) &&
          (coffeeName == null || context?.coffeeName == coffeeName) &&
          (coffeeRoaster == null || context?.coffeeRoaster == coffeeRoaster) &&
          (minEnjoyment == null ||
              (shot.annotations?.enjoyment ?? -1) >= minEnjoyment);
    }

    return shots.values
        .where(matches)
        .skip(offset)
        .take(limit)
        .map((shot) => shot.copyWith(measurements: const []))
        .toList();
  }

  @override
  Future<domain.ShotRecord?> getLatestShotMeta() async =>
      shots.values.lastOrNull;

  @override
  Future<void> deleteShot(String id) async {
    if (failDeletes) throw StateError('delete failed');
    shots.remove(id);
    deleted.add(id);
  }
}

class DialTestDe1 extends TestDe1 {
  final profiles = <Profile>[];
  final refillLevels = <int>[];
  bool failProfiles = false;

  DialTestDe1({super.groupHeadControllerPresent, super.name});

  @override
  Future<void> setProfile(Profile profile) async {
    if (failProfiles) throw StateError('profile rejected');
    profiles.add(profile);
  }

  @override
  Future<void> setRefillLevel(int newRefillLevel) async =>
      refillLevels.add(newRefillLevel);
}

class DialDe1Controller extends MockDe1Controller {
  De1Interface? connected;
  final List<MachineState> requested = [];
  final List<int> steamExtensions = [];
  bool failExtension = false;

  DialDe1Controller() : super(controller: DeviceController([]));

  @override
  De1Interface? get connectedDe1OrNull => connected;

  @override
  Future<void> requestMachineState(MachineState state) async =>
      requested.add(state);

  @override
  De1Interface connectedDe1() => connected ?? super.connectedDe1();

  @override
  Future<T> runDeviceWrite<T>(
    Future<T> Function(De1Interface device) write, {
    De1ReplayPolicy replayPolicy = De1ReplayPolicy.never,
    bool firmwareDiagnostic = false,
  }) => write(connectedDe1());

  @override
  Future<bool> requestMachineStateIf(
    MachineState state,
    bool Function() stillApplicable,
  ) async {
    if (!stillApplicable()) return false;
    requested.add(state);
    return true;
  }

  @override
  Future<void> updateWorkflowSettings(
    Workflow previous,
    Workflow updated,
  ) async {}

  @override
  Future<int> extendSteamDuration(int seconds) async {
    if (failExtension) throw StateError('write failed');
    steamExtensions.add(seconds);
    return 60;
  }
}

class DialHarness {
  final settings = SettingsController(MockSettingsService());
  final de1 = DialDe1Controller();
  final scale = TestScaleController(TestScale());
  final workflow = WorkflowController();
  final storage = DialShotStorage();
  final FakeBeanStorage? beans;
  final FakeGrinderStorage? grinders;
  late final persistence = PersistenceController(storageService: storage);
  final DialTestDe1 machine;
  final BatteryController? battery;
  final PresenceController? presence;
  final PluginLoaderService? plugins;
  final openedRoutes = <String?>[];
  DateTime now = DateTime(2026, 12, 21, 7, 42);

  DialHarness({
    String machineName = 'DE1XL',
    bool groupHeadController = true,
    this.battery,
    this.presence,
    this.plugins,
    this.beans,
    this.grinders,
  }) : machine = DialTestDe1(
         groupHeadControllerPresent: groupHeadController,
         name: machineName,
       );

  Workflow get current => workflow.currentWorkflow;

  Future<void> pump(
    WidgetTester tester, {
    bool connectScale = false,
    Duration? idleTimeout,
  }) async {
    tester.view.physicalSize = const Size(962, 601);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (!connectScale) scale.simulateDisconnect();
    await tester.pumpWidget(
      MaterialApp(
        onGenerateRoute: (route) {
          openedRoutes.add(route.name);
          return MaterialPageRoute<void>(builder: (_) => const Scaffold());
        },
        home: TabletShellView(
          settingsController: settings,
          de1Controller: de1,
          scaleController: scale,
          workflowController: workflow,
          shotStorage: storage,
          persistenceController: persistence,
          batteryController: battery,
          presenceController: presence,
          pluginLoaderService: plugins,
          beanStorage: beans,
          grinderStorage: grinders,
          clock: () => now,
          idleTimeout: idleTimeout,
        ),
      ),
    );
    de1.connected = machine;
    de1.de1Subject.add(machine);
    if (connectScale) scale.emitWeight(0);
    await settle(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  Future<void> advance(WidgetTester tester, Duration duration) async {
    now = now.add(duration);
    await tester.pump(duration);
  }

  Future<void> emit(
    WidgetTester tester,
    MachineState state,
    MachineSubstate substate, {
    double pressure = 0,
    double flow = 0,
    double targetPressure = 0,
    double targetFlow = 0,
  }) async {
    machine.emitSnapshot(
      machine.snapshotSubject.value.copyWith(
        state: MachineStateSnapshot(state: state, substate: substate),
        pressure: pressure,
        flow: flow,
        targetPressure: targetPressure,
        targetFlow: targetFlow,
        steamTemperature: 148,
      ),
    );
    await settle(tester);
  }

  void publishShot(
    String shotId, {
    ShotState state = ShotState.pouring,
    bool scaleLost = false,
    ShotDecision? decision,
  }) => de1.publishShotEvent(
    ShotStateEvent(
      event: decision == null ? 'state' : 'decision',
      timestamp: now,
      state: state,
      shotId: shotId,
      scaleLost: scaleLost,
      decision: decision,
    ),
  );

  Future<void> finishShot(WidgetTester tester, String shotId) async {
    await emit(tester, MachineState.espresso, MachineSubstate.pouring);
    publishShot(shotId);
    await settle(tester);
    await emit(tester, MachineState.idle, MachineSubstate.idle);
  }

  domain.ShotRecord shot(
    String id, {
    ShotAnnotations? annotations,
    Workflow? workflow,
    bool withScale = true,
    int heatingSamples = 10,
    DateTime? at,
  }) => domain.ShotRecord(
    id: id,
    timestamp: at ?? now,
    measurements: sampleShot(
      withScale: withScale,
      heatingSamples: heatingSamples,
    ),
    workflow: workflow ?? current,
    annotations: annotations,
  );
}

List<ShotSnapshot> sampleShot({
  int count = 120,
  bool withScale = true,
  int heatingSamples = 10,
}) {
  final start = DateTime(2026, 12, 21, 7, 12);
  return [
    for (var i = 0; i < count; i++)
      ShotSnapshot(
        machine: MachineSnapshot(
          timestamp: start.add(Duration(milliseconds: 250 * i)),
          state: MachineStateSnapshot(
            state: MachineState.espresso,
            substate: i < heatingSamples
                ? MachineSubstate.preparingForShot
                : i < 40
                ? MachineSubstate.preinfusion
                : MachineSubstate.pouring,
          ),
          flow: i < 40 ? 4.0 : 2.0 + i / 200,
          pressure: i < 40 ? i / 10 : 9 - i / 60,
          targetFlow: i < 40 ? 4 : 0,
          targetPressure: i < 40 ? 0 : 9,
          mixTemperature: 92,
          groupTemperature: 92 + (i % 8) / 8,
          targetMixTemperature: 93,
          targetGroupTemperature: 93,
          profileFrame: 0,
          steamTemperature: 140,
        ),
        scale: withScale
            ? WeightSnapshot(
                timestamp: start.add(Duration(milliseconds: 250 * i)),
                weight: i < 40 ? 0.0 : (i - 40) * 0.45,
                weightFlow: 1.8,
              )
            : null,
      ),
  ];
}

Finder dialKey(String key) => find.byKey(Key(key));

String dialText(WidgetTester tester, String key) =>
    tester.widget<Text>(dialKey(key)).data!;

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(dialKey(key));
  await tester.pump();
  await tester.pump();
}

void expectTouchTargets(WidgetTester tester, String screen) {
  final targets = find.byWidgetPredicate(
    (widget) => widget is InkWell && widget.onTap != null,
  );
  expect(targets, findsWidgets, reason: screen);
  for (final element in targets.evaluate()) {
    final size = (element.renderObject! as RenderBox).size;
    expect(
      size.shortestSide,
      greaterThanOrEqualTo(48),
      reason: '$screen: ${element.widget.key} is $size',
    );
  }
}
