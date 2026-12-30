import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void showGatewayModeInfoDialog(BuildContext context) {
  showShadDialog(
    context: context,
    builder: (context) => ShadDialog(
      title: Text(context.l10n.gatewayMode),
      description: Text(context.l10n.controlHowExternalSkinsInteractWithThe),
      actions: [
        ShadButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.gotIt),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          _GatewayModeOption(
            title: context.l10n.tracking,
            description: context.l10n.externalSkinsControlTheMachineThisApp,
            icon: Icons.track_changes,
            color: Colors.orange,
          ),
          _GatewayModeOption(
            title: context.l10n.full,
            description:
                context.l10n.externalSkinsFullyControlTheMachineIncluding,
            icon: Icons.open_in_browser,
            color: Colors.blue,
          ),
          _GatewayModeOption(
            title: context.l10n.disabled,
            description: context.l10n.thisAppControlsTheMachineDirectlyExternal,
            icon: Icons.block,
            color: Colors.grey,
          ),
          const SizedBox(height: 8),
          Builder(
            builder: (context) => Text(
              context.l10n.useGatewayModeWhenYouDriveThe,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontStyle: FontStyle.italic),
            ),
          ),
        ],
      ),
    ),
  );
}

class _GatewayModeOption extends StatelessWidget {
  final String title;
  final String description;
  final IconData icon;
  final Color color;

  const _GatewayModeOption({
    required this.title,
    required this.description,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Icon(icon, size: 24, color: color),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              Text(description, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}
