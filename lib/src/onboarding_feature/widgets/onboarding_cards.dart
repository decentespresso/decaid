import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class OnboardingChoiceCard extends StatelessWidget {
  const OnboardingChoiceCard({
    super.key,
    required this.title,
    this.description,
    this.icon,
    this.selected = false,
    this.onTap,
  });

  final String title;
  final String? description;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final description = this.description;
    final onTap = this.onTap;
    final interactive = onTap != null;
    final foreground = interactive ? null : theme.colorScheme.cardForeground;
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        if (icon != null)
          Icon(icon, size: 20, color: theme.colorScheme.mutedForeground),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text(title, style: theme.textTheme.p.copyWith(color: foreground)),
              if (description != null)
                Text(
                  description,
                  style: theme.textTheme.muted.copyWith(color: foreground),
                ),
            ],
          ),
        ),
        if (selected)
          Icon(LucideIcons.check, size: 20, color: theme.colorScheme.primary),
      ],
    );
    return Semantics(
      button: true,
      enabled: interactive,
      selected: selected,
      label: description == null ? title : '$title. $description',
      onTap: onTap,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: interactive
            ? ShadButton.outline(
                onPressed: onTap,
                expands: true,
                height: 0,
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                backgroundColor: selected ? theme.colorScheme.selection : null,
                child: content,
              )
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: selected
                      ? theme.colorScheme.selection
                      : theme.colorScheme.card,
                  borderRadius: theme.radius,
                  border: Border.all(color: theme.colorScheme.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: content,
                ),
              ),
      ),
    );
  }
}

enum OnboardingStatusTone { info, success, warning, error }

class OnboardingStatusCard extends StatelessWidget {
  const OnboardingStatusCard({
    super.key,
    required this.title,
    required this.message,
    this.tone = OnboardingStatusTone.info,
    this.action,
  });

  final String title;
  final String message;
  final OnboardingStatusTone tone;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final accent = switch (tone) {
      OnboardingStatusTone.info => theme.colorScheme.primary,
      OnboardingStatusTone.success => theme.colorScheme.primary,
      OnboardingStatusTone.warning => theme.colorScheme.secondaryForeground,
      OnboardingStatusTone.error => theme.colorScheme.destructive,
    };
    final icon = switch (tone) {
      OnboardingStatusTone.info => LucideIcons.info,
      OnboardingStatusTone.success => LucideIcons.circleCheck,
      OnboardingStatusTone.warning => LucideIcons.triangleAlert,
      OnboardingStatusTone.error => LucideIcons.circleAlert,
    };
    return Semantics(
      container: true,
      liveRegion:
          tone == OnboardingStatusTone.warning ||
          tone == OnboardingStatusTone.error,
      child: ShadCard(
        padding: const EdgeInsets.all(16),
        backgroundColor: theme.colorScheme.card,
        border: ShadBorder.fromBorderSide(
          ShadBorderSide(color: accent.withValues(alpha: 0.4)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Icon(icon, size: 20, color: accent),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(title, style: theme.textTheme.p),
                  Text(message, style: theme.textTheme.muted),
                  ?action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
