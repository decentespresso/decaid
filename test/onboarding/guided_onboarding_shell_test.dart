import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_presentation.dart';
import 'package:reaprime/src/onboarding_feature/preview/guided_onboarding_fixtures.dart';
import 'package:reaprime/src/onboarding_feature/widgets/guided_onboarding_shell.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_cards.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_hero.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_progress_header.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const _primaryKey = Key('shell-primary-action');
const _heroKey = Key('shell-hero');
const _headerKey = Key('shell-header');
const _toolbarKey = Key('fixture-toolbar');
const _fixtureToolbarHeight = 150.0;

const _portraitTablet = Size(800, 1340);
const _landscapeTablet = Size(1280, 800);
const _phone = Size(393, 852);
const _desktop = Size(1440, 900);

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _host(
  Widget child, {
  double textScale = 1,
  double keyboardInset = 0,
  EdgeInsets safePadding = EdgeInsets.zero,
  Brightness brightness = Brightness.light,
}) {
  return ShadApp(
    theme: buildDecentTheme(brightness: brightness),
    home: Builder(
      builder: (context) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            viewInsets: EdgeInsets.only(bottom: keyboardInset),
            padding: safePadding,
          ),
          child: child,
        );
      },
    ),
  );
}

class _Harness {
  _Harness({
    this.heroBuilder,
    this.content,
    this.header,
    this.status,
    this.supportingCopy = const <Widget>[],
    this.withSecondary = false,
    this.eyebrow = 'Guided setup',
    this.reserveBackButtonSpace = true,
  });

  final Widget Function(BuildContext, OnboardingHeroVariant)? heroBuilder;
  final Widget? content;
  final Widget? header;
  final Widget? status;
  final List<Widget> supportingCopy;
  final bool withSecondary;
  final String? eyebrow;
  final bool reserveBackButtonSpace;

  int primaryTaps = 0;
  int secondaryTaps = 0;

  Widget build() {
    return GuidedOnboardingShell(
      semanticsLabel: 'Setup steps',
      eyebrow: eyebrow,
      title: 'Let us get started.',
      subtitle: 'A short setup for your machine, scale and skin.',
      header: header,
      heroBuilder: heroBuilder,
      supportingCopy: supportingCopy,
      content: content,
      status: status,
      reserveBackButtonSpace: reserveBackButtonSpace,
      primaryAction: AccessibleButton(
        label: 'Get Started',
        onTap: () => primaryTaps++,
        child: ShadButton(
          key: _primaryKey,
          onPressed: () => primaryTaps++,
          child: const Text('Get Started'),
        ),
      ),
      secondaryAction: withSecondary ? _secondaryButton(this) : null,
    );
  }
}

Widget _secondaryButton(_Harness harness) {
  return AccessibleButton(
    label: 'Not now',
    onTap: () => harness.secondaryTaps++,
    child: ShadButton.outline(
      key: const Key('shell-secondary-action'),
      height: 0,
      onPressed: () => harness.secondaryTaps++,
      child: const Text('Not now'),
    ),
  );
}

Finder _contentScrollable() {
  return find.descendant(
    of: find.byKey(GuidedOnboardingShell.contentScrollKey),
    matching: find.byType(Scrollable),
  );
}

Key? _focusedButtonKey() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  return context.findAncestorWidgetOfExactType<ShadButton>()?.key;
}

Widget _decorativeHero(BuildContext context, OnboardingHeroVariant variant) {
  return ColoredBox(key: _heroKey, color: DecentColors.teal);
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

Widget _fixtureFrame(Widget child) {
  return SafeArea(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          key: _toolbarKey,
          height: _fixtureToolbarHeight,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Visual preview - not the real setup flow'),
                SizedBox(height: 32),
              ],
            ),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

Future<OnboardingController> _denseStepListController() async {
  final controller = OnboardingController(
    steps: [
      for (final id in const [
        'preview-overview',
        'preview-choices',
        'preview-recovery',
      ])
        OnboardingStep(
          id: id,
          shouldShow: () async => true,
          builder: (_) => const SizedBox(),
        ),
    ],
  );
  await controller.initialize();
  addTearDown(controller.dispose);
  return controller;
}

Widget _denseContent() {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      for (var index = 1; index <= 6; index++)
        OnboardingChoiceCard(
          title: 'Dense card $index',
          description:
              'A representative paragraph of supporting copy that grows the '
              'content column enough to require scrolling.',
          onTap: () {},
        ),
    ],
  );
}

void main() {
  group('GuidedOnboardingShell layout', () {
    for (final size in const [_phone, _landscapeTablet]) {
      for (final direction in TextDirection.values) {
        testWidgets('keeps two-action footer geometry and reading order at '
            '${size.width.toInt()} ${direction.name}', (tester) async {
          _useViewport(tester, size);
          final harness = _Harness(withSecondary: true);
          await tester.pumpWidget(
            _host(
              Directionality(textDirection: direction, child: harness.build()),
            ),
          );
          await tester.pumpAndSettle();
          final primary = tester.getRect(find.byKey(_primaryKey));
          final secondary = tester.getRect(
            find.byKey(const Key('shell-secondary-action')),
          );
          final inset =
              20.0 +
              (size.width > GuidedOnboardingShell.defaultMaxContentWidth
                  ? (size.width -
                            GuidedOnboardingShell.defaultMaxContentWidth) /
                        2
                  : 0.0);
          if (size.width < GuidedOnboardingShell.compactActionsMaxWidth) {
            for (final button in [primary, secondary]) {
              expect(button.left, closeTo(inset, 0.5));
              expect(button.right, closeTo(size.width - inset, 0.5));
            }
            expect(secondary.top - primary.bottom, closeTo(12, 0.5));
          } else {
            expect(primary.top, closeTo(secondary.top, 0.5));
            expect(
              direction == TextDirection.ltr ? primary.left : primary.right,
              closeTo(
                direction == TextDirection.ltr ? inset : size.width - inset,
                0.5,
              ),
            );
            expect(
              direction == TextDirection.ltr
                  ? secondary.left - primary.right
                  : primary.left - secondary.right,
              closeTo(12, 0.5),
            );
          }
          expect(primary.height, greaterThanOrEqualTo(48));
          expect(secondary.height, greaterThanOrEqualTo(48));
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(_focusedButtonKey(), _primaryKey);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(_focusedButtonKey(), const Key('shell-secondary-action'));
          expect(tester.takeException(), isNull);
        });

        testWidgets('keeps secondary-only footer geometry at '
            '${size.width.toInt()} ${direction.name}', (tester) async {
          _useViewport(tester, size);
          final harness = _Harness();
          await tester.pumpWidget(
            _host(
              Directionality(
                textDirection: direction,
                child: GuidedOnboardingShell(
                  semanticsLabel: 'Secondary action preview',
                  title: 'Preview',
                  secondaryAction: _secondaryButton(harness),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final button = tester.getRect(
            find.byKey(const Key('shell-secondary-action')),
          );
          final inset =
              20.0 +
              (size.width > GuidedOnboardingShell.defaultMaxContentWidth
                  ? (size.width -
                            GuidedOnboardingShell.defaultMaxContentWidth) /
                        2
                  : 0.0);
          if (size.width < GuidedOnboardingShell.compactActionsMaxWidth) {
            expect(button.left, closeTo(inset, 0.5));
            expect(button.right, closeTo(size.width - inset, 0.5));
          } else {
            expect(
              direction == TextDirection.ltr ? button.left : button.right,
              closeTo(
                direction == TextDirection.ltr ? inset : size.width - inset,
                0.5,
              ),
            );
            expect(button.width, lessThan(size.width - 2 * inset - 1));
          }
          expect(button.height, greaterThanOrEqualTo(48));
          await tester.tap(find.byKey(const Key('shell-secondary-action')));
          await tester.pump();
          expect(harness.secondaryTaps, 1);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('stacks a compact hero above the copy at 800x1340 portrait', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      final hero = tester.getRect(find.byKey(_heroKey));
      final title = tester.getRect(find.text('Let us get started.'));
      expect(hero.bottom, lessThanOrEqualTo(title.top));
      expect(hero.width, greaterThan(title.width));
      expect(hero.height, greaterThan(100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('splits into a wider content column at 1280x800 landscape', (
      tester,
    ) async {
      _useViewport(tester, _landscapeTablet);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      final hero = tester.getRect(find.byKey(_heroKey));
      final title = tester.getRect(find.text('Let us get started.'));
      expect(hero.right, lessThanOrEqualTo(title.left));
      expect(hero.width, greaterThan(100));
      expect(hero.height, greaterThan(100));
      expect(title.width, greaterThan(hero.width));
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders a 393x852 phone viewport without overflow', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      expect(find.text('Let us get started.'), findsOneWidget);
      expect(find.byKey(_primaryKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('caps the content width on a desktop window', (tester) async {
      _useViewport(tester, _desktop);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      final title = tester.getRect(find.text('Let us get started.'));
      expect(
        title.width,
        lessThanOrEqualTo(GuidedOnboardingShell.defaultMaxContentWidth),
      );
      expect(tester.getTopLeft(find.byKey(_heroKey)).dx, lessThan(title.left));
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders the header slot above the media and copy', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        header: const Text('Step 1 of 3', key: _headerKey),
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      expect(
        tester.getRect(find.byKey(_headerKey)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byKey(_heroKey)).top),
      );
      expect(
        tester.getRect(find.byKey(_headerKey)).bottom,
        lessThanOrEqualTo(tester.getRect(find.text('Let us get started.')).top),
      );
    });
  });

  group('GuidedOnboardingShell accessibility', () {
    testWidgets('reserves a top band for the existing back owner', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);

      await tester.pumpWidget(_host(_Harness().build()));
      await tester.pumpAndSettle();
      final reserved = tester.getTopLeft(find.text('Guided setup')).dy;

      await tester.pumpWidget(
        _host(_Harness(reserveBackButtonSpace: false).build()),
      );
      await tester.pumpAndSettle();
      final unreserved = tester.getTopLeft(find.text('Guided setup')).dy;

      expect(reserved, greaterThan(unreserved + 40));
      expect(unreserved, lessThan(48));
    });

    testWidgets('does not add a back control of its own', (tester) async {
      _useViewport(tester, _portraitTablet);

      await tester.pumpWidget(
        _host(_Harness(heroBuilder: _decorativeHero).build()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PopScope), findsNothing);
      expect(find.text('Back'), findsNothing);
    });

    testWidgets('labels the shell region for screen readers', (tester) async {
      _useViewport(tester, _phone);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        _host(_Harness(heroBuilder: _decorativeHero).build()),
      );
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Setup steps'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('omits the eyebrow strip when no eyebrow is supplied', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);

      await tester.pumpWidget(
        _host(_Harness(eyebrow: null, heroBuilder: _decorativeHero).build()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Let us get started.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps a secondary action reachable below the primary', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        supportingCopy: const [Text('Supporting copy for this step.')],
        withSecondary: true,
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      expect(find.text('Supporting copy for this step.'), findsOneWidget);
      final primary = tester.getRect(find.byKey(_primaryKey));
      final secondary = tester.getRect(
        find.byKey(const Key('shell-secondary-action')),
      );
      expect(secondary.top, greaterThanOrEqualTo(primary.bottom));
      await tester.tap(find.byKey(const Key('shell-secondary-action')));
      await tester.pump();
      expect(harness.secondaryTaps, 1);
      expect(harness.primaryTaps, 0);
    });

    testWidgets('keeps footer actions at least 48 logical pixels tall', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        withSecondary: true,
      );

      await tester.pumpWidget(_host(harness.build(), textScale: 2));
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byKey(_primaryKey)).height,
        greaterThanOrEqualTo(48),
      );
      expect(
        tester.getSize(find.byKey(const Key('shell-secondary-action'))).height,
        greaterThanOrEqualTo(48),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('moves keyboard focus through the actions in reading order', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        withSecondary: true,
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_focusedButtonKey(), _primaryKey);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_focusedButtonKey(), const Key('shell-secondary-action'));
    });
  });

  group('GuidedOnboardingShell reachability', () {
    testWidgets(
      'keeps the primary action tappable at 200% text on accepted breakpoints',
      (tester) async {
        for (final size in const [
          _portraitTablet,
          _landscapeTablet,
          _phone,
          _desktop,
        ]) {
          _useViewport(tester, size);
          final harness = _Harness(
            heroBuilder: _decorativeHero,
            content: _denseContent(),
          );

          await tester.pumpWidget(_host(harness.build(), textScale: 2));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull, reason: 'overflow at $size');
          await tester.scrollUntilVisible(
            find.byKey(_primaryKey),
            240,
            scrollable: _contentScrollable(),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(_primaryKey));
          await tester.pump();
          expect(harness.primaryTaps, 1, reason: 'tap at $size');
          expect(tester.takeException(), isNull, reason: 'overflow at $size');
        }
      },
    );

    testWidgets('scales step copy with the accessibility text setting', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();
      final base = tester.getRect(find.text('Let us get started.')).height;

      await tester.pumpWidget(_host(harness.build(), textScale: 2));
      await tester.pumpAndSettle();
      final scaled = tester.getRect(find.text('Let us get started.')).height;

      expect(scaled, greaterThan(base * 1.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps the primary action tappable with the keyboard open', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        content: _denseContent(),
      );

      await tester.pumpWidget(
        _host(harness.build(), textScale: 2, keyboardInset: 320),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(_primaryKey),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();

      final footer = tester.getRect(
        find.byKey(GuidedOnboardingShell.footerKey),
      );
      expect(footer.bottom, lessThanOrEqualTo(_phone.height - 320 + 0.5));
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolls actions into reach on a short viewport', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        content: _denseContent(),
      );

      await tester.pumpWidget(
        _host(harness.build(), textScale: 2, keyboardInset: 200),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(_primaryKey),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();

      final action = tester.getRect(find.byKey(_primaryKey));
      expect(action.bottom, lessThanOrEqualTo(_phone.height - 200 + 0.5));
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pins the footer below the scrolling content', (tester) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        content: _denseContent(),
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      final content = tester.getRect(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
      );
      final footer = tester.getRect(
        find.byKey(GuidedOnboardingShell.footerKey),
      );
      expect(footer.top, greaterThanOrEqualTo(content.bottom - 0.5));

      await tester.drag(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
        const Offset(0, -4000),
      );
      await tester.pumpAndSettle();

      final lastCard = tester.getRect(find.text('Dense card 6'));
      expect(lastCard.bottom, lessThanOrEqualTo(footer.top + 0.5));
      expect(lastCard.bottom, greaterThan(content.top));
    });

    testWidgets('keeps a very short viewport usable at 200% text', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        header: const Text('Step 1 of 3', key: _headerKey),
        content: _denseContent(),
      );

      await tester.pumpWidget(
        _host(harness.build(), textScale: 2, keyboardInset: 740),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(_primaryKey),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('brings the scaled footer into reach by scrolling, not by '
        'pinning it over the content', (tester) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        header: const Text('Step 1 of 3', key: _headerKey),
        content: _denseContent(),
        withSecondary: true,
      );

      await tester.pumpWidget(_host(harness.build(), textScale: 2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.byKey(_primaryKey),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_primaryKey).hitTestable(), findsOneWidget);
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);

      await tester.scrollUntilVisible(
        find.byKey(_headerKey),
        -240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_headerKey).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolls the header with the content when the viewport is '
        'short', (tester) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        header: const Text('Step 1 of 3', key: _headerKey),
        content: _denseContent(),
      );

      await tester.pumpWidget(
        _host(harness.build(), textScale: 2, keyboardInset: 740),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(GuidedOnboardingShell.contentScrollKey),
          matching: find.byKey(_headerKey),
        ),
        findsOneWidget,
        reason: 'a pinned header steals the few usable rows',
      );
      final viewport = tester.getRect(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
      );
      await tester.drag(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
        const Offset(0, -240),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(_headerKey)).top,
        lessThan(viewport.top),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shrink-wraps when the parent leaves the height unbounded', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final harness = _Harness(heroBuilder: _decorativeHero);

      await tester.pumpWidget(
        ShadApp(
          theme: buildDecentTheme(),
          home: SingleChildScrollView(child: harness.build()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Let us get started.'), findsOneWidget);
      expect(find.byKey(_primaryKey), findsOneWidget);
    });

    testWidgets('scrolls dense content instead of clipping it', (tester) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        content: _denseContent(),
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      final content = tester.getRect(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
      );
      expect(
        tester.getRect(find.text('Dense card 6')).top,
        greaterThan(content.bottom),
      );

      await tester.scrollUntilVisible(
        find.text('Dense card 6'),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getRect(find.text('Dense card 6')).bottom,
        lessThanOrEqualTo(content.bottom + 0.5),
      );
    });
  });

  group('GuidedOnboardingShell fallback and theme', () {
    testWidgets('renders with no hero artwork and keeps the action working', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);
      final harness = _Harness(
        heroBuilder: (context, variant) => OnboardingHero(variant: variant),
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      expect(find.byKey(OnboardingHero.fallbackKey), findsOneWidget);
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders unloadable artwork without removing actions', (
      tester,
    ) async {
      _useViewport(tester, _portraitTablet);
      final harness = _Harness(
        heroBuilder: (context, variant) => OnboardingHero(
          variant: variant,
          art: const OnboardingHeroArt(
            portraitAsset: 'assets/onboarding/does-not-exist-portrait.webp',
            wideAsset: 'assets/onboarding/does-not-exist-wide.webp',
            semanticsLabel: 'Missing reference photograph',
          ),
        ),
      );

      await tester.pumpWidget(_host(harness.build()));
      await tester.pumpAndSettle();

      expect(find.byKey(OnboardingHero.fallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(_primaryKey));
      await tester.pump();
      expect(harness.primaryTaps, 1);
    });

    testWidgets('renders in the dark theme', (tester) async {
      _useViewport(tester, _phone);
      final harness = _Harness(
        heroBuilder: _decorativeHero,
        content: _denseContent(),
        status: const Text('Backups stay on this device.'),
      );

      await tester.pumpWidget(
        _host(harness.build(), brightness: Brightness.dark),
      );
      await tester.pumpAndSettle();

      expect(find.text('Let us get started.'), findsOneWidget);
      expect(find.text('Backups stay on this device.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('GuidedOnboardingShell usable body', () {
    testWidgets(
      'keeps a usable body under a fixture toolbar and a dense step list at '
      '1280x800',
      (tester) async {
        _useViewport(tester, _landscapeTablet);
        final controller = await _denseStepListController();
        final harness = _Harness(
          heroBuilder: _decorativeHero,
          header: OnboardingProgressHeader(
            controller: controller,
            showStepList: true,
          ),
          content: _denseContent(),
          status: const Text('One choice is still open'),
          withSecondary: true,
        );

        await tester.pumpWidget(
          _host(
            _fixtureFrame(harness.build()),
            safePadding: const EdgeInsets.only(top: 24, bottom: 48),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byKey(_toolbarKey)).height,
          _fixtureToolbarHeight,
        );

        final viewport = tester.getRect(
          find.byKey(GuidedOnboardingShell.contentScrollKey),
        );
        final hero = tester.getRect(find.byKey(_heroKey));

        expect(
          viewport.height,
          greaterThanOrEqualTo(200),
          reason: 'a pinned dense header left no usable body',
        );
        expect(
          hero.height,
          greaterThanOrEqualTo(120),
          reason: 'the photograph collapsed to a strip',
        );

        await tester.drag(
          find.byKey(GuidedOnboardingShell.contentScrollKey),
          const Offset(0, -2000),
        );
        await tester.pumpAndSettle();

        final lastCard = tester.getRect(find.text('Dense card 6'));
        expect(lastCard.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
        expect(lastCard.top, greaterThanOrEqualTo(viewport.top - 0.5));
        final status = tester.getRect(find.text('One choice is still open'));
        expect(status.top, greaterThanOrEqualTo(viewport.top - 0.5));
        expect(status.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));

        await tester.tap(find.byKey(_primaryKey));
        await tester.pump();
        expect(harness.primaryTaps, 1);
        expect(tester.takeException(), isNull);
      },
    );

    for (final scale in const [1.0, 2.0]) {
      testWidgets('keeps the dense preview usable on a 393x852 phone at '
          '${scale}x text', (tester) async {
        _useViewport(tester, _phone);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(
          const GuidedOnboardingFixture(
            kind: GuidedOnboardingFixtureKind.dense,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final viewport = tester.getRect(
          find.byKey(GuidedOnboardingShell.contentScrollKey),
        );
        final hero = tester.getRect(
          find.byKey(GuidedOnboardingShell.heroSlotKey),
        );

        expect(
          viewport.height,
          greaterThanOrEqualTo(200),
          reason: 'a pinned dense header left no usable body',
        );
        expect(
          hero.height,
          greaterThanOrEqualTo(120),
          reason: 'the photograph collapsed to a strip',
        );

        await tester.drag(
          find.byKey(GuidedOnboardingShell.contentScrollKey),
          const Offset(0, -4000),
        );
        await tester.pumpAndSettle();

        final lastCard = tester.getRect(find.text('Machine'));
        expect(lastCard.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
        final status = tester.getRect(find.text('One choice is still open'));
        expect(status.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));

        await tester.scrollUntilVisible(
          find.text('Continue'),
          240,
          scrollable: _contentScrollable(),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue'));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Guided onboarding preview fixtures', () {
    testWidgets('labels every fixture as visual only in light and dark', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      for (final kind in GuidedOnboardingFixtureKind.values) {
        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            GuidedOnboardingFixture(kind: kind, brightness: brightness),
          );
          await tester.pumpAndSettle();

          expect(
            find.text(GuidedOnboardingFixture.previewLabel),
            findsOneWidget,
            reason: '${kind.name} ${brightness.name}',
          );
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('exposes button semantics and 48px targets in dense preview', (
      tester,
    ) async {
      _useViewport(tester, _phone);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.dense),
      );
      await tester.pumpAndSettle();

      final cards = find.byType(OnboardingChoiceCard);
      expect(cards, findsWidgets);
      for (var index = 0; index < tester.widgetList(cards).length; index++) {
        expect(
          tester.getSize(cards.at(index)).height,
          greaterThanOrEqualTo(48),
        );
      }
      expect(find.bySemanticsLabel(RegExp('Espresso scale')), findsWidgets);
      expect(
        tester.getSize(find.byType(ShadButton).first).height,
        greaterThanOrEqualTo(48),
      );
      final actions = find.descendant(
        of: find.byKey(GuidedOnboardingShell.footerKey),
        matching: find.byType(ShadButton),
      );
      expect(actions, findsNWidgets(2));
      for (var index = 0; index < 2; index++) {
        expect(
          tester.getSize(actions.at(index)).height,
          greaterThanOrEqualTo(48),
        );
      }
      handle.dispose();
    });

    testWidgets('renders the dense preview at 200% text on a 393x852 phone '
        'without clipping the header or the actions', (tester) async {
      _useViewport(tester, _phone);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        const GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.dense),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(OnboardingProgressHeader.progressKey), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Continue'),
        240,
        scrollable: _contentScrollable(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Continue').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.drag(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
        const Offset(0, 4000),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(OnboardingProgressHeader.progressKey).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolls dense preview content', (tester) async {
      _useViewport(tester, _phone);
      await tester.pumpWidget(
        GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.dense),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byKey(GuidedOnboardingShell.contentScrollKey),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Guided onboarding informational readability', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders noninteractive choice cards at full strength in the '
          '${brightness.name} theme', (tester) async {
        _useViewport(tester, _landscapeTablet);
        final handle = tester.ensureSemantics();

        await tester.pumpWidget(
          GuidedOnboardingFixture(
            kind: GuidedOnboardingFixtureKind.dense,
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();

        final scheme = _scheme(brightness);
        final status = find.widgetWithText(OnboardingChoiceCard, 'Skin');

        expect(
          find.descendant(of: status, matching: find.byType(ShadButton)),
          findsNothing,
          reason: '${brightness.name} informational card stayed a button',
        );
        expect(
          _opacitiesWithin(tester, status),
          everyElement(1.0),
          reason: '${brightness.name} informational card is faded',
        );
        expect(
          _paintedColor(
            tester,
            find.descendant(of: status, matching: find.text('Skin')),
          ),
          scheme.cardForeground,
        );
        expect(
          _paintedColor(
            tester,
            find.descendant(
              of: status,
              matching: find.text('Pick the layout used for the home screen.'),
            ),
          ),
          scheme.cardForeground,
        );
        expect(
          tester.getSemantics(status),
          isSemantics(
            label: 'Skin. Pick the layout used for the home screen.',
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasSelectedState: true,
            isSelected: false,
          ),
        );
        expect(
          tester
              .getSemantics(status)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse,
        );

        final selected = find.widgetWithText(
          OnboardingChoiceCard,
          'Espresso scale',
        );
        expect(
          find.descendant(of: selected, matching: find.byType(ShadButton)),
          findsNothing,
        );
        expect(_opacitiesWithin(tester, selected), everyElement(1.0));
        expect(
          tester.getSemantics(selected),
          isSemantics(hasSelectedState: true, isSelected: true),
        );

        for (final card in [status, selected]) {
          expect(tester.getSize(card).height, greaterThanOrEqualTo(48));
        }
        handle.dispose();
      });
    }

    testWidgets('keeps an interactive choice card actionable', (tester) async {
      _useViewport(tester, _phone);
      var taps = 0;

      await tester.pumpWidget(
        _host(
          OnboardingChoiceCard(
            title: 'Espresso scale',
            description: 'Pair a compatible scale to read shot weight.',
            onTap: () => taps++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ShadButton), findsOneWidget);
      await tester.tap(find.byType(ShadButton));
      await tester.pump();
      expect(taps, 1);
    });
  });
}
