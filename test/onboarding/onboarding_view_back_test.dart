import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

/// [PopScope] is generic, so `find.byType` depends on type inference. Match it
/// structurally instead.
final popScopeFinder = find.byWidgetPredicate((widget) => widget is PopScope);

OnboardingStep _step(String id, {OnboardingStepNavigation? navigation}) =>
    OnboardingStep(
      id: id,
      shouldShow: () async => true,
      builder: (_) => Center(child: Text('step $id')),
      navigation: navigation ?? OnboardingStepNavigation.revisitSafe,
    );

Future<OnboardingController> _pump(
  WidgetTester tester,
  List<OnboardingStep> steps, {
  VoidCallback? onComplete,
}) async {
  final controller = OnboardingController(steps: steps);
  await controller.initialize();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ShadApp(
      home: OnboardingView(controller: controller, onComplete: onComplete),
    ),
  );
  await tester.pump();
  return controller;
}

void main() {
  testWidgets('no back affordance is shown on the first step', (tester) async {
    await _pump(tester, [_step('welcome'), _step('login')]);

    expect(find.byKey(OnboardingView.backButtonKey), findsNothing);
    expect(find.text('step welcome'), findsOneWidget);
  });

  testWidgets('an accessible back affordance returns to the safe step', (
    tester,
  ) async {
    final controller = await _pump(tester, [
      _step('welcome'),
      _step('permissions', navigation: OnboardingStepNavigation.sideEffectOnly),
      _step('scan'),
    ]);

    controller.advance();
    await controller.whenIdle;
    await tester.pump();
    controller.advance();
    await controller.whenIdle;
    await tester.pump();
    expect(find.text('step scan'), findsOneWidget);
    expect(find.byKey(OnboardingView.backButtonKey), findsOneWidget);

    await tester.tap(find.byKey(OnboardingView.backButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('step welcome'), findsOneWidget);
    expect(
      find.text('step permissions'),
      findsNothing,
      reason: 'back skips the side-effect-only permissions stage',
    );
  });

  testWidgets('system back performs the same safe back navigation', (
    tester,
  ) async {
    final controller = await _pump(tester, [_step('welcome'), _step('login')]);
    controller.advance();
    await controller.whenIdle;
    await tester.pump();
    expect(find.text('step login'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('step welcome'), findsOneWidget);
  });

  testWidgets('system back on the first step stays inside the wizard', (
    tester,
  ) async {
    final controller = await _pump(tester, [_step('welcome'), _step('login')]);

    final popScope = tester.widget<PopScope>(popScopeFinder);
    expect(popScope.canPop, isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('step welcome'), findsOneWidget);
    expect(controller.currentStep.id, 'welcome');
  });

  testWidgets('system back cannot leave a pushed wizard that is still '
      'loading', (tester) async {
    final gate = Completer<void>();
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async {
            await gate.future;
            return true;
          },
          builder: (_) => const Text('step welcome'),
        ),
      ],
    );
    addTearDown(controller.dispose);
    unawaited(controller.initialize());

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => OnboardingView(controller: controller),
                ),
              ),
              child: const Text('open wizard'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open wizard'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('step welcome'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.byType(CircularProgressIndicator),
      findsOneWidget,
      reason: 'a system back cannot pop the wizard before its first step',
    );
    expect(find.text('open wizard'), findsNothing);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('step welcome'), findsOneWidget);
  });

  testWidgets('the completed event still reaches onComplete once', (
    tester,
  ) async {
    var completions = 0;
    final controller = await _pump(tester, [
      _step('welcome'),
    ], onComplete: () => completions++);

    controller.advance();
    await controller.whenIdle;
    await tester.pumpAndSettle();

    expect(completions, 1);
  });
}
