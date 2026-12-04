import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_presentation.dart';

class OnboardingHero extends StatelessWidget {
  const OnboardingHero({
    super.key,
    required this.variant,
    this.art,
    this.fallbackLabel = defaultFallbackLabel,
    this.borderRadius = 24,
  });

  static const String defaultFallbackLabel = 'Photo unavailable';

  static const Key imageKey = Key('onboarding-hero-image');

  static const Key fallbackKey = Key('onboarding-hero-fallback');

  final OnboardingHeroVariant variant;
  final OnboardingHeroArt? art;
  final String fallbackLabel;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final art = this.art;
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: art == null
          ? _HeroFallback(label: fallbackLabel)
          : Image.asset(
              art.assetFor(variant),
              key: imageKey,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              alignment: art.focalPointFor(variant),
              semanticLabel: art.semanticsLabel,
              errorBuilder: (context, error, stackTrace) =>
                  _HeroFallback(label: fallbackLabel),
            ),
    );
  }
}

class _HeroFallback extends StatelessWidget {
  const _HeroFallback({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return Semantics(
      image: true,
      label: label,
      child: ExcludeSemantics(
        child: ColoredBox(
          key: OnboardingHero.fallbackKey,
          color: theme.colorScheme.muted,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showLabel =
                  !constraints.hasBoundedHeight || constraints.maxHeight >= 120;
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Icon(
                      LucideIcons.imageOff,
                      size: 28,
                      color: theme.colorScheme.mutedForeground,
                    ),
                    if (showLabel)
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.small.copyWith(
                          color: theme.colorScheme.mutedForeground,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
