import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/settings/advanced_page.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';
import '../onboarding/onboarding_progress_store_support.dart';

const _tileKey = Key('advanced-reset-onboarding');
const _confirmKey = Key('advanced-reset-onboarding-confirm');
const _cancelKey = Key('advanced-reset-onboarding-cancel');

class _Harness {
  _Harness({
    required this.service,
    required this.controller,
    required this.progressStore,
  });

  final MockSettingsService service;
  final SettingsController controller;
  final InMemoryOnboardingProgressStore progressStore;
}

class _FailOnceSettingsService extends MockSettingsService {
  int completedWrites = 0;
  bool failNextWrite = false;
  int accountSeenWrites = 0;
  int androidWarningWrites = 0;
  bool failNextPresentationWrite = false;

  @override
  Future<void> setOnboardingCompleted(bool value) async {
    completedWrites++;
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('simulated onboarding completion write failure');
    }
    await super.setOnboardingCompleted(value);
  }

  @override
  Future<void> setAccountStepSeen(bool value) async {
    accountSeenWrites++;
    if (failNextPresentationWrite) {
      failNextPresentationWrite = false;
      throw StateError('simulated account step write failure');
    }
    await super.setAccountStepSeen(value);
  }

  @override
  Future<void> setAndroidWarningDismissed(bool value) async {
    androidWarningWrites++;
    if (failNextPresentationWrite) {
      failNextPresentationWrite = false;
      throw StateError('simulated warning dismissal write failure');
    }
    await super.setAndroidWarningDismissed(value);
  }
}

Future<_Harness> _pump(WidgetTester tester, {bool failWrite = false}) async {
  final service = MockSettingsService()..failOnboardingReplayWrite = failWrite;
  final progressStore = InMemoryOnboardingProgressStore();
  await progressStore.save(
    const OnboardingProgressRecord(
      currentStepId: 'scan',
      completedStepIds: ['welcome'],
      flowCompleted: true,
    ),
  );
  final controller = SettingsController(service)
    ..onboardingProgressStore = progressStore;
  await controller.loadSettings();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ShadApp(
      home: ScaffoldMessenger(child: AdvancedPage(controller: controller)),
    ),
  );
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.byKey(_tileKey), 200);
  await tester.pumpAndSettle();
  return _Harness(
    service: service,
    controller: controller,
    progressStore: progressStore,
  );
}

void main() {
  testWidgets('the reset action sits near Exit Decaid and asks to confirm', (
    tester,
  ) async {
    final harness = await _pump(tester);

    expect(find.text('Reset onboarding'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(_tileKey)).dy,
      greaterThan(tester.getTopLeft(find.text('Exit Decaid')).dy),
    );

    await tester.tap(find.byKey(_tileKey));
    await tester.pumpAndSettle();

    expect(find.text('Reset onboarding?'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('next cold launch'),
      ),
      findsOneWidget,
      reason: 'the operator is told when the screens return',
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('kept'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(_cancelKey));
    await tester.pumpAndSettle();

    expect(find.text('Reset onboarding?'), findsNothing);
    expect(harness.service.onboardingReplayRequestWrites, 0);
    expect(harness.controller.onboardingCompleted, isTrue);
  });

  testWidgets('confirming arms the next cold launch and reports success', (
    tester,
  ) async {
    final harness = await _pump(tester);

    await tester.tap(find.byKey(_tileKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_confirmKey));
    await tester.pumpAndSettle();

    expect(await harness.service.onboardingReplayRequested(), isTrue);
    expect(harness.service.onboardingReplayRequestWrites, 1);
    expect(
      find.text('Setup screens will run on the next cold launch.'),
      findsOneWidget,
    );
    expect(
      harness.controller.onboardingCompleted,
      isTrue,
      reason: 'the running session keeps its state',
    );

    await tester.tap(find.byKey(_tileKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_confirmKey));
    await tester.pumpAndSettle();

    expect(harness.service.onboardingReplayRequestWrites, 2);
    expect(await harness.service.onboardingReplayRequested(), isTrue);
  });

  testWidgets('arming keeps the current session and its progress untouched', (
    tester,
  ) async {
    final harness = await _pump(tester);

    await tester.tap(find.byKey(_tileKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_confirmKey));
    await tester.pumpAndSettle();

    expect(await harness.service.onboardingReplayRequested(), isTrue);
    expect(
      harness.progressStore.clears,
      0,
      reason: 'the step-ID progress is re-armed on the next cold launch only',
    );
    expect((await harness.progressStore.load())!.currentStepId, 'scan');
  });

  testWidgets('a failed save reports an error instead of success', (
    tester,
  ) async {
    final harness = await _pump(tester, failWrite: true);

    await tester.tap(find.byKey(_tileKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_confirmKey));
    await tester.pumpAndSettle();

    expect(
      find.text('Could not save the onboarding reset. Try again.'),
      findsOneWidget,
    );
    expect(
      find.text('Setup screens will run on the next cold launch.'),
      findsNothing,
    );
    expect(await harness.service.onboardingReplayRequested(), isFalse);
    expect(harness.controller.onboardingCompleted, isTrue);
  });

  test('completion is cached only after the write succeeds', () async {
    final service = _FailOnceSettingsService();
    await service.setOnboardingCompleted(false);
    service.completedWrites = 0;
    service.failNextWrite = true;

    final controller = SettingsController(service);
    await controller.loadSettings();
    var notifications = 0;
    controller.addListener(() => notifications++);

    expect(controller.onboardingCompleted, isFalse);

    await expectLater(
      controller.setOnboardingCompleted(true),
      throwsStateError,
    );

    expect(
      controller.onboardingCompleted,
      isFalse,
      reason: 'the cached value follows the saved value',
    );
    expect(await service.onboardingCompleted(), isFalse);
    expect(notifications, 0);

    await controller.setOnboardingCompleted(true);

    expect(service.completedWrites, 2, reason: 'the retry writes again');
    expect(controller.onboardingCompleted, isTrue);
    expect(await service.onboardingCompleted(), isTrue);
    expect(notifications, 1);
  });

  test(
    'the wizard publishes completion only after the settings write',
    () async {
      final service = _FailOnceSettingsService();
      await service.setOnboardingCompleted(false);
      service.completedWrites = 0;
      service.failNextWrite = true;

      final settings = SettingsController(service);
      await settings.loadSettings();
      final onboarding = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'scan',
            shouldShow: () async => true,
            builder: (_) => const SizedBox(),
          ),
        ],
        onCompleteHandler: () => settings.setOnboardingCompleted(true),
      );
      addTearDown(onboarding.dispose);
      final published = <bool>[];
      onboarding.completedStream.listen(published.add);

      await onboarding.initialize();
      onboarding.advance();
      await onboarding.whenIdle;
      await Future<void>.value();

      expect(published, isEmpty);
      expect(onboarding.isCompleted, isFalse);
      expect(settings.onboardingCompleted, isFalse);
      expect(await service.onboardingCompleted(), isFalse);

      await onboarding.retryCompletion();
      await Future<void>.value();

      expect(published, [true]);
      expect(settings.onboardingCompleted, isTrue);
      expect(await service.onboardingCompleted(), isTrue);
    },
  );

  test('account step seen is cached only after the write succeeds', () async {
    final service = _FailOnceSettingsService();
    await service.setAccountStepSeen(false);
    service.accountSeenWrites = 0;
    service.failNextPresentationWrite = true;

    final controller = SettingsController(service);
    await controller.loadSettings();

    await expectLater(controller.setAccountStepSeen(true), throwsStateError);

    expect(
      controller.accountStepSeen,
      isFalse,
      reason: 'a failed write must not be reported as stored',
    );
    expect(await service.accountStepSeen(), isFalse);

    await controller.setAccountStepSeen(true);

    expect(service.accountSeenWrites, 2, reason: 'the retry writes again');
    expect(controller.accountStepSeen, isTrue);
    expect(await service.accountStepSeen(), isTrue);
  });

  test('warning dismissal is cached only after the write succeeds', () async {
    final service = _FailOnceSettingsService();
    await service.setAndroidWarningDismissed(false);
    service.androidWarningWrites = 0;
    service.failNextPresentationWrite = true;

    final controller = SettingsController(service);
    await controller.loadSettings();

    await expectLater(
      controller.setAndroidWarningDismissed(true),
      throwsStateError,
    );

    expect(controller.androidWarningDismissed, isFalse);
    expect(await service.androidWarningDismissed(), isFalse);

    await controller.setAndroidWarningDismissed(true);

    expect(service.androidWarningWrites, 2, reason: 'the retry writes again');
    expect(controller.androidWarningDismissed, isTrue);
    expect(await service.androidWarningDismissed(), isTrue);
  });
}
