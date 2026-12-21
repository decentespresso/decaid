import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_presentation.dart';
import 'package:reaprime/src/onboarding_feature/widgets/guided_onboarding_shell.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_hero.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const _splitShell = Size(1280, 800);
const _stackedShell = Size(800, 1340);

OnboardingHeroArt get _welcomeArt => onboardingPresentationFor('welcome')!.art!;

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _host(Widget child, {Size? heroSize}) {
  return ShadApp(
    theme: buildDecentTheme(),
    home: Center(
      child: SizedBox(
        width: heroSize?.width ?? 400,
        height: heroSize?.height ?? 240,
        child: child,
      ),
    ),
  );
}

void main() {
  group('OnboardingHero artwork selection', () {
    testWidgets('compact banners use the wide artwork and wide focal point', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          OnboardingHero(variant: OnboardingHeroVariant.wide, art: _welcomeArt),
        ),
      );
      await tester.pump();

      final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
      expect((image.image as AssetImage).assetName, _welcomeArt.wideAsset);
      expect(image.alignment, _welcomeArt.wideFocalPoint);
      expect(image.fit, BoxFit.cover);
    });

    testWidgets('tall split photos use the portrait artwork and focal point', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          OnboardingHero(
            variant: OnboardingHeroVariant.portrait,
            art: _welcomeArt,
          ),
          heroSize: const Size(420, 520),
        ),
      );
      await tester.pump();

      final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
      expect((image.image as AssetImage).assetName, _welcomeArt.portraitAsset);
      expect(image.alignment, _welcomeArt.portraitFocalPoint);
    });

    testWidgets('describes the photograph for screen readers', (tester) async {
      await tester.pumpWidget(
        _host(
          OnboardingHero(variant: OnboardingHeroVariant.wide, art: _welcomeArt),
        ),
      );
      await tester.pump();

      final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
      expect(image.semanticLabel, _welcomeArt.semanticsLabel);
    });

    testWidgets('shell gives stacked layouts the wide photo variant', (
      tester,
    ) async {
      _useViewport(tester, _stackedShell);
      await tester.pumpWidget(_shellHost());
      await tester.pumpAndSettle();

      final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
      expect((image.image as AssetImage).assetName, _welcomeArt.wideAsset);
      await _expectLoadedHero(tester);
    });

    testWidgets('shell gives split layouts the portrait photo variant', (
      tester,
    ) async {
      _useViewport(tester, _splitShell);
      await tester.pumpWidget(_shellHost());
      await tester.pumpAndSettle();

      final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
      expect((image.image as AssetImage).assetName, _welcomeArt.portraitAsset);
      await _expectLoadedHero(tester);
    });

    testWidgets(
      'shell gives a landscape shell at 200% text the wide photo variant',
      (tester) async {
        _useViewport(tester, _splitShell);
        await tester.pumpWidget(_shellHost(textScale: 2));
        await tester.pumpAndSettle();

        final hero = tester.getRect(
          find.byKey(GuidedOnboardingShell.heroSlotKey),
        );
        final title = tester.getRect(find.text('Let us get started.'));
        expect(
          hero.bottom,
          lessThanOrEqualTo(title.top),
          reason: 'large text renders the compact banner above the copy',
        );

        final image = tester.widget<Image>(find.byKey(OnboardingHero.imageKey));
        expect((image.image as AssetImage).assetName, _welcomeArt.wideAsset);
      },
    );
  });

  group('OnboardingHero fallback', () {
    testWidgets('missing metadata keeps an accessible fallback', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        _host(const OnboardingHero(variant: OnboardingHeroVariant.wide)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(OnboardingHero.fallbackKey), findsOneWidget);
      expect(find.text(OnboardingHero.defaultFallbackLabel), findsOneWidget);
      expect(
        find.bySemanticsLabel(OnboardingHero.defaultFallbackLabel),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('unloadable artwork falls back with a readable description', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const OnboardingHero(
            variant: OnboardingHeroVariant.portrait,
            art: OnboardingHeroArt(
              portraitAsset: 'assets/onboarding/missing-portrait.webp',
              wideAsset: 'assets/onboarding/missing-wide.webp',
              semanticsLabel: 'Reference photograph of a DE1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(OnboardingHero.fallbackKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Onboarding presentation metadata', () {
    test('welcome artwork follows the v31 stepImages reference', () {
      final art = _welcomeArt;
      expect(art.portraitAsset, contains('welcome-portrait'));
      expect(art.wideAsset, contains('welcome-wide'));
      expect(art.semanticsLabel, 'White DE1 on a sunlit wooden table');
      expect(art.portraitFocalPoint, Alignment.center);
      expect(art.wideFocalPoint.x, closeTo(0.1, 0.001));
      expect(art.wideFocalPoint.y, closeTo(0.04, 0.001));
      expect(art.assetFor(OnboardingHeroVariant.wide), art.wideAsset);
      expect(art.assetFor(OnboardingHeroVariant.portrait), art.portraitAsset);
    });

    test('converts v31 object-position percentages to alignment', () {
      expect(onboardingFocalPointFromPercent(50, 50), Alignment.center);
      expect(onboardingFocalPointFromPercent(80, 75).x, closeTo(0.6, 0.001));
      expect(onboardingFocalPointFromPercent(80, 75).y, closeTo(0.5, 0.001));
    });

    test('fallback step labels stay readable for unmigrated ids', () {
      expect(onboardingStepLabel('experimentalStep'), 'Experimental Step');
      expect(onboardingStepLabel('new-nearby_devices'), 'New nearby devices');
      expect(onboardingStepLabel('welcome'), 'Welcome');
      expect(onboardingStepLabel('scan'), isNot('scan'));
    });

    test('step status labels are presentation language', () {
      expect(onboardingStepStatusLabel('completed'), 'Completed');
      expect(onboardingStepStatusLabel('skipped'), 'Skipped');
      expect(onboardingStepStatusLabel('eligible'), 'Not started');
      expect(onboardingStepStatusLabel('viewed'), 'Viewed');
      expect(onboardingStepStatusLabel('blocked'), 'Blocked');
      expect(onboardingStepStatusLabel('failed'), 'Needs attention');
    });
  });
}

Future<void> _expectLoadedHero(WidgetTester tester) async {
  final finder = find.byKey(OnboardingHero.imageKey);
  final image = tester.widget<Image>(finder);
  await tester.runAsync(
    () => precacheImage(image.image, tester.element(finder)),
  );
  await tester.pumpAndSettle();
  final rawImage = tester.widget<RawImage>(
    find.descendant(of: finder, matching: find.byType(RawImage)),
  );
  expect(rawImage.image, isNotNull);
  expect(find.byKey(OnboardingHero.fallbackKey), findsNothing);
  expect(tester.takeException(), isNull);
}

Widget _shellHost({double textScale = 1}) {
  return ShadApp(
    theme: buildDecentTheme(),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: GuidedOnboardingShell(
          semanticsLabel: 'Guided setup',
          title: 'Let us get started.',
          heroBuilder: (context, variant) =>
              OnboardingHero(variant: variant, art: _welcomeArt),
          primaryAction: ShadButton(
            onPressed: () {},
            child: const Text('Next'),
          ),
        ),
      ),
    ),
  );
}
