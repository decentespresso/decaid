import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_presentation.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_progress_header.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

OnboardingStep _step(
  String id, {
  bool visible = true,
  bool required = true,
  OnboardingStepNavigation navigation = OnboardingStepNavigation.revisitSafe,
}) {
  return OnboardingStep(
    id: id,
    shouldShow: () async => visible,
    builder: (_) => const SizedBox(),
    isRequired: required,
    navigation: navigation,
  );
}

Future<OnboardingController> _controller(List<OnboardingStep> steps) async {
  final controller = OnboardingController(steps: steps);
  await controller.initialize();
  return controller;
}

Widget _host(
  OnboardingController controller, {
  bool showStepList = false,
  double textScale = 1,
  double width = 420,
  Brightness brightness = Brightness.light,
}) {
  return ShadApp(
    theme: buildDecentTheme(brightness: brightness),
    home: Builder(
      builder: (context) {
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: OnboardingProgressHeader(
                controller: controller,
                showStepList: showStepList,
              ),
            ),
          ),
        );
      },
    ),
  );
}

Finder _rowFinder(String stepId) =>
    find.byKey(OnboardingProgressHeader.stepRowKey(stepId));

Finder _rowAction(String stepId) =>
    find.descendant(of: _rowFinder(stepId), matching: find.byType(ShadButton));

ShadButton _rowButton(WidgetTester tester, String stepId) {
  return tester.widget<ShadButton>(_rowAction(stepId));
}

Iterable<double> _opacitiesWithin(WidgetTester tester, Finder of) {
  return tester
      .widgetList<Opacity>(
        find.descendant(of: of, matching: find.byType(Opacity)),
      )
      .map((widget) => widget.opacity);
}

Color? _paintedColor(WidgetTester tester, Finder text) {
  return tester.renderObject<RenderParagraph>(text).text.style?.color;
}

DecentColorScheme _scheme(Brightness brightness) {
  return brightness == Brightness.light
      ? const DecentColorScheme.light()
      : const DecentColorScheme.dark();
}

void main() {
  group('OnboardingProgressHeader position', () {
    testWidgets('counts only the controller active steps', (tester) async {
      final controller = await _controller([
        _step('alpha'),
        _step('beta', visible: false),
        _step('gamma'),
      ]);
      expect(controller.activeStepIds, ['alpha', 'gamma']);

      await tester.pumpWidget(_host(controller));
      await tester.pumpAndSettle();

      expect(find.text('Step 1 of 2'), findsOneWidget);
      expect(find.textContaining('of 3'), findsNothing);

      await controller.advance();
      await tester.pumpAndSettle();
      expect(find.text('Step 2 of 2'), findsOneWidget);

      final progress = tester.widget<ShadProgress>(
        find.byKey(OnboardingProgressHeader.progressKey),
      );
      expect(progress.value, 1.0);
    });

    testWidgets('renders a single active step without inventing a count', (
      tester,
    ) async {
      final controller = await _controller([_step('only')]);

      await tester.pumpWidget(_host(controller));
      await tester.pumpAndSettle();

      expect(find.text('Step 1 of 1'), findsOneWidget);
    });

    testWidgets('announces progress for screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      final controller = await _controller([
        _step('alpha'),
        _step('beta'),
        _step('gamma'),
      ]);
      await controller.advance();

      await tester.pumpWidget(_host(controller));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.byKey(OnboardingProgressHeader.progressKey)),
        isSemantics(label: 'Setup progress', value: 'Step 2 of 3'),
      );
      handle.dispose();
    });
  });

  group('OnboardingProgressHeader step list', () {
    testWidgets('marks statuses from the controller', (tester) async {
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
        _step('devices'),
      ]);
      await controller.advance();

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      expect(controller.currentStepId, 'account');
      expect(controller.statusOf('welcome'), OnboardingStepStatus.completed);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Viewed'), findsOneWidget);
      expect(find.text('Not started'), findsOneWidget);
      expect(find.text('Current'), findsOneWidget);
    });

    testWidgets('shows skipped steps truthfully', (tester) async {
      final controller = await _controller([
        _step('welcome'),
        _step('optional', required: false),
        _step('devices'),
      ]);
      await controller.advance();
      await controller.skipCurrent();
      expect(controller.currentStepId, 'devices');

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      expect(find.text('Skipped'), findsOneWidget);
      expect(find.text('Step 3 of 3'), findsOneWidget);
    });

    testWidgets('disables a forbidden jump without moving the wizard', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
        _step('devices'),
      ]);
      await controller.advance();

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      final forbidden = controller.canGoToStepId('devices');
      expect(forbidden, isFalse);
      expect(_rowAction('devices'), findsNothing);
      expect(
        tester.getSemantics(_rowFinder('devices')),
        isSemantics(hasEnabledState: true, isEnabled: false),
      );
      expect(
        tester
            .getSemantics(_rowFinder('devices'))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
      );

      await tester.tap(_rowFinder('devices'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(controller.currentStepId, 'account');
      handle.dispose();
    });

    testWidgets('routes a permitted jump through the controller', (
      tester,
    ) async {
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
        _step('devices'),
      ]);
      await controller.advance();
      expect(controller.canGoToStepId('welcome'), isTrue);

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      expect(_rowAction('welcome'), findsOneWidget);
      expect(_rowButton(tester, 'welcome').enabled, isTrue);
      await tester.tap(_rowFinder('welcome'));
      await tester.pumpAndSettle();
      expect(controller.currentStepId, 'welcome');
      expect(controller.statusOf('account'), OnboardingStepStatus.viewed);
    });

    testWidgets('hides the list when the caller does not ask for it', (
      tester,
    ) async {
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
      ]);

      await tester.pumpWidget(_host(controller));
      await tester.pumpAndSettle();

      expect(
        find.byKey(OnboardingProgressHeader.stepRowKey('account')),
        findsNothing,
      );
    });

    testWidgets('renders no back affordance', (tester) async {
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
      ]);

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      expect(find.byType(PopScope), findsNothing);
      expect(find.text('Back'), findsNothing);
    });

    testWidgets('shows readable labels for unmigrated step ids', (
      tester,
    ) async {
      final controller = await _controller([
        _step('experimentalStep'),
        _step('account'),
      ]);

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();

      expect(find.text('Experimental Step'), findsOneWidget);
    });
  });

  group('OnboardingProgressHeader container reuse', () {
    testWidgets('rebinds its streams to a replacement controller', (
      tester,
    ) async {
      final first = await _controller([
        _step('alpha'),
        _step('beta', visible: false),
        _step('gamma'),
      ]);
      final second = await _controller([
        _step('one'),
        _step('two'),
        _step('three'),
      ]);

      await tester.pumpWidget(_host(first));
      await tester.pumpAndSettle();
      expect(find.text('Step 1 of 2'), findsOneWidget);

      await tester.pumpWidget(_host(second));
      await tester.pumpAndSettle();
      expect(find.text('Step 1 of 3'), findsOneWidget);

      await second.advance();
      await tester.pumpAndSettle();
      expect(find.text('Step 2 of 3'), findsOneWidget);

      await first.advance();
      await tester.pumpAndSettle();
      expect(
        find.text('Step 2 of 3'),
        findsOneWidget,
        reason: 'the replaced controller no longer drives the header',
      );
    });

    testWidgets('cancels its streams when disposed', (tester) async {
      final controller = await _controller([_step('alpha'), _step('beta')]);

      await tester.pumpWidget(_host(controller));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
      await controller.advance();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });

  group('OnboardingProgressHeader readability', () {
    for (final brightness in Brightness.values) {
      testWidgets(
        'renders inert step labels and statuses at full strength in the '
        '${brightness.name} theme',
        (tester) async {
          final controller = await _controller([
            _step('welcome'),
            _step('account'),
            _step('devices'),
          ]);
          await controller.advance();

          await tester.pumpWidget(
            _host(controller, showStepList: true, brightness: brightness),
          );
          await tester.pumpAndSettle();

          final scheme = _scheme(brightness);
          for (final stepId in const ['account', 'devices']) {
            final row = _rowFinder(stepId);
            expect(
              find.descendant(of: row, matching: find.byType(ShadButton)),
              findsNothing,
              reason: '${brightness.name} $stepId row stayed a button',
            );
            expect(
              _opacitiesWithin(tester, row),
              everyElement(1.0),
              reason: '${brightness.name} $stepId row is faded',
            );

            final label = _paintedColor(
              tester,
              find.descendant(
                of: row,
                matching: find.text(onboardingStepLabel(stepId)),
              ),
            );
            expect(
              label,
              scheme.foreground,
              reason: '${brightness.name} $stepId label',
            );
            expect(label?.a, 1.0);
          }

          expect(
            _paintedColor(
              tester,
              find.descendant(
                of: _rowFinder('devices'),
                matching: find.text('Not started'),
              ),
            ),
            scheme.mutedForeground,
          );
          expect(
            _paintedColor(
              tester,
              find.descendant(
                of: _rowFinder('account'),
                matching: find.text('Current'),
              ),
            ),
            scheme.primary,
          );
        },
      );
    }
  });

  group('OnboardingProgressHeader scaling', () {
    testWidgets('keeps 48px step rows and grows them with text', (
      tester,
    ) async {
      final controller = await _controller([
        _step('welcome'),
        _step('account'),
      ]);

      await tester.pumpWidget(_host(controller, showStepList: true));
      await tester.pumpAndSettle();
      final normal = tester.getSize(
        find.byKey(OnboardingProgressHeader.stepRowKey('welcome')),
      );
      expect(normal.height, greaterThanOrEqualTo(48));

      await tester.pumpWidget(
        _host(controller, showStepList: true, textScale: 2),
      );
      await tester.pumpAndSettle();
      final scaled = tester.getSize(
        find.byKey(OnboardingProgressHeader.stepRowKey('welcome')),
      );
      expect(scaled.height, greaterThan(normal.height));
      expect(tester.takeException(), isNull);
    });

    testWidgets('wraps long labels at 200% text instead of truncating', (
      tester,
    ) async {
      final controller = await _controller([
        _step('nearby-devices-and-bluetooth-setup'),
        _step('account'),
      ]);

      await tester.pumpWidget(
        _host(controller, showStepList: true, textScale: 2, width: 320),
      );
      await tester.pumpAndSettle();

      final label = tester.widget<Text>(
        find.text('Nearby devices and bluetooth setup'),
      );
      expect(label.overflow, isNull);
      expect(label.maxLines, isNull);
      expect(
        tester.getSize(find.text('Nearby devices and bluetooth setup')).height,
        greaterThan(40),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
