import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/device_discovery_feature/scan_flow_view.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/steps/scan_step.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_connection_manager.dart';
import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';
import 'onboarding_progress_store_support.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

class _GatedProgressStore extends InMemoryOnboardingProgressStore {
  Completer<void>? _gate;
  bool _failAfterGate = false;

  void holdNextWrite({bool thenFail = false}) {
    _gate = Completer<void>();
    _failAfterGate = thenFail;
  }

  void releaseWrite() {
    final gate = _gate;
    _gate = null;
    gate?.complete();
  }

  @override
  Future<void> save(OnboardingProgressRecord record) async {
    saves++;
    final gate = _gate;
    if (gate != null) {
      await gate.future;
      if (_failAfterGate) {
        failedSaves++;
        throw StateError('simulated delayed progress write failure');
      }
      this.record = record;
      return;
    }
    if (failWrites) {
      failedSaves++;
      throw StateError('simulated progress write failure');
    }
    this.record = record;
  }
}

class _TrackingDeviceController extends DeviceController {
  int stopScanCalls = 0;

  _TrackingDeviceController(super.services);

  @override
  void stopScan() {
    stopScanCalls++;
    super.stopScan();
  }
}

class _Harness {
  _Harness({
    required this.controller,
    required this.connectionManager,
    required this.device,
    required this.store,
    required this.skipIntents,
    required this.completions,
    required this.cancelsAtSkip,
    required this.stopsAtSkip,
    required this.host,
  });

  final OnboardingController controller;
  final MockConnectionManager connectionManager;
  final _TrackingDeviceController device;
  final InMemoryOnboardingProgressStore store;
  final List<int> skipIntents;
  final List<int> completions;
  final List<int> cancelsAtSkip;
  final List<int> stopsAtSkip;
  final Widget Function() host;
}

Widget _onboardingHost(
  OnboardingController controller, {
  GlobalKey<NavigatorState>? navigator,
}) {
  if (navigator == null) {
    return ShadApp(home: OnboardingView(controller: controller));
  }
  return ShadApp(
    navigatorKey: navigator,
    routes: {'/launcher': (_) => const Scaffold(body: Text('launcher'))},
    home: OnboardingView(
      controller: controller,
      onComplete: () {
        navigator.currentState!.pushNamedAndRemoveUntil(
          '/launcher',
          (_) => false,
        );
      },
    ),
  );
}

void main() {
  late MockConnectionManager connectionManager;
  late MockBleDiscoveryService ble;
  late ScanStateGuardian guardian;
  late SettingsController settings;
  late MockDeviceScanner scanner;
  late _TrackingDeviceController deviceController;
  late InMemoryOnboardingProgressStore store;

  setUp(() async {
    final service = MockSettingsService();
    await service.setOnboardingCompleted(false);
    settings = SettingsController(service);
    await settings.loadSettings();
    scanner = MockDeviceScanner();
    deviceController = _TrackingDeviceController([]);
    connectionManager = MockConnectionManager(
      deviceScanner: scanner,
      de1Controller: MockDe1Controller(controller: DeviceController([])),
      scaleController: MockScaleController(),
      settingsController: settings,
    );
    ble = MockBleDiscoveryService();
    guardian = ScanStateGuardian(bleService: ble);
    store = InMemoryOnboardingProgressStore();
  });

  tearDown(() {
    connectionManager.dispose();
    deviceController.dispose();
    guardian.dispose();
    ble.dispose();
    scanner.dispose();
  });

  Future<_Harness> pumpScanStage(
    WidgetTester tester, {
    Future<void> Function()? completeHandler,
    InMemoryOnboardingProgressStore? progressStore,
    OnboardingStepNavigation priorNavigation =
        OnboardingStepNavigation.revisitSafe,
    GlobalKey<NavigatorState>? navigator,
  }) async {
    final activeStore = progressStore ?? store;
    final skipIntents = <int>[];
    final completions = <int>[];
    final cancelsAtSkip = <int>[];
    final stopsAtSkip = <int>[];
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          navigation: priorNavigation,
          builder: (_) => const Text('welcome step'),
        ),
        createScanStep(
          connectionManager: connectionManager,
          deviceController: deviceController,
          settingsController: settings,
          scanStateGuardian: guardian,
          onSkipToDashboard: () {
            skipIntents.add(skipIntents.length + 1);
            cancelsAtSkip.add(connectionManager.cancelActiveScanCallCount);
            stopsAtSkip.add(deviceController.stopScanCalls);
          },
        ).copyWith(
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
          isRequired: false,
        ),
      ],
      progressStore: activeStore,
      onCompleteHandler:
          completeHandler ??
          () async {
            completions.add(completions.length + 1);
          },
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    Widget host() => _onboardingHost(controller, navigator: navigator);
    await tester.pumpWidget(host());
    await tester.pump();
    controller.advance();
    await controller.whenIdle;
    await _settle(tester);
    expect(controller.currentStepId, 'scan');
    expect(find.byType(ScanFlowView), findsOneWidget);
    return _Harness(
      controller: controller,
      connectionManager: connectionManager,
      device: deviceController,
      store: activeStore,
      skipIntents: skipIntents,
      completions: completions,
      cancelsAtSkip: cancelsAtSkip,
      stopsAtSkip: stopsAtSkip,
      host: host,
    );
  }

  testWidgets('one system Back returns to the previous safe step and never '
      'runs the scan exit', (tester) async {
    final gated = _GatedProgressStore();
    final harness = await pumpScanStage(tester, progressStore: gated);
    expect(harness.controller.currentStepId, 'scan');
    expect(
      harness.controller.canGoBack,
      isTrue,
      reason: 'the welcome stage is a visited revisit-safe step',
    );
    expect(gated.record!.currentStepId, 'scan');

    gated.holdNextWrite();
    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(
      harness.controller.currentStepId,
      'scan',
      reason: 'the wizard Back owns the event while its write is pending',
    );
    expect(find.byType(ScanFlowView), findsOneWidget);
    expect(
      gated.record!.currentStepId,
      'scan',
      reason: 'an unsettled back leaves the persisted scan position alone',
    );
    expect(gated.record!.flowCompleted, isFalse);
    expect(
      harness.connectionManager.cancelActiveScanCallCount,
      0,
      reason: 'the pending back must not cancel the scan',
    );
    expect(harness.device.stopScanCalls, 0);
    expect(harness.skipIntents, isEmpty);
    expect(harness.completions, isEmpty);
    expect(harness.controller.isCompleted, isFalse);

    gated.releaseWrite();
    await _settle(tester);

    expect(harness.controller.currentStepId, 'welcome');
    expect(find.byType(ScanFlowView), findsNothing);
    expect(
      gated.record!.currentStepId,
      'welcome',
      reason: 'the accepted back is persisted before it is published',
    );
    expect(
      harness.connectionManager.cancelActiveScanCallCount,
      1,
      reason: 'the unfinished scan is cancelled exactly once by disposal',
    );
    expect(harness.device.stopScanCalls, 1);
    expect(gated.record!.flowCompleted, isFalse);
    expect(gated.record!.skippedStepIds, isEmpty);
    expect(gated.record!.completedStepIds, isNot(contains('scan')));
    expect(harness.skipIntents, isEmpty);
    expect(harness.completions, isEmpty);
    expect(harness.controller.isCompleted, isFalse);

    harness.connectionManager.emitStatus(
      const ConnectionStatus(phase: ConnectionPhase.ready),
    );
    await _settle(tester);

    expect(
      harness.controller.currentStepId,
      'welcome',
      reason: 'a late ready cannot navigate after the back',
    );
    expect(harness.completions, isEmpty);
    expect(harness.connectionManager.cancelActiveScanCallCount, 1);
  });

  testWidgets('without a previous safe step system Back keeps the original '
      'scan exit', (tester) async {
    final harness = await pumpScanStage(
      tester,
      priorNavigation: OnboardingStepNavigation.sideEffectOnly,
    );
    expect(
      harness.controller.canGoBack,
      isFalse,
      reason: 'a side-effect-only predecessor is never a back target',
    );

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(harness.cancelsAtSkip, [
      1,
    ], reason: 'the scan is cancelled before the exit callback runs');
    expect(harness.stopsAtSkip, [1]);
    expect(harness.skipIntents, hasLength(1));
    expect(harness.completions, hasLength(1));
    expect(harness.controller.isCompleted, isTrue);
    expect(harness.controller.currentStepId, 'scan');
    expect(harness.store.record!.currentStepId, 'scan');
    expect(harness.store.record!.flowCompleted, isTrue);
    expect(harness.store.record!.skippedStepIds, contains('scan'));
    expect(
      harness.store.record!.completedStepIds,
      isNot(contains('scan')),
      reason: 'skipping device setup is not completing it',
    );
    expect(harness.connectionManager.cancelActiveScanCallCount, 1);
    expect(deviceController.stopScanCalls, 1);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(
      harness.completions,
      hasLength(1),
      reason: 'the terminal skip completes exactly once',
    );
    expect(harness.skipIntents, hasLength(1));
    expect(harness.connectionManager.cancelActiveScanCallCount, 1);
  });

  testWidgets('the skip control records a skip, not a completion', (
    tester,
  ) async {
    final harness = await pumpScanStage(tester);
    expect(
      harness.controller.canGoBack,
      isTrue,
      reason: 'an earlier safe step must not change the explicit skip',
    );

    await tester.tap(find.text(ScanStepView.skipExitLabel));
    await _settle(tester);

    expect(harness.skipIntents, hasLength(1));
    expect(harness.completions, hasLength(1));
    expect(harness.store.record!.skippedStepIds, contains('scan'));
    expect(harness.store.record!.completedStepIds, isNot(contains('scan')));
    expect(harness.controller.completedStepIds, isNot(contains('scan')));
    expect(
      harness.connectionManager.selectMachineCallCount,
      0,
      reason: 'skipping device setup selects no machine',
    );
    expect(settings.preferredMachineId, isNull);

    harness.connectionManager.emitStatus(
      const ConnectionStatus(phase: ConnectionPhase.ready),
    );
    await _settle(tester);

    expect(
      harness.completions,
      hasLength(1),
      reason: 'a late connection cannot complete the flow twice',
    );
    expect(harness.skipIntents, hasLength(1));
  });

  testWidgets('a skipped terminal stage retried after failed saves runs its '
      'accepted callback exactly once', (tester) async {
    final harness = await pumpScanStage(tester);
    harness.store.failWrites = true;

    await tester.tap(find.text(ScanStepView.skipExitLabel));
    await _settle(tester);

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(harness.skipIntents, isEmpty);
    expect(harness.completions, isEmpty);
    expect(harness.store.record!.skippedStepIds, isEmpty);
    expect(harness.store.record!.flowCompleted, isFalse);

    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(
      find.byKey(OnboardingView.retryButtonKey),
      findsOneWidget,
      reason: 'the second save failure still owns no acceptance',
    );
    expect(harness.skipIntents, isEmpty);
    expect(harness.completions, isEmpty);

    harness.store.failWrites = false;
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(
      harness.skipIntents,
      hasLength(1),
      reason: 'the pending skip side effect survives the failed saves',
    );
    expect(harness.completions, hasLength(1));
    expect(harness.controller.isCompleted, isTrue);
    expect(harness.store.record!.flowCompleted, isTrue);
    expect(harness.store.record!.skippedStepIds, contains('scan'));
    expect(
      harness.store.record!.completedStepIds,
      isNot(contains('scan')),
      reason: 'skipping device setup is not completing it',
    );
    expect(
      harness.connectionManager.selectMachineCallCount,
      0,
      reason: 'the launcher handoff selects no machine',
    );
    expect(settings.preferredMachineId, isNull);
  });

  testWidgets('a terminal handler failure after the accepted callback does not '
      'repeat it', (tester) async {
    var handlerCalls = 0;
    final harness = await pumpScanStage(
      tester,
      completeHandler: () async {
        handlerCalls++;
        if (handlerCalls == 1) {
          throw StateError('simulated completion handler failure');
        }
      },
    );
    var completionEvents = 0;
    harness.controller.completedStream.listen((_) => completionEvents++);

    await tester.tap(find.text(ScanStepView.skipExitLabel));
    await _settle(tester);

    expect(handlerCalls, 1);
    expect(harness.skipIntents, hasLength(1));
    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(harness.controller.isCompleted, isFalse);
    expect(completionEvents, 0);

    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(handlerCalls, 2);
    expect(
      harness.skipIntents,
      hasLength(1),
      reason: 'the accepted callback already ran for this skip',
    );
    expect(completionEvents, 1);
    expect(harness.controller.isCompleted, isTrue);
    expect(harness.store.record!.skippedStepIds, contains('scan'));
    expect(harness.store.record!.completedStepIds, isNot(contains('scan')));
  });

  testWidgets('recovery keeps the scan stage unmounted until the retried '
      'terminal skip write settles', (tester) async {
    final gated = _GatedProgressStore();
    final handlerGate = Completer<void>();
    final navigator = GlobalKey<NavigatorState>();
    var handlerCalls = 0;
    final harness = await pumpScanStage(
      tester,
      progressStore: gated,
      navigator: navigator,
      completeHandler: () async {
        handlerCalls++;
        await handlerGate.future;
      },
    );
    var completionEvents = 0;
    harness.controller.completedStream.listen((_) => completionEvents++);
    gated.failWrites = true;

    await tester.tap(find.text(ScanStepView.skipExitLabel));
    await _settle(tester);

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(find.byType(ScanFlowView), findsNothing);
    expect(harness.skipIntents, isEmpty);

    final connects = harness.connectionManager.connectCallCount;
    final scans = harness.connectionManager.scanAndConnectCallCount;
    final saves = gated.saves;

    gated.failWrites = false;
    gated.holdNextWrite(thenFail: true);
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(
      find.byKey(OnboardingView.retryButtonKey),
      findsOneWidget,
      reason: 'recovery owns the screen while the retried write is pending',
    );
    expect(
      find.byType(ScanFlowView),
      findsNothing,
      reason: 'the side-effect stage stays unmounted for a pending write',
    );
    expect(harness.connectionManager.connectCallCount, connects);
    expect(harness.connectionManager.scanAndConnectCallCount, scans);
    expect(harness.skipIntents, isEmpty);
    expect(completionEvents, 0);
    expect(harness.controller.isCompleted, isFalse);
    expect(gated.record!.skippedStepIds, isEmpty);
    expect(gated.record!.flowCompleted, isFalse);

    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(
      gated.saves,
      saves + 1,
      reason: 'a repeated retry coalesces with the in-flight attempt',
    );

    gated.releaseWrite();
    await _settle(tester);

    expect(
      find.byKey(OnboardingView.retryButtonKey),
      findsOneWidget,
      reason: 'a failed retried write keeps recovery armed',
    );
    expect(harness.skipIntents, isEmpty);
    expect(completionEvents, 0);
    expect(handlerCalls, 0);
    expect(harness.controller.isCompleted, isFalse);
    expect(harness.connectionManager.connectCallCount, connects);

    gated.holdNextWrite();
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await _settle(tester);

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(find.byType(ScanFlowView), findsNothing);
    expect(harness.skipIntents, isEmpty);
    expect(completionEvents, 0);

    gated.releaseWrite();
    await _settle(tester);

    expect(
      harness.skipIntents,
      hasLength(1),
      reason: 'the accepted skip runs once the durable write resolves',
    );
    expect(handlerCalls, 1);

    await tester.pumpWidget(harness.host());
    await tester.pump();

    expect(
      find.byKey(OnboardingView.retryButtonKey),
      findsOneWidget,
      reason:
          'a parent rebuild still sees recovery while the completion '
          'handler is pending',
    );
    expect(
      find.byType(ScanFlowView),
      findsNothing,
      reason: 'the completion handler keeps the side-effect stage unmounted',
    );
    expect(harness.connectionManager.connectCallCount, connects);
    expect(harness.connectionManager.scanAndConnectCallCount, scans);
    expect(completionEvents, 0);
    expect(harness.controller.isCompleted, isFalse);

    handlerGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(completionEvents, 1);
    expect(
      find.byType(OnboardingView, skipOffstage: false),
      findsOneWidget,
      reason:
          'the production-style handoff keeps the outgoing route mounted '
          'for the incoming transition',
    );
    expect(
      find.byType(ScanFlowView, skipOffstage: false),
      findsNothing,
      reason:
          'a successful terminal retry must not remount the scan stage '
          'during the production-style route handoff',
    );
    expect(
      harness.connectionManager.connectCallCount,
      1,
      reason: 'the completed handoff starts no connection work',
    );
    expect(harness.connectionManager.scanAndConnectCallCount, 0);
    expect(harness.connectionManager.cancelActiveScanCallCount, 1);
    expect(harness.device.stopScanCalls, 1);
    expect(harness.skipIntents, hasLength(1));
    expect(handlerCalls, 1);
    expect(harness.controller.isCompleted, isTrue);
    expect(gated.record!.flowCompleted, isTrue);
    expect(gated.record!.skippedStepIds, contains('scan'));
    expect(gated.record!.completedStepIds, isNot(contains('scan')));

    await tester.pumpAndSettle();

    expect(find.byType(OnboardingView, skipOffstage: false), findsNothing);
    expect(find.text('launcher'), findsOneWidget);
    expect(harness.connectionManager.connectCallCount, 1);
    expect(harness.connectionManager.scanAndConnectCallCount, 0);
    expect(harness.connectionManager.cancelActiveScanCallCount, 1);
    expect(harness.device.stopScanCalls, 1);
    expect(harness.skipIntents, hasLength(1));
    expect(handlerCalls, 1);
    expect(completionEvents, 1);
    expect(harness.controller.isCompleted, isTrue);
    expect(gated.record!.flowCompleted, isTrue);
    expect(gated.record!.skippedStepIds, contains('scan'));
    expect(gated.record!.completedStepIds, isNot(contains('scan')));
  });
}
