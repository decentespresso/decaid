import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../theme/theme.dart';
import '../onboarding_controller.dart';
import '../widgets/guided_onboarding_shell.dart';
import '../widgets/onboarding_cards.dart';
import '../widgets/onboarding_hero.dart';
import '../widgets/onboarding_progress_header.dart';

enum GuidedOnboardingFixtureKind { loading, empty, error, dense }

class GuidedOnboardingFixture extends StatefulWidget {
  const GuidedOnboardingFixture({
    super.key,
    required this.kind,
    this.brightness = Brightness.light,
  });

  static const String previewLabel = 'Visual preview — not part of setup';

  static const Key previewLabelKey = Key('guided-onboarding-preview-label');

  final GuidedOnboardingFixtureKind kind;
  final Brightness brightness;

  @override
  State<GuidedOnboardingFixture> createState() =>
      _GuidedOnboardingFixtureState();
}

class _GuidedOnboardingFixtureState extends State<GuidedOnboardingFixture> {
  static const List<String> _stepIds = [
    'preview-overview',
    'preview-choices',
    'preview-recovery',
  ];

  late final OnboardingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = OnboardingController(
      steps: [
        for (final id in _stepIds)
          OnboardingStep(
            id: id,
            shouldShow: () async => true,
            builder: (_) => const SizedBox(),
          ),
      ],
    );
    _controller.initialize().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ShadApp(
      theme: buildDecentTheme(brightness: widget.brightness),
      home: GuidedOnboardingShell(
        semanticsLabel: 'Guided setup preview',
        eyebrow: GuidedOnboardingFixture.previewLabel,
        title: _title,
        subtitle: _subtitle,
        header: OnboardingProgressHeader(
          controller: _controller,
          showStepList: widget.kind == GuidedOnboardingFixtureKind.dense,
        ),
        heroBuilder: (context, variant) => OnboardingHero(variant: variant),
        content: _content,
        status: _status,
        primaryAction: ShadButton(
          height: 0,
          onPressed: () {},
          child: Text(_primaryLabel),
        ),
        secondaryAction: ShadButton.outline(
          height: 0,
          onPressed: () {},
          child: const Text('Not now'),
        ),
      ),
    );
  }

  String get _title => switch (widget.kind) {
    GuidedOnboardingFixtureKind.loading => 'Preparing your setup',
    GuidedOnboardingFixtureKind.empty => 'A step with body copy only',
    GuidedOnboardingFixtureKind.error => 'Setup could not continue',
    GuidedOnboardingFixtureKind.dense => 'Choices and status together',
  };

  String get _subtitle => switch (widget.kind) {
    GuidedOnboardingFixtureKind.loading =>
      'Sample copy shows where a loading state sits while services start.',
    GuidedOnboardingFixtureKind.empty =>
      'This state has no cards and no status, only readable copy above the '
          'actions.',
    GuidedOnboardingFixtureKind.error =>
      'Sample copy shows where a recoverable failure is explained.',
    GuidedOnboardingFixtureKind.dense =>
      'Sample copy shows a dense choice layout with a supporting status.',
  };

  String get _primaryLabel => switch (widget.kind) {
    GuidedOnboardingFixtureKind.loading => 'Continue',
    GuidedOnboardingFixtureKind.empty => 'Continue',
    GuidedOnboardingFixtureKind.error => 'Try again',
    GuidedOnboardingFixtureKind.dense => 'Continue',
  };

  Widget? get _content => switch (widget.kind) {
    GuidedOnboardingFixtureKind.loading => null,
    GuidedOnboardingFixtureKind.empty => null,
    GuidedOnboardingFixtureKind.error => null,
    GuidedOnboardingFixtureKind.dense => const _DenseChoiceFixture(),
  };

  Widget? get _status => switch (widget.kind) {
    GuidedOnboardingFixtureKind.loading => const OnboardingStatusCard(
      title: 'Starting services',
      message:
          'Representative progress text. This preview does not start any '
          'service.',
    ),
    GuidedOnboardingFixtureKind.empty => null,
    GuidedOnboardingFixtureKind.error => const OnboardingStatusCard(
      tone: OnboardingStatusTone.error,
      title: 'We could not finish the last step',
      message:
          'Representative recovery text. Retrying here does not change any '
          'setting.',
    ),
    GuidedOnboardingFixtureKind.dense => const OnboardingStatusCard(
      tone: OnboardingStatusTone.warning,
      title: 'One choice is still open',
      message:
          'Representative status text for a mixed selection state in the '
          'dense layout.',
    ),
  };
}

class _DenseChoiceFixture extends StatelessWidget {
  const _DenseChoiceFixture();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        OnboardingChoiceCard(
          title: 'Espresso scale',
          description: 'Pair a compatible scale to read shot weight.',
          icon: LucideIcons.scale,
          selected: true,
        ),
        OnboardingChoiceCard(
          title: 'Skin',
          description: 'Pick the layout used for the home screen.',
          icon: LucideIcons.layoutDashboard,
        ),
        OnboardingChoiceCard(
          title: 'Plugins',
          description: 'Add optional extras after setup.',
          icon: LucideIcons.puzzle,
        ),
        OnboardingChoiceCard(
          title: 'Machine',
          description: 'Connect a DE1 when you are ready.',
          icon: LucideIcons.coffee,
        ),
      ],
    );
  }
}

@Preview(
  name: 'Shell loading — light',
  group: 'Guided onboarding',
  size: Size(800, 1340),
)
Widget guidedOnboardingLoadingLightPreview() {
  return const GuidedOnboardingFixture(
    kind: GuidedOnboardingFixtureKind.loading,
  );
}

@Preview(
  name: 'Shell loading — dark',
  group: 'Guided onboarding',
  size: Size(800, 1340),
)
Widget guidedOnboardingLoadingDarkPreview() {
  return const GuidedOnboardingFixture(
    kind: GuidedOnboardingFixtureKind.loading,
    brightness: Brightness.dark,
  );
}

@Preview(
  name: 'Shell body only — light',
  group: 'Guided onboarding',
  size: Size(393, 852),
)
Widget guidedOnboardingEmptyLightPreview() {
  return const GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.empty);
}

@Preview(
  name: 'Shell body only — dark',
  group: 'Guided onboarding',
  size: Size(393, 852),
)
Widget guidedOnboardingEmptyDarkPreview() {
  return const GuidedOnboardingFixture(
    kind: GuidedOnboardingFixtureKind.empty,
    brightness: Brightness.dark,
  );
}

@Preview(
  name: 'Shell error — light',
  group: 'Guided onboarding',
  size: Size(393, 852),
)
Widget guidedOnboardingErrorLightPreview() {
  return const GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.error);
}

@Preview(
  name: 'Shell error — dark',
  group: 'Guided onboarding',
  size: Size(393, 852),
)
Widget guidedOnboardingErrorDarkPreview() {
  return const GuidedOnboardingFixture(
    kind: GuidedOnboardingFixtureKind.error,
    brightness: Brightness.dark,
  );
}

@Preview(
  name: 'Shell dense choices — light',
  group: 'Guided onboarding',
  size: Size(1280, 800),
)
Widget guidedOnboardingDenseLightPreview() {
  return const GuidedOnboardingFixture(kind: GuidedOnboardingFixtureKind.dense);
}

@Preview(
  name: 'Shell dense choices — dark',
  group: 'Guided onboarding',
  size: Size(1280, 800),
)
Widget guidedOnboardingDenseDarkPreview() {
  return const GuidedOnboardingFixture(
    kind: GuidedOnboardingFixtureKind.dense,
    brightness: Brightness.dark,
  );
}
