import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/steps/import_step.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';
import 'onboarding_progress_store_support.dart';

class _Profiles extends Fake implements ProfileStorageService {}

class _Beans extends Fake implements BeanStorageService {}

class _Grinders extends Fake implements GrinderStorageService {}

class _Persistence extends Fake implements PersistenceController {}

void main() {
  late SettingsController settings;
  late InMemoryOnboardingProgressStore store;
  late OnboardingController onboarding;
  late int completions;

  setUp(() async {
    final service = MockSettingsService();
    await service.setOnboardingCompleted(false);
    settings = SettingsController(service);
    await settings.loadSettings();
    store = InMemoryOnboardingProgressStore();
    completions = 0;
  });

  Future<void> pumpFlow(WidgetTester tester) async {
    final importStep = createImportStep(
      profileStorageService: _Profiles(),
      beanStorageService: _Beans(),
      grinderStorageService: _Grinders(),
      settingsController: settings,
      persistenceController: _Persistence(),
    ).copyWith(isRequired: false);
    onboarding = OnboardingController(
      steps: [
        importStep,
        OnboardingStep(
          id: 'scan',
          shouldShow: () async => true,
          builder: (_) => const Text('scan step'),
        ),
      ],
      progressStore: store,
      onCompleteHandler: () async {
        completions++;
        await settings.setOnboardingCompleted(true);
      },
    );
    await onboarding.initialize();
    addTearDown(onboarding.dispose);
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: onboarding.currentStep.builder(onboarding),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('skipping the import screen does not complete onboarding', (
    tester,
  ) async {
    await pumpFlow(tester);

    expect(find.text('Skip for now'), findsOneWidget);
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    expect(onboarding.currentStep.id, 'scan');
    expect(
      settings.onboardingCompleted,
      isFalse,
      reason: 'leaving import is not the terminal transition',
    );
    expect(completions, 0);
    expect((await store.load())!.flowCompleted, isFalse);
  });

  testWidgets('the terminal transition completes exactly once', (tester) async {
    await pumpFlow(tester);
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    onboarding.advance();
    await onboarding.whenIdle;
    await tester.pumpAndSettle();

    expect(completions, 1);
    expect(settings.onboardingCompleted, isTrue);
    expect((await store.load())!.flowCompleted, isTrue);

    onboarding.advance();
    await onboarding.whenIdle;
    await tester.pumpAndSettle();

    expect(completions, 1, reason: 'completion is recorded once');
  });

  testWidgets('a skipped import is recorded as skipped, not completed', (
    tester,
  ) async {
    await pumpFlow(tester);

    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    expect(settings.onboardingCompleted, isFalse);
    expect(onboarding.blockedStepId, isNull);
    expect(onboarding.statusOf('scan'), OnboardingStepStatus.viewed);
    expect(onboarding.skippedStepIds, contains('import'));
    expect(
      onboarding.completedStepIds,
      isNot(contains('import')),
      reason: 'skipping the import is not importing',
    );
    final record = await store.load();
    expect(record!.skippedStepIds, contains('import'));
    expect(record.completedStepIds, isNot(contains('import')));
  });
}
