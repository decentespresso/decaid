import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/preview/guided_onboarding_fixtures.dart';
import 'package:reaprime/src/onboarding_feature/steps/welcome_step.dart';
import 'package:reaprime/src/onboarding_feature/widgets/guided_onboarding_shell.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_cards.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_progress_header.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const _goldenKey = Key('guided-onboarding-golden');
const _portraitTablet = Size(800, 1340);
const _landscapeTablet = Size(1280, 800);
const _phone = Size(393, 852);
const _desktop = Size(1440, 900);

final bool _goldenSkip = !Platform.isMacOS;

void _configure(
  WidgetTester tester,
  Size size, {
  double textScale = 1,
  double keyboardInset = 0,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboardInset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetViewInsets);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _capture(WidgetTester tester, String file) async {
  for (final element in tester.elementList(find.byType(Image))) {
    final image = element.widget as Image;
    await tester.runAsync(() => precacheImage(image.image, element));
  }
  await tester.pumpAndSettle();
  for (final image in tester.widgetList<RawImage>(find.byType(RawImage))) {
    expect(image.image, isNotNull);
  }
  await expectLater(find.byKey(_goldenKey), matchesGoldenFile('goldens/$file'));
}

Widget _frame({required Brightness brightness, required Widget child}) {
  return ShadApp(
    theme: buildDecentTheme(brightness: brightness),
    home: RepaintBoundary(
      key: _goldenKey,
      child: Builder(
        builder: (context) {
          return ColoredBox(
            color: ShadTheme.of(context).colorScheme.background,
            child: child,
          );
        },
      ),
    ),
  );
}

Future<OnboardingController> _welcomeController() async {
  final controller = OnboardingController(
    steps: [
      createWelcomeStep(),
      OnboardingStep(
        id: 'next',
        shouldShow: () async => true,
        builder: (_) => const SizedBox(),
      ),
    ],
  );
  await controller.initialize();
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets('welcome portrait light 800x1340', (tester) async {
    _configure(tester, _portraitTablet);
    final controller = await _welcomeController();

    await tester.pumpWidget(
      _frame(
        brightness: Brightness.light,
        child: controller.currentStep.builder(controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Welcome to Decaid'), findsOneWidget);
    expect(find.text('Step 1 of 2'), findsOneWidget);
    await _capture(tester, 'guided_onboarding_welcome_portrait_light.png');
  }, skip: _goldenSkip);

  testWidgets('welcome landscape dark 1280x800', (tester) async {
    _configure(tester, _landscapeTablet);
    final controller = await _welcomeController();

    await tester.pumpWidget(
      _frame(
        brightness: Brightness.dark,
        child: controller.currentStep.builder(controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Welcome to Decaid'), findsOneWidget);
    await _capture(tester, 'guided_onboarding_welcome_landscape_dark.png');
  }, skip: _goldenSkip);

  testWidgets('dense step list phone light', (tester) async {
    _configure(tester, _phone);

    await tester.pumpWidget(
      const RepaintBoundary(
        key: _goldenKey,
        child: GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.dense),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(GuidedOnboardingFixture.previewLabel), findsOneWidget);
    await _capture(tester, 'guided_onboarding_dense_phone_light.png');
  }, skip: _goldenSkip);

  testWidgets('long text and error 200% phone', (tester) async {
    _configure(tester, _phone, textScale: 2);
    final controller = await _welcomeController();

    await tester.pumpWidget(
      _frame(
        brightness: Brightness.light,
        child: GuidedOnboardingShell(
          semanticsLabel: 'Long copy preview',
          eyebrow: 'Visual preview',
          header: OnboardingProgressHeader(controller: controller),
          title:
              'A deliberately long onboarding heading that has to wrap over '
              'several lines at two hundred percent text',
          subtitle:
              'Supporting copy of similar length so the stacked layout has to '
              'scroll rather than clip any of the instructions a person needs.',
          supportingCopy: const [
            Text(
              'A third paragraph keeps the content column dense enough to '
              'exercise the scroll region on a phone viewport.',
            ),
          ],
          status: const OnboardingStatusCard(
            tone: OnboardingStatusTone.error,
            title: 'We could not finish the last step',
            message:
                'Representative recovery text. Retrying here does not change '
                'any setting.',
          ),
          primaryAction: ShadButton(
            height: 0,
            onPressed: () {},
            child: const Text('Try again'),
          ),
          secondaryAction: ShadButton.outline(
            height: 0,
            onPressed: () {},
            child: const Text('Not now'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await _capture(tester, 'guided_onboarding_long_text_phone_200.png');
  }, skip: _goldenSkip);

  testWidgets('body only phone dark', (tester) async {
    _configure(tester, _phone);

    await tester.pumpWidget(
      const RepaintBoundary(
        key: _goldenKey,
        child: GuidedOnboardingFixture(
          kind: GuidedOnboardingFixtureKind.empty,
          brightness: Brightness.dark,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _capture(tester, 'guided_onboarding_body_only_phone_dark.png');
  }, skip: _goldenSkip);

  testWidgets('dense scrolled desktop dark', (tester) async {
    _configure(tester, _desktop);

    await tester.pumpWidget(
      const RepaintBoundary(
        key: _goldenKey,
        child: GuidedOnboardingFixture(
          kind: GuidedOnboardingFixtureKind.dense,
          brightness: Brightness.dark,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(GuidedOnboardingShell.contentScrollKey),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await _capture(tester, 'guided_onboarding_dense_scroll_desktop_dark.png');
  }, skip: _goldenSkip);
}
