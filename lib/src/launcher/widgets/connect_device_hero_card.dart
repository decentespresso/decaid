import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class ConnectDeviceHeroCard extends StatelessWidget {
  const ConnectDeviceHeroCard({super.key, required this.onScan});

  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);

    return ShadCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Icon(
                LucideIcons.bluetooth,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              Flexible(
                child: Text(
                  context.l10n.connectYourMachine,
                  style: theme.textTheme.h4,
                ),
              ),
            ],
          ),
          Text(context.l10n.noMachineConnected, style: theme.textTheme.muted),
          ShadButton(
            size: ShadButtonSize.lg,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(LucideIcons.radar, size: 18),
            onPressed: onScan,
            child: Flexible(child: Text(context.l10n.scanForDevices)),
          ),
        ],
      ),
    );
  }
}

@Preview(name: 'Connect Device Hero Card', group: 'Launcher')
Widget connectDeviceHeroCardPreview() {
  return ShadApp(
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(32),
        child: SizedBox(
          width: 500,
          child: ConnectDeviceHeroCard(onScan: () {}),
        ),
      ),
    ),
  );
}
