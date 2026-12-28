import 'package:flutter/material.dart';
import 'package:reaprime/src/import/import_result.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class ImportSummaryView extends StatelessWidget {
  final ScanResult scanResult;
  final VoidCallback onImportAll;
  final VoidCallback onCancel;

  const ImportSummaryView({
    super.key,
    required this.scanResult,
    required this.onImportAll,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.l10n.readyToImport,
                style: theme.textTheme.h3,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                context.l10n.foundInYourDe1appFolder,
                style: theme.textTheme.muted,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ShadCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _CountRow(
                      icon: LucideIcons.coffee,
                      label: context.l10n.shots(scanResult.shotCount),
                    ),
                    const SizedBox(height: 12),
                    _CountRow(
                      icon: LucideIcons.fileText,
                      label: context.l10n.profiles(scanResult.profileCount),
                    ),
                    if (scanResult.hasDyeGrinders) ...[
                      const SizedBox(height: 12),
                      _CountRow(
                        icon: LucideIcons.settings,
                        label: context.l10n.grinderSpecsDye,
                      ),
                    ],
                    if (scanResult.hasSettings) ...[
                      const SizedBox(height: 12),
                      _CountRow(
                        icon: LucideIcons.settings2,
                        label: context.l10n.appSettings,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 24),
              AccessibleButton(
                label: context.l10n.importAll,
                onTap: onImportAll,
                child: ShadButton(
                  onPressed: onImportAll,
                  child: Text(context.l10n.importAll),
                ),
              ),
              const SizedBox(height: 8),
              AccessibleButton(
                label: context.l10n.cancel,
                onTap: onCancel,
                child: ShadButton.outline(
                  onPressed: onCancel,
                  child: Text(context.l10n.cancel),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountRow extends StatelessWidget {
  final IconData icon;
  final String label;

  const _CountRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    return MergeSemantics(
      child: Row(
        children: [
          ExcludeSemantics(
            child: Icon(icon, size: 18, color: theme.colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Text(label, style: theme.textTheme.p),
        ],
      ),
    );
  }
}
