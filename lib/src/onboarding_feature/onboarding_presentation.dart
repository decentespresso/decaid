import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

// Visual reference: Decaid-Guided-Onboarding-v31.html (2026-11-29, Basecamp
// comment 10555098819). Approved photograph assets: assets/onboarding/.

enum OnboardingHeroVariant { portrait, wide }

@immutable
class OnboardingHeroArt {
  const OnboardingHeroArt({
    required this.portraitAsset,
    required this.wideAsset,
    required this.semanticsLabel,
    this.portraitFocalPoint = Alignment.center,
    this.wideFocalPoint = Alignment.center,
  });

  final String portraitAsset;
  final String wideAsset;
  final String semanticsLabel;
  final Alignment portraitFocalPoint;
  final Alignment wideFocalPoint;

  String assetFor(OnboardingHeroVariant variant) => switch (variant) {
    OnboardingHeroVariant.portrait => portraitAsset,
    OnboardingHeroVariant.wide => wideAsset,
  };

  Alignment focalPointFor(OnboardingHeroVariant variant) => switch (variant) {
    OnboardingHeroVariant.portrait => portraitFocalPoint,
    OnboardingHeroVariant.wide => wideFocalPoint,
  };
}

Alignment onboardingFocalPointFromPercent(double xPercent, double yPercent) {
  return Alignment(xPercent / 50 - 1, yPercent / 50 - 1);
}

@immutable
class OnboardingStepPresentation {
  const OnboardingStepPresentation({
    required this.stepId,
    required this.stepLabel,
    this.semanticsLabel,
    this.title,
    this.body,
    this.support,
    this.primaryActionLabel,
    this.art,
  });

  final String stepId;
  final String stepLabel;
  final String? semanticsLabel;
  final String? title;
  final String? body;
  final String? support;
  final String? primaryActionLabel;
  final OnboardingHeroArt? art;
}

final Map<String, OnboardingStepPresentation> onboardingStepPresentations =
    Map<String, OnboardingStepPresentation>.unmodifiable({
      'androidWarning': const OnboardingStepPresentation(
        stepId: 'androidWarning',
        stepLabel: 'Android setup',
      ),
      'welcome': OnboardingStepPresentation(
        stepId: 'welcome',
        stepLabel: 'Welcome',
        semanticsLabel: 'Welcome screen',
        title: 'Welcome to Decaid',
        body:
            'Control your Decent espresso machine, manage profiles, and track '
            'your shots — right here or from any device on your network.',
        support: 'Coming from De1App? You can import your data next.',
        primaryActionLabel: 'Get Started',
        art: OnboardingHeroArt(
          portraitAsset: 'assets/onboarding/welcome-portrait.webp',
          wideAsset: 'assets/onboarding/welcome-wide.webp',
          semanticsLabel: 'White DE1 on a sunlit wooden table',
          portraitFocalPoint: onboardingFocalPointFromPercent(50, 50),
          wideFocalPoint: onboardingFocalPointFromPercent(55, 52),
        ),
      ),
      'login': const OnboardingStepPresentation(
        stepId: 'login',
        stepLabel: 'Decent account',
      ),
      'shot-upload': const OnboardingStepPresentation(
        stepId: 'shot-upload',
        stepLabel: 'Shot upload',
      ),
      'permissions': const OnboardingStepPresentation(
        stepId: 'permissions',
        stepLabel: 'Permissions',
      ),
      'initialization': const OnboardingStepPresentation(
        stepId: 'initialization',
        stepLabel: 'Startup',
      ),
      'import': const OnboardingStepPresentation(
        stepId: 'import',
        stepLabel: 'Import data',
      ),
      'scan': const OnboardingStepPresentation(
        stepId: 'scan',
        stepLabel: 'Connect devices',
      ),
    });

OnboardingStepPresentation? onboardingPresentationFor(String stepId) {
  return onboardingStepPresentations[stepId];
}

String onboardingStepLabel(String stepId) {
  return onboardingPresentationFor(stepId)?.stepLabel ??
      onboardingReadableLabel(stepId);
}

String onboardingStepStatusLabel(String status) => switch (status) {
  'hidden' => 'Hidden',
  'eligible' => 'Not started',
  'viewed' => 'Viewed',
  'completed' => 'Completed',
  'skipped' => 'Skipped',
  'blocked' => 'Blocked',
  'failed' => 'Needs attention',
  _ => onboardingReadableLabel(status),
};

String onboardingReadableLabel(String value) {
  final words = <String>[];
  final buffer = StringBuffer();
  void flush() {
    if (buffer.isEmpty) return;
    words.add(buffer.toString());
    buffer.clear();
  }

  for (var index = 0; index < value.length; index++) {
    final char = value[index];
    if (char == '-' || char == '_' || char == ' ') {
      flush();
      continue;
    }
    final isUpper = char.toUpperCase() == char && char.toLowerCase() != char;
    if (isUpper && buffer.isNotEmpty) flush();
    buffer.write(char);
  }
  flush();

  if (words.isEmpty) return 'Setup step';
  final first = words.first;
  words[0] = first[0].toUpperCase() + first.substring(1);
  return words.join(' ');
}
