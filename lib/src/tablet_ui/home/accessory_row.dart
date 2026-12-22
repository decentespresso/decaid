import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

class AccessoryRow extends StatelessWidget {
  final String id;
  final IconData icon;
  final String label;
  final String detail;
  final VoidCallback onEdit;
  final VoidCallback? onStart;

  const AccessoryRow({
    super.key,
    required this.id,
    required this.icon,
    required this.label,
    required this.detail,
    required this.onEdit,
    required this.onStart,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return InkWell(
      key: Key('home-$id'),
      onTap: onEdit,
      child: Container(
        height: 70,
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.border)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Icon(icon, size: 28, color: theme.mark),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 22,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.5,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                detail,
                key: Key('home-$id-detail'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: theme.muted,
                  fontSize: 16,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (onStart == null)
              Icon(
                LucideIcons.slidersHorizontal,
                size: 19,
                color: theme.foreground,
              )
            else
              DialRoundButton(
                key: Key('home-$id-start'),
                icon: LucideIcons.play,
                tooltip: 'Start ${label.toLowerCase()}',
                size: 52,
                onPressed: onStart,
              ),
          ],
        ),
      ),
    );
  }
}
