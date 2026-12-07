import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_presentation.dart';

typedef OnboardingHeroBuilder = Widget Function(
  BuildContext context,
  OnboardingHeroVariant variant,
);

class GuidedOnboardingShell extends StatelessWidget {
  const GuidedOnboardingShell({
    super.key,
    required this.semanticsLabel,
    required this.title,
    this.eyebrow,
    this.subtitle,
    this.header,
    this.heroBuilder,
    this.supportingCopy = const <Widget>[],
    this.content,
    this.status,
    this.primaryAction,
    this.secondaryAction,
    this.reserveBackButtonSpace = true,
    this.maxContentWidth = defaultMaxContentWidth,
  });

  static const double defaultMaxContentWidth = 1200;

  static const double splitMinWidth = 720;

  static const double compactActionsMaxWidth = 600;

  static const double scrollableActionsMaxHeight = 420;

  static const double singleScrollTextScale = 1.3;

  static const double backBandHeight = 56;

  static const double minActionHeight = 48;

  static const double inlineHeroHeight = 180;

  static const Key heroSlotKey = Key('guided-onboarding-hero');

  static const Key contentScrollKey = Key('guided-onboarding-content-scroll');

  static const Key footerKey = Key('guided-onboarding-footer');

  final String semanticsLabel;
  final String title;
  final String? eyebrow;
  final String? subtitle;
  final Widget? header;
  final OnboardingHeroBuilder? heroBuilder;
  final List<Widget> supportingCopy;
  final Widget? content;
  final Widget? status;
  final Widget? primaryAction;
  final Widget? secondaryAction;
  final bool reserveBackButtonSpace;
  final double maxContentWidth;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final textScale = math.max(1.0, MediaQuery.textScalerOf(context).scale(1));

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: semanticsLabel,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              final bounded = height.isFinite;
              final singleScroll =
                  !bounded ||
                  textScale > singleScrollTextScale ||
                  height < scrollableActionsMaxHeight;
              final split =
                  bounded &&
                  !singleScroll &&
                  heroBuilder != null &&
                  width >= splitMinWidth &&
                  width > height;
              final hero = heroBuilder?.call(
                context,
                split
                    ? OnboardingHeroVariant.portrait
                    : OnboardingHeroVariant.wide,
              );
              final outer = math.max(0.0, (width - maxContentWidth) / 2);
              final horizontal = 20 + outer;
              final compactActions = width < compactActionsMaxWidth;
              final bandHeight = backBandHeight * textScale;
              final copy = _copy(theme);
              final footer = _footer(
                theme,
                horizontal: horizontal,
                compact: compactActions,
                inline: singleScroll,
              );

              if (singleScroll) {
                final strip = _topStrip(
                  theme,
                  reserve: reserveBackButtonSpace,
                  bandHeight: bandHeight,
                );
                return SingleChildScrollView(
                  key: contentScrollKey,
                  padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 16,
                    children: [
                      ?strip,
                      if (hero != null)
                        SizedBox(
                          height: inlineHeroHeight,
                          child: KeyedSubtree(key: heroSlotKey, child: hero),
                        ),
                      copy,
                      ?footer,
                    ],
                  ),
                );
              }

              final strip = _topStrip(theme, reserve: false, bandHeight: 0);
              final bannerHeight = math.min(
                230.0,
                math.max(140.0, height * 0.28),
              );
              final body = split
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 5,
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              horizontal,
                              12,
                              12,
                              12,
                            ),
                            child: KeyedSubtree(
                              key: heroSlotKey,
                              child: hero ?? const SizedBox.shrink(),
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 7,
                          child: SingleChildScrollView(
                            key: contentScrollKey,
                            padding: EdgeInsets.fromLTRB(8, 12, horizontal, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 16,
                              children: [?strip, copy],
                            ),
                          ),
                        ),
                      ],
                    )
                  : SingleChildScrollView(
                      key: contentScrollKey,
                      padding: EdgeInsets.fromLTRB(
                        horizontal,
                        12,
                        horizontal,
                        16,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 16,
                        children: [
                          ?strip,
                          if (hero != null)
                            SizedBox(
                              height: bannerHeight,
                              child: KeyedSubtree(
                                key: heroSlotKey,
                                child: hero,
                              ),
                            ),
                          copy,
                        ],
                      ),
                    );

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (reserveBackButtonSpace) SizedBox(height: bandHeight),
                  Expanded(child: body),
                  ?footer,
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget? _topStrip(
    ShadThemeData theme, {
    required bool reserve,
    required double bandHeight,
  }) {
    if (eyebrow == null && header == null) return null;
    return Padding(
      padding: EdgeInsets.only(top: reserve ? bandHeight : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (eyebrow != null)
            Text(
              eyebrow!,
              style: theme.textTheme.small.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          ?header,
        ],
      ),
    );
  }

  Widget _copy(ShadThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Semantics(header: true, child: Text(title, style: theme.textTheme.h2)),
        if (subtitle != null)
          Text(
            subtitle!,
            style: theme.textTheme.p.copyWith(
              color: theme.colorScheme.mutedForeground,
            ),
          ),
        ...supportingCopy,
        ?content,
        ?status,
      ],
    );
  }

  Widget? _footer(
    ShadThemeData theme, {
    required double horizontal,
    required bool compact,
    required bool inline,
  }) {
    final actions = <Widget>[
      if (primaryAction != null) _actionTarget(primaryAction!),
      if (secondaryAction != null) _actionTarget(secondaryAction!),
    ];
    if (actions.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DecoratedBox(
        key: footerKey,
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.colorScheme.border)),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            inline ? 0 : horizontal,
            12,
            inline ? 0 : horizontal,
            inline ? 8 : 16,
          ),
          child: secondaryAction == null
              ? Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: actions.single,
                )
              : compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: actions,
                )
              : Wrap(spacing: 12, runSpacing: 12, children: actions),
        ),
      ),
    );
  }

  Widget _actionTarget(Widget action) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: minActionHeight),
      child: action,
    );
  }
}
