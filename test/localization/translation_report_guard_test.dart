import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/debug_feature/debug_item_details_view.dart';
import 'package:reaprime/src/debug_feature/debug_item_list_view.dart';
import 'package:reaprime/src/feedback_feature/translation_report_dialog.dart';
import 'package:reaprime/src/feedback_feature/translation_report_guard.dart';
import 'package:reaprime/src/feedback_feature/translation_report_overlay.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/realtime_shot_feature/realtime_shot_feature.dart';
import 'package:reaprime/src/realtime_steam_feature/realtime_steam_feature.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/feedback_service.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/test_de1.dart';

class _Account extends Fake implements DecentAccountService {
  @override
  Future<DecentAccountStatus> verifyStoredCredentialsStatus() async =>
      DecentAccountStatus.authenticated;

  @override
  Future<bool> hasLinkedAccount() async => false;
}

class _Texts extends PlatformAssetBundle {
  Completer<void>? gate;

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    await gate?.future;
    return jsonEncode({'activeSkin': 'Active Skin'});
  }
}

class _RecordingDe1 extends TestDe1 {
  final states = <MachineState>[];

  @override
  Future<void> requestState(MachineState newState) async =>
      states.add(newState);
}

void main() {
  final flag = find.byIcon(Icons.flag_outlined);
  final dialog = find.byType(TranslationReportDialog);
  final navigatorKey = GlobalKey<NavigatorState>();
  late BehaviorSubject<De1Interface?> machines;
  late _RecordingDe1 machine;
  late TranslationReportGuard guard;
  late List<http.Request> requests;
  late int stops;
  late _Texts texts;

  setUp(() {
    machine = _RecordingDe1();
    machines = BehaviorSubject.seeded(machine);
    requests = [];
    stops = 0;
    texts = _Texts();
  });

  tearDown(() {
    guard.dispose();
    unawaited(machines.close());
  });

  Future<bool> report(String text) => showTranslationReportDialog(
    navigatorKey.currentContext!,
    shownText: text,
    allowed: guard.allowed,
    service: FeedbackService(
      githubToken: 'token',
      currentSerialNumbers: () => const [],
      accountService: _Account(),
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({'number': 7, 'html_url': 'https://example.com/7'}),
          201,
        );
      }),
    ),
  );

  Widget page(String stopLabel) => Scaffold(
    body: Column(
      children: [
        const SizedBox(height: 120),
        const Text('Active Skin'),
        const Text('user@example.com'),
        TextButton(onPressed: () => stops++, child: Text(stopLabel)),
      ],
    ),
  );

  Future<void> pumpApp(
    WidgetTester tester, {
    Widget? home,
    WidgetBuilder? controlPage,
  }) async {
    guard = TranslationReportGuard(machines);
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: texts,
        child: ShadApp(
          navigatorKey: navigatorKey,
          navigatorObservers: [guard],
          builder: (context, child) => ValueListenableBuilder(
            valueListenable: guard.allowed,
            child: child,
            builder: (_, allowed, child) => TranslationReportOverlay(
              enabled: allowed,
              onTextPicked: report,
              child: child!,
            ),
          ),
          home: home ?? page('Cancel'),
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: controlPage ?? (_) => page('Stop'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> pick(WidgetTester tester, String text) async {
    await tester.tap(flag);
    await tester.pump();
    await tester.tapAt(tester.getCenter(find.text(text)));
    await tester.pumpAndSettle();
  }

  void start([MachineState state = MachineState.espresso]) =>
      machine.emitStateAndSubstate(state, MachineSubstate.pouring);

  for (final route in [
    SkinView.routeName,
    RealtimeShotFeature.routeName,
    RealtimeSteamFeature.routeName,
    De1DebugView.routeName,
  ]) {
    testWidgets('the first Stop tap on $route works after arming', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(flag);
      await tester.pump();
      expect(find.text('Tap the text that is wrong'), findsOneWidget);

      unawaited(navigatorKey.currentState!.pushNamed(route));
      await tester.pumpAndSettle();
      expect(flag, findsNothing);
      expect(find.text('Tap the text that is wrong'), findsNothing);
      await tester.tap(find.text('Stop'));
      expect(stops, 1);

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(flag, findsOneWidget);
      expect(find.text('Tap the text that is wrong'), findsNothing);
    });
  }

  testWidgets('a dialog above a control page stays excluded', (tester) async {
    await pumpApp(tester);
    unawaited(navigatorKey.currentState!.pushNamed(SkinView.routeName));
    await tester.pumpAndSettle();
    unawaited(
      showDialog<void>(
        context: navigatorKey.currentContext!,
        builder: (_) => const AlertDialog(title: Text('Leave?')),
      ),
    );
    await tester.pumpAndSettle();
    expect(flag, findsNothing);
  });

  testWidgets('replaced and removed control pages are tracked', (tester) async {
    await pumpApp(tester);
    final navigator = navigatorKey.currentState!;
    unawaited(navigator.pushReplacementNamed(SkinView.routeName));
    await tester.pumpAndSettle();
    expect(flag, findsNothing);
    unawaited(navigator.pushNamedAndRemoveUntil('/home', (_) => false));
    await tester.pumpAndSettle();
    expect(flag, findsOneWidget);
  });

  testWidgets('an external start disarms so the first tap works', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(flag);
    await tester.pump();
    start();
    await tester.pump();
    await tester.pump();
    expect(flag, findsNothing);
    await tester.tap(find.text('Cancel'));
    expect(stops, 1);
  });

  for (final state in [
    MachineState.steam,
    MachineState.hotWater,
    MachineState.flush,
    MachineState.busy,
    MachineState.error,
  ]) {
    testWidgets('an open report closes when the machine enters $state', (
      tester,
    ) async {
      await pumpApp(tester);
      await pick(tester, 'Active Skin');
      expect(dialog, findsOneWidget);
      start(state);
      await tester.pump();
      await tester.pump();
      expect(dialog, findsNothing);
      await tester.tap(find.text('Cancel'));
      expect(stops, 1);
      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(flag, findsOneWidget);
    });
  }

  testWidgets('an open report closes when a control page opens', (
    tester,
  ) async {
    await pumpApp(tester);
    await pick(tester, 'Active Skin');
    expect(dialog, findsOneWidget);
    unawaited(navigatorKey.currentState!.pushNamed(SkinView.routeName));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Stop'));
    expect(stops, 1);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('a report still loading never opens after a start', (
    tester,
  ) async {
    await pumpApp(tester);
    texts.gate = Completer();
    await pick(tester, 'Active Skin');
    start();
    await tester.pump();
    machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
    await tester.pump();
    texts.gate!.complete();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('a start before the first dialog frame closes the report', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(await report('Active Skin'), isTrue);
    expect(navigatorKey.currentState!.canPop(), isTrue);
    expect(guard.allowed.value, isTrue);
    start(MachineState.steam);
    await tester.idle();
    expect(guard.allowed.value, isFalse);
    expect(dialog, findsNothing);

    await tester.pump();
    await tester.pump();
    expect(dialog, findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    await tester.tap(find.text('Cancel'));
    expect(stops, 1);
  });

  testWidgets('a machine with no known state is unsafe, none is safe', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(flag, findsOneWidget);
    machine.snapshotSubject.addError(StateError('lost'));
    await tester.pump();
    await tester.pump();
    expect(flag, findsNothing);
    machines.add(null);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(flag, findsOneWidget);
  });

  testWidgets('an email never reaches a public issue', (tester) async {
    await pumpApp(tester);
    await pick(tester, 'user@example.com');
    expect(dialog, findsNothing);
    expect(find.textContaining("can't be reported"), findsOneWidget);
    expect(requests, isEmpty);

    await pick(tester, 'Active Skin');
    await tester.enterText(find.byType(EditableText), 'Current Skin');
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    final issue = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(issue['title'], contains('Active Skin'));
    expect(issue['body'], contains('- Suggested: Current Skin'));
    expect('${issue['title']}${issue['body']}', isNot(contains('@example')));
  });

  group('with a controller', () {
    late DeviceController devices;
    late De1Controller controller;

    setUp(() async {
      final discovery = MockDeviceDiscoveryService();
      devices = DeviceController([discovery]);
      await devices.initialize();
      discovery.addDevice(machine);
      controller = De1Controller(controller: devices);
      await controller.connectToDe1(machine);
      machine.emitShotSettings(
        De1ShotSettings(
          steamSetting: 0,
          targetSteamTemp: 150,
          targetSteamDuration: 60,
          targetHotWaterTemp: 75,
          targetHotWaterVolume: 50,
          targetHotWaterDuration: 30,
          targetShotVolume: 36,
          groupTemp: 94,
        ),
      );
      await controller.initSettled.firstWhere((value) => value != null);
    });

    tearDown(() => controller.dispose());

    testWidgets('one tap stops steam on the native page', (tester) async {
      tester.view.physicalSize = const Size(1920, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpApp(
        tester,
        controlPage: (_) => RealtimeSteamFeature(
          de1Controller: controller,
          initialSteamSettings: SteamSettings(
            targetTemperature: 150,
            duration: 60,
            flow: 1,
          ),
          gatewayMode: GatewayMode.disabled,
        ),
      );
      await tester.tap(flag);
      await tester.pump();
      unawaited(
        navigatorKey.currentState!.pushNamed(RealtimeSteamFeature.routeName),
      );
      start(MachineState.steam);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      machine.states.clear();
      await tester.tap(find.textContaining('Stop').first);
      await tester.pump();
      expect(machine.states, [MachineState.idle]);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the debug page opened from the device list is excluded', (
      tester,
    ) async {
      await pumpApp(
        tester,
        home: DebugItemListView(controller: devices, de1Controller: controller),
      );
      expect(flag, findsOneWidget);
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(De1DebugView), findsOneWidget);
      expect(flag, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
