import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

Future<bool> showMachineControlReview(
  BuildContext context, {
  required String pluginName,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.machineControlReviewTitle(pluginName)),
        content: Text(context.l10n.machineControlReviewBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.notNow),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.allow),
          ),
        ],
      ),
    ) ??
    false;

String machineControlReviewPluginName({
  required NativeNotification notice,
  PluginManifest? reviewedManifest,
}) => reviewedManifest?.name ?? notice.sourceName;
