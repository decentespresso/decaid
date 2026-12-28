import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/export/archive_export.dart';
import 'package:reaprime/src/services/storage/database_recovery.dart';
import 'package:reaprime/src/ui/startup_failure_shell.dart';
import 'package:reaprime/src/ui/share_origin.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class DatabaseFailureView extends StatefulWidget {
  const DatabaseFailureView({
    super.key,
    required this.logFilePath,
    required this.onSavePackage,
    required this.onResetDatabase,
    this.detail,
  });

  final String logFilePath;
  final String? detail;
  final Future<DeliveryOutcome> Function(Rect Function() sharePositionOrigin)
  onSavePackage;
  final Future<ResetReport> Function() onResetDatabase;

  @override
  State<DatabaseFailureView> createState() => _DatabaseFailureViewState();
}

class _DatabaseFailureViewState extends State<DatabaseFailureView> {
  bool _operationInFlight = false;
  bool _savedThisSession = false;
  String? _status;

  Future<void> _savePackage(Rect Function() sharePositionOrigin) async {
    if (_operationInFlight) return;
    setState(() => _operationInFlight = true);
    try {
      final outcome = await widget.onSavePackage(sharePositionOrigin);
      if (!mounted) return;
      if (outcome == DeliveryOutcome.saved) {
        setState(() {
          _savedThisSession = true;
          _status = context.l10n.recoveryPackageSaved;
        });
      } else {
        setState(() => _status = null);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _status = context.l10n.couldNotSaveTheRecoveryPackage(error);
        });
      }
    } finally {
      if (mounted) setState(() => _operationInFlight = false);
    }
  }

  Future<void> _resetDatabase() async {
    if (_operationInFlight) return;
    setState(() => _operationInFlight = true);
    try {
      final confirmed = await showShadDialog<bool>(
        context: context,
        builder: (context) => ShadDialog(
          title: Text(context.l10n.resetLocalDatabase),
          description: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              Text(context.l10n.thisWillRemoveTheLocalDatabaseIts),
              if (!_savedThisSession)
                Text(context.l10n.noRecoveryPackageHasBeenSavedThis),
            ],
          ),
          actions: [
            ShadButton.outline(
              onPressed: () => Navigator.of(context).pop(false),
              child: SizedBox(
                width: 80,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(context.l10n.cancel),
                ),
              ),
            ),
            ShadButton.destructive(
              onPressed: () => Navigator.of(context).pop(true),
              child: SizedBox(
                width: 180,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _savedThisSession
                        ? context.l10n.resetLocalDatabase2
                        : context.l10n.resetWithoutASavedCopy,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      final report = await widget.onResetDatabase();
      if (!mounted) return;
      setState(() {
        _status = report.isClean
            ? context.l10n.dataClearedCloseAndReopenDecaid
            : _resetFailureStatus(report);
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _status = context.l10n.couldNotResetTheLocalDatabase(error),
        );
      }
    } finally {
      if (mounted) setState(() => _operationInFlight = false);
    }
  }

  String _resetFailureStatus(ResetReport report) {
    final details = <String>[];
    if (report.renameFailures.isNotEmpty) {
      details.add(
        context.l10n.couldNotRename(report.renameFailures.join(', ')),
      );
    }
    if (report.leftovers.isNotEmpty) {
      details.add(context.l10n.couldNotDelete(report.leftovers.join(', ')));
    }
    return context.l10n.couldNotClearAllData(details.join('; '));
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = ShadTheme.of(context).textTheme;
    final detail = widget.detail;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ShadAlert.destructive(
                icon: const Icon(LucideIcons.databaseZap, size: 16),
                title: Text(context.l10n.theLocalDatabaseCouldNotBeSafely),
                description: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Text(
                      context.l10n.decaidStoppedBecauseItsLocalDatabaseCould,
                    ),
                    if (detail != null)
                      Text(
                        context.l10n.diagnostic(detail),
                        style: textTheme.muted,
                      ),
                    Text(
                      context.l10n.logFile(widget.logFilePath),
                      style: textTheme.muted,
                    ),
                    Text(context.l10n.pleasePreserveYourDataAndShareYour),
                    SizedBox(
                      width: double.infinity,
                      child: Builder(
                        builder: (context) => ShadButton.outline(
                          enabled: !_operationInFlight,
                          onPressed: () =>
                              _savePackage(() => shareOriginFor(context)),
                          child: SizedBox(
                            width: 100,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(context.l10n.saveRecoveryPackage),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: ShadButton.destructive(
                        enabled: !_operationInFlight,
                        onPressed: _resetDatabase,
                        child: SizedBox(
                          width: 100,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(context.l10n.resetLocalDatabase2),
                          ),
                        ),
                      ),
                    ),
                    if (_status != null) Text(_status!),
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

class DatabaseFailureApp extends StatelessWidget {
  const DatabaseFailureApp({
    super.key,
    required this.logFilePath,
    required this.onSavePackage,
    required this.onResetDatabase,
    this.detail,
  });

  final String logFilePath;
  final String? detail;
  final Future<DeliveryOutcome> Function(Rect Function() sharePositionOrigin)
  onSavePackage;
  final Future<ResetReport> Function() onResetDatabase;

  @override
  Widget build(BuildContext context) {
    return StartupFailureShell(
      child: DatabaseFailureView(
        logFilePath: logFilePath,
        detail: detail,
        onSavePackage: onSavePackage,
        onResetDatabase: onResetDatabase,
      ),
    );
  }
}

@Preview(name: 'Database Startup Failure', group: 'Startup')
Widget databaseStartupFailurePreview() {
  return StartupFailureShell(
    child: DatabaseFailureView(
      logFilePath: '/tmp/support/log.txt',
      detail: 'StateError: incompatible column',
      onSavePackage: (_) async => DeliveryOutcome.cancelled,
      onResetDatabase: () async => const ResetReport(),
    ),
  );
}
