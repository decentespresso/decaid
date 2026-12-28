import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class SkinUnavailableCard extends StatelessWidget {
  const SkinUnavailableCard({
    super.key,
    required this.reason,
    this.onPickSkin,
    this.onExportLogs,
    this.onSendFeedback,
  });

  final SkinUnavailableReason reason;
  final VoidCallback? onPickSkin;
  final VoidCallback? onExportLogs;
  final VoidCallback? onSendFeedback;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ShadAlert(
      icon: const Icon(LucideIcons.info, size: 16),
      title: Text(_title(l10n)),
      description: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(_description(l10n)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (reason == SkinUnavailableReason.notServing &&
                  onPickSkin != null)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: onPickSkin,
                  child: Text(l10n.pickASkin),
                ),
              if (onExportLogs != null)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: onExportLogs,
                  child: Text(l10n.exportLogs),
                ),
              if (onSendFeedback != null)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: onSendFeedback,
                  child: Text(l10n.sendFeedback),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _title(AppLocalizations l10n) => switch (reason) {
    SkinUnavailableReason.notServing => l10n.webUiNotRunning,
    SkinUnavailableReason.noWebView => l10n.webViewNotAvailable,
    SkinUnavailableReason.skinError => l10n.skinFailedToLoad,
  };

  String _description(AppLocalizations l10n) => switch (reason) {
    SkinUnavailableReason.notServing => l10n.webUiNotRunningDescription,
    SkinUnavailableReason.noWebView => l10n.webViewNotAvailableDescription,
    SkinUnavailableReason.skinError => l10n.skinFailedToLoadDescription,
  };
}

enum SkinUnavailableReason { notServing, noWebView, skinError }

@Preview(name: 'Skin Unavailable - Not Serving', group: 'Launcher')
Widget skinUnavailableNotServingPreview() {
  return ShadApp(
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(32),
        child: SizedBox(
          width: 500,
          child: SkinUnavailableCard(
            reason: SkinUnavailableReason.notServing,
            onPickSkin: () {},
            onExportLogs: () {},
            onSendFeedback: () {},
          ),
        ),
      ),
    ),
  );
}

@Preview(name: 'Skin Unavailable - No WebView', group: 'Launcher')
Widget skinUnavailableNoWebviewPreview() {
  return ShadApp(
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(32),
        child: SizedBox(
          width: 500,
          child: SkinUnavailableCard(
            reason: SkinUnavailableReason.noWebView,
            onExportLogs: () {},
          ),
        ),
      ),
    ),
  );
}
