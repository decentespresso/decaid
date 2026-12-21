import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/widgets/guided_onboarding_shell.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const _primaryKey = Key('clearance-primary-action');
const _headerKey = Key('clearance-header');
const _title = 'Let us get started.';

Key _controlKey(int index) => Key('clearance-control-$index');

final _popScopes = find.byWidgetPredicate((widget) => widget is PopScope);

final _scrollables = find.descendant(
  of: find.byKey(GuidedOnboardingShell.contentScrollKey),
  matching: find.byType(Scrollable),
);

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

class _ClearanceStepFixture {
  _ClearanceStepFixture({
    this.eyebrow,
    this.header,
    this.reserveBackButtonSpace = true,
    this.controlCount = 1,
  });

  final String? eyebrow;
  final Widget? header;
  final bool reserveBackButtonSpace;
  final int controlCount;

  int primaryTaps = 0;
  final Map<int, int> controlTaps = <int, int>{};

  int get totalControlTaps =>
      controlTaps.values.fold(0, (sum, value) => sum + value);

  Widget build(OnboardingController controller, {bool scaffold = true}) {
    final shell = GuidedOnboardingShell(
      semanticsLabel: 'Clearance step',
      eyebrow: eyebrow,
      header: header,
      title: _title,
      subtitle: 'A short setup for your machine, scale and skin.',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          for (var index = 0; index < controlCount; index++)
            AccessibleButton(
              label: 'Option $index',
              onTap: () => _tapped(index),
              child: ShadButton.outline(
                key: _controlKey(index),
                height: 0,
                onPressed: () => _tapped(index),
                child: Text('Option $index'),
              ),
            ),
        ],
      ),
      reserveBackButtonSpace: reserveBackButtonSpace,
      primaryAction: AccessibleButton(
        label: 'Continue',
        onTap: _tapPrimary,
        child: ShadButton(
          key: _primaryKey,
          height: 0,
          onPressed: _tapPrimary,
          child: const Text('Continue'),
        ),
      ),
    );
    if (!scaffold) return shell;
    return Scaffold(resizeToAvoidBottomInset: false, body: shell);
  }

  void _tapped(int index) {
    controlTaps[index] = (controlTaps[index] ?? 0) + 1;
  }

  void _tapPrimary() => primaryTaps++;
}

OnboardingController _twoStepController(_ClearanceStepFixture fixture) {
  return OnboardingController(
    steps: [
      OnboardingStep(
        id: 'first',
        shouldShow: () async => true,
        builder: (_) => const Scaffold(body: Center(child: Text('step first'))),
      ),
      OnboardingStep(
        id: 'second',
        shouldShow: () async => true,
        builder: (controller) => fixture.build(controller),
      ),
    ],
  );
}

class _Wizard {
  _Wizard(this.fixture);

  final _ClearanceStepFixture fixture;

  late final OnboardingController controller = _twoStepController(fixture);

  Future<void> mount(
    WidgetTester tester, {
    TextDirection textDirection = TextDirection.ltr,
  }) async {
    await controller.initialize();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ShadApp(
        theme: buildDecentTheme(),
        home: Directionality(
          textDirection: textDirection,
          child: OnboardingView(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.advance();
    await controller.whenIdle;
    await tester.pumpAndSettle();
    expect(
      controller.currentStep.id,
      'second',
      reason: 'probe setup: the second step must own the focused shell',
    );
    expect(find.byKey(OnboardingView.backButtonKey), findsOneWidget);
  }
}

final _backOverlay = find
    .ancestor(
      of: find.byKey(OnboardingView.backButtonKey),
      matching: find.byType(Padding),
    )
    .first;

Rect _backRect(WidgetTester tester) => tester.getRect(_backOverlay);

Rect _scrollViewport(WidgetTester tester) {
  return tester.getRect(find.byKey(GuidedOnboardingShell.contentScrollKey));
}

void main() {
  group('GuidedOnboardingShell back clearance', () {
    testWidgets('headerless single-scroll step clears the real Back overlay '
        'before any scrolling', (tester) async {
      _configure(tester, const Size(393, 360));
      final fixture = _ClearanceStepFixture();
      final wizard = _Wizard(fixture);
      await wizard.mount(tester);

      final back = _backRect(tester);
      final viewport = _scrollViewport(tester);
      final title = tester.getRect(find.text(_title));
      final control = tester.getRect(find.byKey(_controlKey(0)));

      expect(
        viewport.top,
        greaterThanOrEqualTo(back.bottom),
        reason:
            'BACK_CLEARANCE_HEADERLESS_OVERLAP: the scroll region starts '
            '${back.bottom - viewport.top}px under the Back overlay',
      );
      expect(
        title.top,
        greaterThanOrEqualTo(back.bottom),
        reason:
            'BACK_CLEARANCE_HEADERLESS_OVERLAP: step copy starts '
            '${back.bottom - title.top}px under the Back overlay',
      );
      expect(
        control.top,
        greaterThanOrEqualTo(back.bottom),
        reason:
            'BACK_CLEARANCE_HEADERLESS_OVERLAP: the first control starts '
            '${back.bottom - control.top}px under the Back overlay',
      );

      await tester.tapAt(Offset(back.left + 8, title.top + 2));
      await tester.pumpAndSettle();
      expect(
        wizard.controller.currentStep.id,
        'second',
        reason:
            'BACK_CLEARANCE_HEADERLESS_OVERLAP: a tap on visible step copy '
            'invoked the Back overlay',
      );
      expect(fixture.totalControlTaps, 0);
    });

    testWidgets('reserves the same clearance with and without optional header '
        'content', (tester) async {
      _configure(tester, const Size(393, 360));

      final tops = <String, double>{};
      const variants = <({String name, String? eyebrow, bool headerKey})>[
        (name: 'headerless', eyebrow: null, headerKey: false),
        (name: 'header-only', eyebrow: null, headerKey: true),
        (name: 'eyebrow-only', eyebrow: 'Guided setup', headerKey: false),
      ];
      for (final variant in variants) {
        final fixture = _ClearanceStepFixture(
          eyebrow: variant.eyebrow,
          header: variant.headerKey
              ? const Text('Step 1 of 2', key: _headerKey)
              : null,
        );
        final wizard = _Wizard(fixture);
        await tester.pumpWidget(const SizedBox());
        await wizard.mount(tester);

        final back = _backRect(tester);
        final viewport = _scrollViewport(tester);
        final firstVisible = variant.headerKey
            ? tester.getRect(find.byKey(_headerKey))
            : variant.eyebrow != null
            ? tester.getRect(find.text(variant.eyebrow!))
            : tester.getRect(find.text(_title));

        expect(
          viewport.top,
          greaterThanOrEqualTo(back.bottom),
          reason:
              'BACK_CLEARANCE_${variant.name.toUpperCase()}_OVERLAP: the '
              'scroll region starts ${back.bottom - viewport.top}px under the '
              'Back overlay',
        );
        expect(
          firstVisible.top,
          greaterThanOrEqualTo(back.bottom),
          reason:
              'BACK_CLEARANCE_${variant.name.toUpperCase()}_OVERLAP: the first '
              'visible element starts '
              '${back.bottom - firstVisible.top}px under the Back overlay',
        );
        tops[variant.name] = viewport.top;
      }

      expect(
        tops.values.toSet(),
        hasLength(1),
        reason:
            'BACK_CLEARANCE_RESERVATION_DEPENDS_ON_HEADER: the reservation '
            'differs by optional header content $tops',
      );
    });

    testWidgets('scrolled 200% interactive content keeps out of the real Back '
        'overlay', (tester) async {
      _configure(tester, const Size(393, 852), textScale: 2);
      final handle = tester.ensureSemantics();
      try {
        final fixture = _ClearanceStepFixture(
          eyebrow: 'Guided setup',
          header: const Text('Step 1 of 2', key: _headerKey),
          controlCount: 20,
        );
        final wizard = _Wizard(fixture);
        await wizard.mount(tester);

        final viewport = _scrollViewport(tester);
        final position = tester.state<ScrollableState>(_scrollables).position;
        var index = 0;
        while (index + 1 < fixture.controlCount &&
            tester.getRect(find.byKey(_controlKey(index + 1))).top -
                    viewport.top +
                    4 <=
                position.maxScrollExtent) {
          index++;
        }
        final control = find.byKey(_controlKey(index));
        final initial = tester.getRect(control);
        expect(
          initial.top - viewport.top + 4,
          lessThanOrEqualTo(position.maxScrollExtent),
          reason:
              'probe setup: ${position.maxScrollExtent}px of scroll range must '
              'reach the control at ${initial.top}px',
        );
        position.jumpTo(initial.top - viewport.top + 4);
        await tester.pumpAndSettle();

        final scrolled = tester.getRect(control);
        expect(
          scrolled.top,
          lessThanOrEqualTo(viewport.top),
          reason: 'probe setup: the control must reach the top of the viewport',
        );

        final back = _backRect(tester);
        final visible = Rect.fromLTRB(
          scrolled.left,
          math.max(scrolled.top, viewport.top),
          scrolled.right,
          math.min(scrolled.bottom, viewport.bottom),
        );
        expect(
          visible.top,
          greaterThanOrEqualTo(back.bottom),
          reason:
              'BACK_CLEARANCE_SCROLLED_OVERLAP: scrolled content paints '
              '${back.bottom - visible.top}px inside the Back overlay',
        );
        expect(
          tester.getSemantics(control),
          isSemantics(
            label: 'Option $index',
            isButton: true,
            hasTapAction: true,
          ),
        );

        await tester.tapAt(
          Offset(math.max(back.left, scrolled.left) + 8, viewport.top + 4),
        );
        await tester.pumpAndSettle();
        expect(
          fixture.controlTaps[index],
          1,
          reason:
              'BACK_CLEARANCE_SCROLLED_OVERLAP: the visible part of the scrolled '
              'control must receive its own tap',
        );
        expect(
          wizard.controller.currentStep.id,
          'second',
          reason:
              'BACK_CLEARANCE_SCROLLED_OVERLAP: the tap landed on the Back '
              'overlay instead of the control',
        );
      } finally {
        handle.dispose();
      }
    });

    for (final scenario in const [
      (size: Size(393, 360), textScale: 1.0, keyboardInset: 0.0),
      (size: Size(393, 852), textScale: 2.0, keyboardInset: 320.0),
      (size: Size(393, 852), textScale: 2.0, keyboardInset: 740.0),
    ]) {
      testWidgets('keeps the footer action reachable and Back to one owner at '
          '${scenario.size.width.toInt()}x${scenario.size.height.toInt()} '
          '${scenario.textScale}x with a ${scenario.keyboardInset.toInt()}px '
          'keyboard', (tester) async {
        _configure(
          tester,
          scenario.size,
          textScale: scenario.textScale,
          keyboardInset: scenario.keyboardInset,
        );
        final fixture = _ClearanceStepFixture(controlCount: 6);
        final wizard = _Wizard(fixture);
        await wizard.mount(tester);

        expect(tester.takeException(), isNull);
        expect(
          _scrollViewport(tester).top,
          greaterThanOrEqualTo(_backRect(tester).bottom),
          reason:
              'BACK_CLEARANCE_SHORT_IME_OVERLAP: the action viewport must '
              'stay below the real padded Back target',
        );
        expect(
          _popScopes,
          findsOneWidget,
          reason: 'the wizard keeps the single system Back owner',
        );

        await tester.scrollUntilVisible(
          find.byKey(_primaryKey),
          120,
          scrollable: _scrollables,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(_primaryKey).hitTestable(), findsOneWidget);
        await tester.tap(find.byKey(_primaryKey));
        await tester.pump();
        expect(fixture.primaryTaps, 1);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(OnboardingView.backButtonKey));
        await tester.pumpAndSettle();
        expect(wizard.controller.currentStep.id, 'first');
        expect(find.text('step first'), findsOneWidget);
        expect(
          find.byKey(OnboardingView.backButtonKey),
          findsNothing,
          reason: 'Back performed exactly one transition',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('keeps the short IME viewport below the real Back overlay '
        'when one action cannot fit in full', (tester) async {
      _configure(
        tester,
        const Size(393, 852),
        textScale: 2,
        keyboardInset: 772,
      );
      final fixture = _ClearanceStepFixture(controlCount: 6);
      final wizard = _Wizard(fixture);
      await wizard.mount(tester);

      final back = _backRect(tester);
      final viewport = _scrollViewport(tester);
      expect(tester.takeException(), isNull);
      expect(
        viewport.top,
        greaterThanOrEqualTo(back.bottom),
        reason:
            'BACK_CLEARANCE_SHORT_IME_OVERLAP: the scroll viewport starts '
            '${back.bottom - viewport.top}px under the Back overlay',
      );
      expect(
        viewport.height,
        lessThan(GuidedOnboardingShell.minActionHeight),
        reason:
            'probe setup: ${viewport.height}px of visible scroll viewport '
            'cannot contain one full '
            '${GuidedOnboardingShell.minActionHeight}px action',
      );

      Rect visibleContent(Finder finder) =>
          tester.getRect(finder).intersect(viewport);

      void expectNoUnderlay(String phase) {
        final targets = <Finder>[
          find.byKey(_primaryKey),
          for (var index = 0; index < fixture.controlCount; index++)
            find.byKey(_controlKey(index)),
        ];
        for (final target in targets) {
          final visible = visibleContent(target);
          if (visible.isEmpty) continue;
          expect(
            visible.top,
            greaterThanOrEqualTo(back.bottom),
            reason:
                'BACK_CLEARANCE_SHORT_IME_OVERLAP: $phase content paints '
                '${back.bottom - visible.top}px inside the Back overlay',
          );
        }
      }

      expectNoUnderlay('unscrolled');

      await tester.drag(_scrollables, const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expectNoUnderlay('scrolled');

      await tester.tapAt(Offset(viewport.center.dx, viewport.top + 2));
      await tester.pumpAndSettle();
      expect(
        wizard.controller.currentStep.id,
        'second',
        reason:
            'BACK_CLEARANCE_SHORT_IME_OVERLAP: a tap on the visible sliver of '
            'the viewport reached the Back overlay',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('pays no reservation when the step opts out', (tester) async {
      _configure(tester, const Size(393, 360));
      final fixture = _ClearanceStepFixture(reserveBackButtonSpace: false);
      final wizard = _Wizard(fixture);
      await wizard.mount(tester);

      expect(_scrollViewport(tester).top, 0);
      expect(tester.getRect(find.text(_title)).top, closeTo(12, 0.5));
    });

    testWidgets('keeps the reservation under an unbounded height parent', (
      tester,
    ) async {
      _configure(tester, const Size(393, 852));
      final fixture = _ClearanceStepFixture(controlCount: 3);
      final controller = _twoStepController(fixture);
      await controller.initialize();
      addTearDown(controller.dispose);
      controller.advance();
      await controller.whenIdle;

      await tester.pumpWidget(
        ShadApp(
          theme: buildDecentTheme(),
          home: SingleChildScrollView(
            child: fixture.build(controller, scaffold: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(find.byKey(_primaryKey), findsOneWidget);
      expect(
        _scrollViewport(tester).top,
        greaterThanOrEqualTo(GuidedOnboardingShell.backBandHeight),
        reason: 'the reservation still applies without a bounded height',
      );
    });

    for (final direction in TextDirection.values) {
      testWidgets('keeps the single-scroll footer at the trailing edge in '
          '${direction.name}', (tester) async {
        _configure(tester, const Size(393, 360));
        final fixture = _ClearanceStepFixture();
        final wizard = _Wizard(fixture);
        await wizard.mount(tester, textDirection: direction);

        final action = tester.getRect(find.byKey(_primaryKey));
        expect(action.height, greaterThanOrEqualTo(48));
        if (direction == TextDirection.ltr) {
          expect(action.right, closeTo(393 - 20, 0.5));
        } else {
          expect(action.left, closeTo(20, 0.5));
        }
      });
    }
  });
}
