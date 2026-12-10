import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/steps/android_warning_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/welcome_step.dart';
import 'package:reaprime/src/onboarding_feature/widgets/guided_onboarding_shell.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_hero.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_progress_header.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_scaffold.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';
import 'onboarding_progress_store_support.dart';

const _welcomeBody =
    'Control your Decent espresso machine, manage profiles, and track your '
    'shots — right here or from any device on your network.';
const _welcomeSupport = 'Coming from De1App? You can import your data next.';
const _startupBoundaryIds = {'import', 'scan'};

OnboardingStep _plainStep(String id, {bool visible = true}) {
  return OnboardingStep(
    id: id,
    shouldShow: () async => visible,
    builder: (_) => Scaffold(body: Center(child: Text('step $id'))),
  );
}

OnboardingStep _progressStep(String id, {bool visible = true}) {
  return OnboardingStep(
    id: id,
    shouldShow: () async => visible,
    builder: (controller) => Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: OnboardingProgressHeader(controller: controller),
      ),
    ),
  );
}

OnboardingStep _legacyWarningStep(SettingsController settings) {
  return createAndroidWarningStep(
    settingsController: settings,
    sdkVersionProvider: () async => 30,
  );
}

Finder _getStartedButton() {
  return find.ancestor(
    of: find.text('Get Started'),
    matching: find.byType(ShadButton),
  );
}

class _WizardHarness {
  _WizardHarness(List<OnboardingStep> tail) {
    controller = OnboardingController(
      steps: [createWelcomeStep(), ...tail],
      progressStore: store,
      onStepEntered: _trackStartup,
    );
  }

  final InMemoryOnboardingProgressStore store =
      InMemoryOnboardingProgressStore();
  late final OnboardingController controller;
  int startupRequests = 0;

  void _trackStartup(OnboardingStep step) {
    if (step.readiness.contains(OnboardingReadiness.appStartup) ||
        _startupBoundaryIds.contains(step.id)) {
      startupRequests++;
    }
  }

  Future<void> mount(
    WidgetTester tester, {
    TextDirection textDirection = TextDirection.ltr,
  }) async {
    await controller.initialize();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ShadApp(
        home: Directionality(
          textDirection: textDirection,
          child: OnboardingView(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  group('createWelcomeStep', () {
    for (final scenario in const [
      (size: Size(393, 852), textScale: 1.0),
      (size: Size(1280, 800), textScale: 1.0),
      (size: Size(393, 360), textScale: 1.0),
      (size: Size(393, 852), textScale: 2.0),
    ]) {
      final size = scenario.size;
      for (final direction in TextDirection.values) {
        testWidgets('pins Welcome primary to directional trailing at '
            '${size.width.toInt()}x${size.height.toInt()} ${direction.name} '
            '${scenario.textScale}x text', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue =
              scenario.textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final harness = _WizardHarness([_plainStep('next')]);
          await harness.mount(tester, textDirection: direction);
          await tester.ensureVisible(_getStartedButton());
          await tester.pumpAndSettle();

          final button = tester.getRect(_getStartedButton());
          final footer = tester.getRect(
            find.byKey(GuidedOnboardingShell.footerKey),
          );
          final inset =
              20.0 +
              (size.width > GuidedOnboardingShell.defaultMaxContentWidth
                  ? (size.width -
                            GuidedOnboardingShell.defaultMaxContentWidth) /
                        2
                  : 0.0);
          expect(
            direction == TextDirection.ltr ? button.right : button.left,
            closeTo(
              direction == TextDirection.ltr ? size.width - inset : inset,
              0.5,
            ),
            reason: 'PRIMARY_ACTION_NOT_TRAILING',
          );
          expect(
            button.width,
            lessThan(size.width - 2 * inset - 1),
            reason: 'PRIMARY_ACTION_STRETCHED',
          );
          expect(button.left, greaterThanOrEqualTo(footer.left));
          expect(button.right, lessThanOrEqualTo(footer.right));
          expect(button.height, greaterThanOrEqualTo(48));
          expect(button.bottom, lessThanOrEqualTo(size.height));
          await tester.tap(_getStartedButton());
          await tester.pumpAndSettle();
          expect(harness.controller.currentStepId, 'next');
          expect(harness.store.saves, 1);
          expect(tester.takeException(), isNull);
        });
      }
    }

    test('shouldShow returns true', () async {
      final step = createWelcomeStep();
      expect(await step.shouldShow(), isTrue);
    });

    testWidgets('renders the guided shell with the approved copy', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1340);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final harness = _WizardHarness([_plainStep('next')]);
      await harness.mount(tester);

      expect(find.text('Welcome to Decaid'), findsOneWidget);
      expect(find.text(_welcomeBody), findsOneWidget);
      expect(find.text(_welcomeSupport), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);
      expect(find.byKey(GuidedOnboardingShell.footerKey), findsOneWidget);
      final imageFinder = find.byKey(OnboardingHero.imageKey);
      final image = tester.widget<Image>(imageFinder);
      await tester.runAsync(
        () => precacheImage(image.image, tester.element(imageFinder)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(OnboardingHero.fallbackKey), findsNothing);
      expect(
        tester
            .widget<RawImage>(
              find.descendant(of: imageFinder, matching: find.byType(RawImage)),
            )
            .image,
        isNotNull,
      );
      expect(find.byKey(OnboardingProgressHeader.progressKey), findsOneWidget);
      expect(find.text('Step 1 of 2'), findsOneWidget);
      expect(
        find.byType(OnboardingScaffold),
        findsNothing,
        reason: 'the real welcome step moved onto the guided shell',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('mounting writes no progress and requests no startup', (
      tester,
    ) async {
      final harness = _WizardHarness([_plainStep('next')]);
      await harness.mount(tester);

      expect(harness.store.saves, 0);
      expect(harness.store.loads, 1);
      expect(harness.startupRequests, 0);
      expect(harness.controller.hasRecoverableError, isFalse);
      expect(harness.controller.isActionPending, isFalse);
    });

    testWidgets('a double tap advances exactly once', (tester) async {
      final settings = SettingsController(MockSettingsService());
      final harness = _WizardHarness([
        _legacyWarningStep(settings),
        _plainStep('third'),
      ]);
      await harness.mount(tester);

      await tester.tap(_getStartedButton());
      await tester.tap(_getStartedButton());
      await tester.pumpAndSettle();

      expect(harness.controller.currentStepId, 'androidWarning');
      expect(harness.store.saves, 1);
    });

    testWidgets('a legacy step still renders through OnboardingScaffold', (
      tester,
    ) async {
      final settings = SettingsController(MockSettingsService());
      final harness = _WizardHarness([
        _legacyWarningStep(settings),
        _plainStep('third'),
      ]);
      await harness.mount(tester);

      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();

      expect(find.text('Heads up'), findsOneWidget);
      expect(find.byType(OnboardingScaffold), findsOneWidget);
      expect(find.byKey(GuidedOnboardingShell.footerKey), findsNothing);
      expect(harness.store.loads, 1);
      expect(harness.startupRequests, 0);
    });

    testWidgets('system back returns to the shell without restarting setup', (
      tester,
    ) async {
      final settings = SettingsController(MockSettingsService());
      final harness = _WizardHarness([
        _legacyWarningStep(settings),
        _plainStep('third'),
      ]);
      await harness.mount(tester);

      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text('Heads up'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('Welcome to Decaid'), findsOneWidget);
      expect(find.text('Step 1 of 3'), findsOneWidget);
      expect(harness.store.loads, 1);
      expect(harness.startupRequests, 0);

      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text('Heads up'), findsOneWidget);
    });

    testWidgets(
      'the visible back control returns to the shell with one back owner',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(393, 852);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final settings = SettingsController(MockSettingsService());
        final harness = _WizardHarness([
          _legacyWarningStep(settings),
          _plainStep('third'),
        ]);
        await harness.mount(tester);

        await tester.tap(find.text('Get Started'));
        await tester.pumpAndSettle();
        expect(find.byKey(OnboardingView.backButtonKey), findsOneWidget);

        await tester.tap(find.byKey(OnboardingView.backButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('Welcome to Decaid'), findsOneWidget);
        expect(find.text('Step 1 of 3'), findsOneWidget);
        expect(
          find.byKey(OnboardingView.backButtonKey),
          findsNothing,
          reason: 'the first step has no back target and adds no second owner',
        );
        expect(harness.store.loads, 1);
        expect(harness.startupRequests, 0);

        await tester.tap(find.text('Get Started'));
        await tester.pumpAndSettle();
        expect(find.text('Heads up'), findsOneWidget);
      },
    );

    testWidgets(
      'keeps the one Back owner clear of the progress label when Back '
      'can appear',
      (tester) async {
        for (final (size, textScale) in const [
          (Size(1280, 800), 1.0),
          (Size(393, 852), 2.0),
        ]) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

          final controller = OnboardingController(
            steps: [
              _plainStep('before'),
              createWelcomeStep(),
              _plainStep('after'),
            ],
          );
          addTearDown(controller.dispose);
          await controller.initialize();
          await controller.advance();
          expect(controller.currentStepId, 'welcome');

          await tester.pumpWidget(
            ShadApp(
              home: OnboardingView(
                key: ValueKey('${size.width}x${size.height}@$textScale'),
                controller: controller,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final hero = tester.getRect(
            find.byKey(GuidedOnboardingShell.heroSlotKey),
          );
          final title = tester.getRect(find.text('Welcome to Decaid'));
          if (size.width > size.height) {
            expect(
              hero.right,
              lessThanOrEqualTo(title.left),
              reason: 'this test must exercise the landscape split layout',
            );
          }

          final back = tester.getRect(find.byKey(OnboardingView.backButtonKey));
          final progress = tester.getRect(find.text('Step 2 of 3'));
          expect(
            back.overlaps(progress),
            isFalse,
            reason:
                'the Back overlay must not sit on the progress label at '
                '$size $textScale',
          );
          expect(progress.top, greaterThanOrEqualTo(back.bottom));
          expect(tester.takeException(), isNull, reason: '$size $textScale');

          await tester.tap(find.byKey(OnboardingView.backButtonKey));
          await tester.pumpAndSettle();
          expect(find.text('step before'), findsOneWidget);
        }
      },
    );

    testWidgets('progress counts only eligible steps', (tester) async {
      final harness = _WizardHarness([
        _progressStep('second'),
        _progressStep('hidden', visible: false),
        _progressStep('third'),
      ]);
      await harness.mount(tester);

      expect(find.text('Step 1 of 3'), findsOneWidget);
      expect(find.textContaining('of 4'), findsNothing);

      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text('Step 2 of 3'), findsOneWidget);
    });

    testWidgets('keeps a 48px primary target and one accessible label', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final harness = _WizardHarness([_plainStep('next')]);
      await harness.mount(tester);

      expect(
        tester.getSize(_getStartedButton()).height,
        greaterThanOrEqualTo(48),
      );
      expect(find.bySemanticsLabel('Welcome screen'), findsOneWidget);
      expect(find.bySemanticsLabel('Get Started'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('stays usable at 200% text without overflowing', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final harness = _WizardHarness([_plainStep('next')]);
      await harness.mount(tester);

      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        _getStartedButton(),
        200,
        scrollable: find.descendant(
          of: find.byKey(GuidedOnboardingShell.contentScrollKey),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(_getStartedButton()).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(_getStartedButton());
      await tester.pumpAndSettle();
      expect(find.text('step next'), findsOneWidget);
    });
  });
}
