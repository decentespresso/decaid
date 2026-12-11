import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'onboarding_progress_store_support.dart';

void main() {
  testWidgets('a failed visibility read shows a retry that recovers', (
    tester,
  ) async {
    var failing = true;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'permissions',
          shouldShow: () async {
            if (failing) throw StateError('permission status unavailable');
            return true;
          },
          builder: (_) => const Text('permissions step'),
        ),
      ],
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pump();

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(find.text('permissions step'), findsNothing);
    expect(controller.isCompleted, isFalse);

    failing = false;
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('permissions step'), findsOneWidget);
    expect(find.byKey(OnboardingView.retryButtonKey), findsNothing);
  });

  testWidgets('a failed terminal save offers a retry before completion', (
    tester,
  ) async {
    final store = InMemoryOnboardingProgressStore()..failWrites = true;
    var persisted = 0;
    var published = 0;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'scan',
          shouldShow: () async => true,
          builder: (_) => const Text('scan step'),
        ),
      ],
      progressStore: store,
      onCompleteHandler: () async => persisted++,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(
          controller: controller,
          onComplete: () => published++,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('scan step'), findsOneWidget);

    controller.advance();
    await controller.whenIdle;
    await tester.pump();

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(controller.isCompleted, isFalse);
    expect(persisted, 0);
    expect(published, 0);

    store.failWrites = false;
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await tester.pumpAndSettle();

    expect(controller.isCompleted, isTrue);
    expect(persisted, 1);
    expect(published, 1);
    expect(find.byKey(OnboardingView.retryButtonKey), findsNothing);
  });

  testWidgets('a stage blocked by unmet readiness offers a retry', (
    tester,
  ) async {
    var ready = false;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          builder: (_) => const Text('welcome step'),
        ),
        OnboardingStep(
          id: 'initialization',
          shouldShow: () async => true,
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
          grants: const {OnboardingReadiness.appStartup},
          builder: (_) => const Text('initialization step'),
        ),
        OnboardingStep(
          id: 'scan',
          shouldShow: () async => true,
          readiness: const {OnboardingReadiness.appStartup},
          prerequisites: const {'initialization'},
          builder: (_) => const Text('scan step'),
        ),
      ],
      readinessGate: (_) async => ready,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pump();

    controller.advance();
    await controller.whenIdle;
    await tester.pump();
    expect(controller.currentStepId, 'initialization');

    controller.advance();
    await controller.whenIdle;
    await tester.pump();

    expect(controller.blockedStepId, 'scan');
    expect(controller.currentStepId, 'initialization');
    expect(find.text('scan step'), findsNothing);
    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);

    ready = true;
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('scan step'), findsOneWidget);
    expect(controller.blockedStepId, isNull);
  });

  testWidgets('system back cannot escape the recovery screen', (tester) async {
    var failing = true;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'permissions',
          shouldShow: () async {
            if (failing) throw StateError('permission status unavailable');
            return true;
          },
          builder: (_) => const Text('permissions step'),
        ),
      ],
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      ShadApp(home: OnboardingView(controller: controller)),
    );
    await tester.pump();

    final popScope = tester.widget<PopScope>(
      find.byWidgetPredicate((widget) => widget is PopScope),
    );
    expect(popScope.canPop, isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(controller.isCompleted, isFalse);
    expect(tester.takeException(), isNull);

    failing = false;
    await tester.tap(find.byKey(OnboardingView.retryButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('permissions step'), findsOneWidget);
  });
}
