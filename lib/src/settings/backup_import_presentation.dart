import 'package:reaprime/src/localization/l10n.dart';
import 'package:flutter/material.dart';
import 'package:reaprime/src/settings/backup_import_response.dart';

SnackBar backupImportErrorSnackBar(
  BuildContext context,
  BackupImportException error,
) => SnackBar(
  content: Text(context.l10n.message(error.userMessage)),
  duration: error.reason == 'too_many_entries'
      ? const Duration(seconds: 12)
      : const Duration(seconds: 4),
);
