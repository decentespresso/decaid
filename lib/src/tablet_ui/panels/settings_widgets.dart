import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

class SettingsTabBody extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  const SettingsTabBody({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: DialSectionTitle(title)),
              ?action,
            ],
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                subtitle!,
                style: TextStyle(color: theme.muted, fontSize: 15),
              ),
            ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class DialChoicePill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const DialChoicePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 72, minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: selected ? theme.accent.withValues(alpha: 0.16) : theme.soft,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: selected ? theme.accent : theme.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  Icon(LucideIcons.check, size: 16, color: theme.accent),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsRailTile extends StatelessWidget {
  static const double height = 48;
  static const double gap = 4;

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const SettingsRailTile({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final ink = selected ? theme.accentInk : theme.foreground;
    return Padding(
      padding: const EdgeInsets.only(bottom: gap),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? theme.accent : theme.soft,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(icon, size: 20, color: ink),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsNote extends StatelessWidget {
  final String text;
  final bool warning;

  const SettingsNote(this.text, {super.key, this.warning = false});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (warning)
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 1),
              child: Icon(
                LucideIcons.triangleAlert,
                size: 17,
                color: theme.danger,
              ),
            ),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: warning ? theme.foreground : theme.muted,
                fontSize: 14.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
