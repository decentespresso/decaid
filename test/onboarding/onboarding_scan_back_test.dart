import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/device_discovery_feature/scan_flow_view.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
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

class _Harness {
  _Harness({
    required this.controller,
    required this.connectionManager,
    required this.store,
    required this.skipIntents,
    required this.completions,
  });

  final OnboardingController controller;
  final MockConnectionManager connectionManager;
  final InMemoryOnboardingProgressStore store;
  final List<int> skipIntents;
  final List<int> completions;
}

void main() {
  late MockConnectionManager connectionManager;
  late MockBleDiscoveryService ble;
  late ScanStateGuardian guardian;
  late SettingsController settings;
  late MockDeviceScanner scanner;
  late DeviceController deviceController;
  late InMemoryOnboardingProgressStore store;

  setUp(() async {
    final service = MockSettingsService();
    await service.setOnboardingCompleted(false);
    settings = SettingsController(service);
    await settings.loadSettings();
    scanner = MockDeviceScanner();
    deviceController = DeviceController([]);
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
  }) async {
    final skipIntents = <int>[];
    final completions = <int>[];
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          builder: (_) => const Text('welcome step'),
        ),
        createScanStep(
          connectionManager: connectionManager,
          deviceController: deviceController,
          settingsController: settings,
          scanStateGuardian: guardian,
          onSkipToDashboard: () {
            skipIntents.add(skipIntents.length + 1);
          },
        ).copyWith(
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
          isRequired: false,
        ),
      ],
      progressStore: store,
      onCompleteHandler:
          completeHandler ??
          () async {
            completions.add(completions.length + 1);
          },
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pump();
    controller.advance();
    await controller.whenIdle;
    await _settle(tester);
    expect(controller.currentStepId, 'scan');
    expect(find.byType(ScanFlowView), findsOneWidget);
    return _Harness(
      controller: controller,
      connectionManager: connectionManager,
      store: store,
      skipIntents: skipIntents,
      completions: completions,
    );
  }

  testWidgets('one system back resolves to exactly one scan-stage action', (
    tester,
  ) async {
    final harness = await pumpScanStage(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    final skipped =
        harness.store.record?.skippedStepIds.contains('scan') ?? false;
    expect(
      skipped,
      harness.controller.isCompleted,
      reason: 'the skip is durable before it is published',
    );
    expect(
      harness.skipIntents,
      hasLength(skipped ? 1 : 0),
      reason: 'the skip side effect runs only for an accepted skip',
    );
    expect(harness.completions, hasLength(skipped ? 1 : 0));
    expect(
      harness.controller.currentStepId,
      skipped ? 'scan' : 'welcome',
      reason: 'exactly one of back or skip wins',
    );
    expect(harness.controller.completedStepIds, isNot(contains('scan')));

    if (skipped) return;

    harness.controller.advance();
    await harness.controller.whenIdle;
    await _settle(tester);
    expect(harness.controller.currentStepId, 'scan');

    harness.connectionManager.emitStatus(
      const ConnectionStatus(phase: ConnectionPhase.ready),
    );
    await _settle(tester);

    expect(harness.completions, hasLength(1));
    expect(
      harness.skipIntents,
      isEmpty,
      reason: 'a normal connection never suppresses the skin handoff',
    );
    expect(harness.controller.completedStepIds, contains('scan'));
  });

  testWidgets('the skip control records a skip, not a completion', (
    tester,
  ) async {
    final harness = await pumpScanStage(tester);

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
}
