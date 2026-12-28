import 'package:flutter/material.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_update_state.dart';
import '../services/update_check_service.dart';
import 'update_dialog.dart';

Future<void> showAppUpdateDialog(
  BuildContext context,
  UpdateCheckService service,
) async {
  final update = service.availableUpdate;
  if (update == null || !context.mounted) return;
  void viewReleaseNotes() {
    final releaseUrl = service.getReleaseUrl();
    if (releaseUrl != null) launchUrl(Uri.parse(releaseUrl));
  }

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => service.canInstall
        ? UpdateDialog(
            service: service,
            updateInfo: update,
            currentVersion: BuildInfo.version,
            onViewReleaseNotes: viewReleaseNotes,
          )
        : StreamBuilder<AppUpdateState>(
            stream: service.updateState,
            initialData: service.currentState,
            builder: (_, _) {
              final current = service.availableUpdate;
              return AlertDialog(
                title: Text(dialogContext.l10n.updateAvailable),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (current == null)
                      Text(dialogContext.l10n.thisUpdateIsNoLongerAvailable)
                    else
                      Text(
                        dialogContext.l10n.versionIsAvailable(current.version),
                      ),
                    const SizedBox(height: 8),
                    Text(dialogContext.l10n.currentVersion(BuildInfo.version)),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: Text(dialogContext.l10n.later),
                  ),
                  if (current != null)
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(dialogContext).pop();
                        viewReleaseNotes();
                      },
                      child: Text(dialogContext.l10n.whatsNew),
                    ),
                ],
              );
            },
          ),
  );
}

class AppUpdatePrompt extends StatefulWidget {
  const AppUpdatePrompt({
    super.key,
    required this.service,
    required this.version,
    required this.child,
  });

  final UpdateCheckService service;
  final String version;
  final Widget child;

  @override
  State<AppUpdatePrompt> createState() => _AppUpdatePromptState();
}

class _AppUpdatePromptState extends State<AppUpdatePrompt> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  Future<void> _open() async {
    final service = widget.service;
    if (service.availableUpdate?.version != widget.version) {
      await service.requestCheck();
      if (service.currentState.phase == AppUpdatePhase.checking) {
        await service.updateState.firstWhere(
          (state) => state.phase != AppUpdatePhase.checking,
        );
      }
    }
    if (!mounted) return;
    if (service.availableUpdate == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            service.currentState.phase == AppUpdatePhase.error
                ? context.l10n.message(
                    service.currentState.error ?? 'Could not check for updates',
                  )
                : context.l10n.onLatestVersion,
          ),
        ),
      );
      return;
    }
    await showAppUpdateDialog(context, service);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
