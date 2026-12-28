import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/import/de1app_importer.dart';
import 'package:reaprime/src/import/saf_folder_copier.dart';
import 'package:reaprime/src/import/de1app_scanner.dart';
import 'package:reaprime/src/import/import_result.dart';
import 'package:reaprime/src/import/widgets/import_progress_view.dart';
import 'package:reaprime/src/import/widgets/import_result_view.dart';
import 'package:reaprime/src/import/widgets/import_source_picker.dart';
import 'package:reaprime/src/import/widgets/import_summary_view.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/settings/backup_import_response.dart';
import 'package:reaprime/src/settings/backup_import_presentation.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/services/webserver/data_export/backup_transfer_service.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';

enum _ImportPhase { pickSource, copying, scanning, summary, importing, result }

OnboardingStep createImportStep({
  required ProfileStorageService profileStorageService,
  required BeanStorageService beanStorageService,
  required GrinderStorageService grinderStorageService,
  required SettingsController settingsController,
  required PersistenceController persistenceController,
  WorkflowController? workflowController,
  Future<BackupImportResponse> Function(String filePath)? importBackup,
}) {
  return OnboardingStep(
    id: 'import',
    shouldShow: () async => true,
    builder: (controller) => _ImportStepView(
      controller: controller,
      profileStorageService: profileStorageService,
      beanStorageService: beanStorageService,
      grinderStorageService: grinderStorageService,
      settingsController: settingsController,
      persistenceController: persistenceController,
      workflowController: workflowController,
      importBackup: importBackup,
    ),
  );
}

class _ImportStepView extends StatefulWidget {
  final OnboardingController controller;
  final ProfileStorageService profileStorageService;
  final BeanStorageService beanStorageService;
  final GrinderStorageService grinderStorageService;
  final SettingsController settingsController;
  final PersistenceController persistenceController;
  final WorkflowController? workflowController;
  final Future<BackupImportResponse> Function(String filePath)? importBackup;

  const _ImportStepView({
    required this.controller,
    required this.profileStorageService,
    required this.beanStorageService,
    required this.grinderStorageService,
    required this.settingsController,
    required this.persistenceController,
    this.workflowController,
    this.importBackup,
  });

  @override
  State<_ImportStepView> createState() => _ImportStepViewState();
}

class _ImportStepViewState extends State<_ImportStepView> {
  final _log = Logger('ImportStep');
  _ImportPhase _phase = _ImportPhase.pickSource;
  ScanResult? _scanResult;
  ImportProgress _progress = const ImportProgress(
    current: 0,
    total: 0,
    phase: '',
  );
  int _shotsProcessed = 0;
  int _profilesImported = 0;
  int _beansCreated = 0;
  int _grindersCreated = 0;
  ImportResult? _importResult;
  int _filesCopied = 0;
  int _filesToCopy = 0;
  late final StepVisit _visit;

  @override
  void initState() {
    super.initState();
    _visit = widget.controller.currentVisit;
  }

  Future<void> _onComplete() async {
    await _cleanupSafStaging();
    await widget.controller.advance(visit: _visit);
  }

  Future<void> _onSkip() async {
    await _cleanupSafStaging();
    await widget.controller.skipCurrent(visit: _visit);
  }

  Future<void> _runImportWork(Future<void> Function() work) async {
    if (!widget.controller.beginStepAction(_visit)) return;
    try {
      await work();
    } finally {
      widget.controller.endStepAction(_visit);
    }
  }

  Future<void> _cleanupSafStaging() async {
    if (Platform.isAndroid) {
      await SafFolderCopier().cleanup();
    }
  }

  @override
  void dispose() {
    _cleanupSafStaging();
    super.dispose();
  }

  Future<void> _onFolderSelected(String folderPathOrUri) =>
      _runImportWork(() => _importFolder(folderPathOrUri));

  Future<void> _importFolder(String folderPathOrUri) async {
    String effectivePath = folderPathOrUri;

    if (Platform.isAndroid) {
      setState(() {
        _phase = _ImportPhase.copying;
        _filesCopied = 0;
        _filesToCopy = 0;
      });

      final copier = SafFolderCopier();
      final localPath = await copier.copyFromUri(
        folderPathOrUri,
        onProgress: (copied, total) {
          if (!mounted) return;
          setState(() {
            _filesCopied = copied;
            _filesToCopy = total;
          });
        },
      );

      if (localPath == null) {
        if (mounted) {
          setState(() => _phase = _ImportPhase.pickSource);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.l10n.noDe1appDataFound)),
          );
        }
        return;
      }
      effectivePath = localPath;
    }

    if (!mounted) return;
    setState(() {
      _phase = _ImportPhase.scanning;
    });

    final scanResult = await De1appScanner.scan(effectivePath);

    if (!mounted) return;

    if (scanResult.isEmpty) {
      setState(() {
        _phase = _ImportPhase.pickSource;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.noDe1appDataFound)));
      return;
    }

    setState(() {
      _scanResult = scanResult;
      _phase = _ImportPhase.summary;
    });
  }

  Future<void> _onZipSelected(String filePath) =>
      _runImportWork(() => _importZip(filePath));

  Future<void> _importZip(String filePath) async {
    setState(() {
      _phase = _ImportPhase.importing;
      _progress = const ImportProgress(current: 0, total: 1, phase: 'backup');
    });

    try {
      final importResponse =
          await (widget.importBackup?.call(filePath) ?? _uploadZip(filePath));
      final result = importResponse.toImportResult();

      if (mounted) {
        setState(() {
          _importResult = result;
          _phase = _ImportPhase.result;
        });
      }
    } catch (e) {
      _log.warning('Failed to import ZIP backup', e);
      if (mounted) {
        final guidance =
            e is BackupImportException && e.reason == 'too_many_entries'
            ? context.l10n.message(e.userMessage)
            : null;
        setState(() {
          _importResult = ImportResult(
            errors: [
              ImportError(
                filename: filePath.split('/').last,
                reason: guidance ?? context.l10n.zipImportFailed,
                details: guidance == null ? e.toString() : null,
              ),
            ],
          );
          _phase = _ImportPhase.result;
        });
        if (guidance != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            backupImportErrorSnackBar(context, e as BackupImportException),
          );
        }
      }
    }
  }

  Future<BackupImportResponse> _uploadZip(String filePath) async {
    final transfer = BackupTransferService();
    try {
      return await transfer.uploadZip(
        'http://localhost:8080/api/v1/data/import',
        'skip',
        filePath: filePath,
      );
    } finally {
      transfer.close();
    }
  }

  Future<void> _onImportAll() => _runImportWork(_importScanned);

  Future<void> _importScanned() async {
    final scanResult = _scanResult;
    if (scanResult == null) return;

    setState(() {
      _phase = _ImportPhase.importing;
      _progress = const ImportProgress(current: 0, total: 0, phase: '');
      _shotsProcessed = 0;
      _profilesImported = 0;
      _beansCreated = 0;
      _grindersCreated = 0;
    });

    final importer = De1appImporter(
      controller: widget.persistenceController,
      profileStorageService: widget.profileStorageService,
      beanStorageService: widget.beanStorageService,
      grinderStorageService: widget.grinderStorageService,
      settingsController: widget.settingsController,
      workflowController: widget.workflowController,
    );

    try {
      final result = await importer.import(
        scanResult,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _progress = progress;
            if (progress.phase == 'shots') {
              _shotsProcessed = progress.current;
            } else if (progress.phase == 'profiles') {
              _profilesImported = progress.current;
            }
            _beansCreated = progress.beansCreated;
            _grindersCreated = progress.grindersCreated;
          });
        },
      );
      if (mounted) {
        setState(() {
          _importResult = result;
          _phase = _ImportPhase.result;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _importResult = ImportResult(
            errors: [
              ImportError(
                filename: 'import',
                reason: context.l10n.fatalError,
                details: e.toString(),
              ),
            ],
          );
          _phase = _ImportPhase.result;
        });
      }
    }
  }

  void _onCancelFromSummary() {
    setState(() {
      _scanResult = null;
      _phase = _ImportPhase.pickSource;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: switch (_phase) {
        _ImportPhase.pickSource => ImportSourcePicker(
          onDe1appFolderSelected: _onFolderSelected,
          onZipFileSelected: _onZipSelected,
          onSkip: _onSkip,
        ),
        _ImportPhase.copying => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              if (_filesToCopy > 0)
                Semantics(
                  label: context.l10n.copyingFilesFromSelectedFolder,
                  child: SizedBox(
                    width: 200,
                    child: LinearProgressIndicator(
                      value: _filesCopied / _filesToCopy,
                    ),
                  ),
                )
              else
                Semantics(
                  label: context.l10n.preparingImport,
                  child: CircularProgressIndicator(),
                ),
              Semantics(
                liveRegion:
                    _filesToCopy == 0 ||
                    _filesCopied == _filesToCopy ||
                    (_filesToCopy > 0 &&
                        _filesCopied %
                                (_filesToCopy ~/ 4).clamp(1, _filesToCopy) ==
                            0),
                child: Text(
                  _filesToCopy > 0
                      ? context.l10n.copyingFiles(_filesCopied, _filesToCopy)
                      : context.l10n.preparingImport2,
                ),
              ),
            ],
          ),
        ),
        _ImportPhase.scanning => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Semantics(
                label: context.l10n.scanningFolder,
                child: CircularProgressIndicator(),
              ),
              Semantics(
                liveRegion: true,
                child: Text(context.l10n.scanningFolder2),
              ),
            ],
          ),
        ),
        _ImportPhase.summary => ImportSummaryView(
          scanResult: _scanResult!,
          onImportAll: _onImportAll,
          onCancel: _onCancelFromSummary,
        ),
        _ImportPhase.importing => ImportProgressView(
          progress: _progress,
          shotsImported: _shotsProcessed,
          profilesImported: _profilesImported,
          beansCreated: _beansCreated,
          grindersCreated: _grindersCreated,
        ),
        _ImportPhase.result => ImportResultView(
          result: _importResult!,
          onContinue: _onComplete,
        ),
      },
    );
  }
}
