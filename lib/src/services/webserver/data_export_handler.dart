import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ArchiveFile;
import 'package:logging/logging.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_result.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_limits.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/settings_export_section.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/export/deflated_segment.dart';
import 'package:reaprime/src/services/export/streaming_zip_writer.dart';
import 'package:reaprime/src/services/webserver/data_export/streaming_zip_reader.dart';
import 'package:reaprime/src/services/webserver/json_response.dart';
import 'package:reaprime/src/util/incremental_json_parser.dart';
import 'package:reaprime/src/util/temp_archive_files.dart';
import 'package:shelf_plus/shelf_plus.dart';

class _ImportExecutionCancelled implements Exception {
  const _ImportExecutionCancelled();
}

class _ImportAdmissionDeferred implements Exception {
  const _ImportAdmissionDeferred();
}

class InvalidBackupException implements Exception {
  final String message;
  final String reason;
  final Object? cause;

  const InvalidBackupException({
    required this.message,
    required this.reason,
    this.cause,
  });

  @override
  String toString() => 'InvalidBackupException: $reason';
}

class DataExportException implements Exception {
  final String message;
  final Set<String> failedSections;

  DataExportException({
    required this.message,
    required Set<String> failedSections,
  }) : failedSections = Set.unmodifiable(failedSections);

  @override
  String toString() => 'DataExportException: $message';
}

class DataExportOwnershipChangedException extends DataExportException {
  static const retryMessage = 'ownership changed during export; retry';

  DataExportOwnershipChangedException()
    : super(message: retryMessage, failedSections: const {});

  bool get retryable => true;
}

class DataExportArchive {
  final File file;
  final Future<void> Function() _verifyOwnership;
  final Future<void> Function()? _beforeDelivery;

  DataExportArchive(this.file, this._verifyOwnership, [this._beforeDelivery]);

  Future<void> verifyOwnership() => _verifyOwnership();

  Future<void> verifyReadyForDelivery() async {
    await _beforeDelivery?.call();
    await _verifyOwnership();
  }
}

class DataImportOutcome {
  final int recognizedSections;
  final DataTransferPhaseOutcome phase;
  final String? pendingImportId;

  const DataImportOutcome({
    required this.recognizedSections,
    required this.phase,
    this.pendingImportId,
  });

  Map<String, dynamic> get sectionResults => phase.sectionResults;

  Set<String> get failedSections => phase.sections.entries
      .where((entry) => entry.value.status != DataSectionStatus.complete)
      .map((entry) => entry.key)
      .toSet();

  bool get isPartial => phase.partial;

  bool get isFailed => phase.status == DataTransferStatus.failed;

  bool get hasFailures => !phase.complete;

  Map<String, dynamic> toJson() => {
    ...sectionResults,
    if (phase.status != DataTransferStatus.complete ||
        phase.error != null ||
        phase.message != null ||
        phase.cancellationRequested)
      ...phase.toMetadata(),
    if (pendingImportId != null) ...{
      'status': 'pending',
      'importId': pendingImportId,
      'message': phase.message,
    },
  };
}

class _PendingImport {
  _PendingImport({
    required this.id,
    required this.archive,
    required this.directory,
    required this.strategy,
    required this.sections,
    required this.authorizationRevalidator,
    required this.affectedPluginIds,
    required this.containsPluginStorage,
  });

  final String id;
  final File archive;
  final TempArchiveDir directory;
  final ConflictStrategy strategy;
  final List<String>? sections;
  final Set<String> affectedPluginIds;
  final bool containsPluginStorage;
  Future<bool> Function()? authorizationRevalidator;
  String status = 'pending';
  bool executing = false;
  bool mutationDispatched = false;
  bool mutationInFlight = false;
  bool cancellationRequested = false;
  DataImportOutcome? outcome;
  String? error;

  Map<String, dynamic> toJson() => {
    if (outcome != null) ...outcome!.toJson(),
    'status': status,
    'importId': id,
    if (status == 'pending' && cancellationRequested)
      'cancellationRequested': true,
    if (error != null) 'error': error,
  };
}

class DataExportHandler {
  static const int _currentFormatVersion = 1;

  final List<DataExportSection> _sections;
  final DataTransferLimits _limits;
  final Directory? _tempDirParent;
  final Logger _log = Logger('DataExportHandler');
  final Future<bool> Function()? pluginStorageRestoreSafe;
  final bool Function(Set<String> pluginIds)? pluginStorageSessionActive;
  final Future<void> Function()? beforeArchiveDelivery;
  final DeviceOperationAdmission? admission;
  final Map<String, _PendingImport> _pendingImports = {};
  Timer? _pendingTimer;
  Future<void> _pendingPump = Future<void>.value();
  Future<void> _pendingMutation = Future<void>.value();
  int _pendingEpoch = 0;
  bool _disposed = false;
  static const _maxPendingImports = 1;
  final Random _random = Random.secure();

  DataExportHandler({
    required this._sections,
    this._limits = const DataTransferLimits(),
    this._tempDirParent,
    this.pluginStorageRestoreSafe,
    this.pluginStorageSessionActive,
    this.beforeArchiveDelivery,
    this.admission,
  });

  List<String> get sectionKeys => List.unmodifiable(_sections.map(_sectionKey));

  DataTransferLimits get limits => _limits;

  Future<void> get pendingPumpSettled => _pendingPump;

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/data/export', _handleExport);
    app.post('/api/v1/data/import', _handleImport);
    app.get('/api/v1/data/import/<id>', _handlePendingStatus);
    app.delete('/api/v1/data/import/<id>', _handlePendingCancel);
    app.post('/api/v1/data/import/<id>/cancel', _handlePendingCancel);
  }

  Future<File> exportToZipFile(
    Directory tempDir, {
    List<String>? sections,
    bool extensionsAuthorized = true,
    Future<bool> Function()? authorizationRevalidator,
    void Function(String omission)? omissionSink,
  }) async {
    final archive = await exportToZipArchive(
      tempDir,
      sections: sections,
      extensionsAuthorized: extensionsAuthorized,
      authorizationRevalidator: authorizationRevalidator,
      omissionSink: omissionSink,
    );
    await archive.verifyOwnership();
    return archive.file;
  }

  Future<DataExportArchive> exportToZipArchive(
    Directory tempDir, {
    List<String>? sections,
    bool extensionsAuthorized = true,
    Future<bool> Function()? authorizationRevalidator,
    void Function(String omission)? omissionSink,
  }) async {
    final ownershipSnapshots = {
      for (final section in _sections)
        if (section is KvStoreExportSection &&
            (sections == null || sections.contains(_sectionKey(section))))
          section: section.captureOwnershipSnapshot(),
    };
    if (authorizationRevalidator != null &&
        ownershipSnapshots.values.any((snapshot) => snapshot.isNotEmpty)) {
      extensionsAuthorized = await authorizationRevalidator();
    }
    final writer = await StreamingZipWriter.create(
      destination: File('${tempDir.path}${Platform.pathSeparator}export.zip'),
      compressionLevel: 6,
      maxFilenameBytes: _limits.maxFilenameBytes,
      maxEntryCount: _limits.maxEntryCount,
      maxEntryUncompressedBytes: _limits.maxEntryUncompressedBytes,
      maxTotalUncompressedBytes: _limits.maxTotalUncompressedBytes,
      maxArchiveBytes: _limits.maxImportRequestBytes,
    );
    Future<void> verifyOwnership() async {
      for (final entry in ownershipSnapshots.entries) {
        final current = entry.key.captureOwnershipSnapshot();
        if (!_sameOwnershipSnapshot(entry.value, current)) {
          throw DataExportOwnershipChangedException();
        }
      }
    }

    try {
      final metadata = {
        'formatVersion': _currentFormatVersion,
        'appVersion': BuildInfo.version,
        'buildNumber': BuildInfo.buildNumber,
        'commitSha': BuildInfo.commitShort,
        'branch': BuildInfo.branch,
        'exportTimestamp': DateTime.now().toUtc().toIso8601String(),
        'platform': Platform.operatingSystem,
      };
      final metadataEntry = writer.addEntry('metadata.json');
      _writeFragment(metadataEntry, jsonEncode(metadata));
      metadataEntry.close();

      final failedSections = <String>{};

      for (final section in _sections) {
        if (sections != null && !sections.contains(_sectionKey(section))) {
          continue;
        }
        try {
          final entry = writer.addEntry(section.filename);
          final sink = _EntryJsonSink(entry, _limits);
          await runZoned(
            () => section.exportJson(sink),
            zoneValues: {
              if (section is KvStoreExportSection) ...{
                kvStoreExtensionAuthorizationZoneKey: extensionsAuthorized,
                kvStoreOwnershipSnapshotZoneKey: ownershipSnapshots[section],
              },
              ...?omissionSink == null
                  ? null
                  : {kvStoreOmissionZoneKey: omissionSink},
            },
          );
          entry.close();
        } catch (e, st) {
          _log.severe('Error exporting ${section.filename}', e, st);
          failedSections.add(_sectionKey(section));
        }
      }

      await verifyOwnership();

      if (failedSections.isNotEmpty) {
        throw DataExportException(
          message: 'Failed to export section(s): ${failedSections.join(', ')}.',
          failedSections: failedSections,
        );
      }

      await writer.close();
      await verifyOwnership();
      return DataExportArchive(
        writer.file,
        verifyOwnership,
        beforeArchiveDelivery,
      );
    } catch (e) {
      await writer.abort();
      rethrow;
    }
  }

  bool _sameOwnershipSnapshot(
    Iterable<PluginStorageOwnershipRecord> first,
    Iterable<PluginStorageOwnershipRecord> second,
  ) {
    String key(PluginStorageOwnershipRecord record) =>
        '${record.namespace.toLowerCase()}\u0000${record.pluginId}';
    return {for (final record in first) key(record)}.length ==
            {for (final record in second) key(record)}.length &&
        {for (final record in first) key(record)}.containsAll(second.map(key));
  }

  void _writeFragment(ZipEntrySink entry, String fragment) {
    entry.write(Uint8List.fromList(utf8.encode(fragment)));
  }

  Future<Response> _handleExport(Request request) async {
    final tempDir = await TempArchiveDir.create('reaprime-export-');
    try {
      final revalidator =
          request.context[extensionManagementRevalidatorContextKey]
              is ExtensionManagementRevalidator
          ? (request.context[extensionManagementRevalidatorContextKey]
                as ExtensionManagementRevalidator)
          : null;
      final archive = await exportToZipArchive(
        tempDir.directory,
        authorizationRevalidator: revalidator?.current,
      );
      final length = await archive.file.length();
      await archive.verifyReadyForDelivery();

      final timestamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final fileName = 'decent_export_$timestamp.zip';

      return Response.ok(
        _fileStream(
          archive.file,
          onBeforeRead: archive.verifyOwnership,
          onDone: tempDir.dispose,
        ),
        headers: {
          'Content-Type': 'application/zip',
          'Content-Disposition': 'attachment; filename="$fileName"',
          'Content-Length': '$length',
        },
      );
    } on DataExportOwnershipChangedException catch (e) {
      await tempDir.dispose();
      return Response(
        409,
        body: jsonEncode({
          'error': 'ownership_changed',
          'message': e.message,
          'retryable': e.retryable,
        }),
        headers: {'content-type': 'application/json'},
      );
    } on DataExportException catch (e) {
      await tempDir.dispose();
      return jsonError({
        'error': 'Export failed',
        'message': e.message,
        'sections': e.failedSections.toList(growable: false),
      });
    } catch (e, st) {
      _log.severe('Error in _handleExport', e, st);
      await tempDir.dispose();
      return jsonError({'error': 'Internal server error', 'message': '$e'});
    }
  }

  Stream<List<int>> _fileStream(
    File file, {
    required Future<void> Function() onBeforeRead,
    required Future<void> Function() onDone,
  }) async* {
    try {
      await onBeforeRead();
      yield* file.openRead();
    } finally {
      await onDone();
    }
  }

  Future<DataImportOutcome> importFromZipFile(
    File zipFile,
    ConflictStrategy strategy, {
    List<String>? sections,
    bool extensionsAuthorized = true,
    Future<bool> Function()? authorizationRevalidator,
    Future<bool> Function()? executionGuard,
    void Function()? mutationDispatched,
    void Function()? mutationSettled,
    bool allowDeferral = true,
  }) async {
    final StreamingZipReader reader;
    try {
      reader = await StreamingZipReader.open(zipFile, _limits);
    } on ZipReadException catch (e) {
      throw InvalidBackupException(
        message: 'Could not read the backup ZIP archive: ${e.message}',
        reason: e.reason,
        cause: e,
      );
    }

    TempArchiveDir? jsonTempDir;
    try {
      jsonTempDir = await TempArchiveDir.create(
        'reaprime-import-json-',
        parent: _tempDirParent,
      );
      final jsonFile = File(jsonTempDir.filePath('section.json'));
      final selectedSectionKeys = _resolveImportSectionKeys(sections);
      final sectionsByKey = {
        for (final section in _sections) _sectionKey(section): section,
      };
      final entriesByKey = <String, ArchiveFile>{};
      for (final key in selectedSectionKeys) {
        final section = sectionsByKey[key]!;
        final entry = reader.findEntry(section.filename);
        if (entry != null) entriesByKey[key] = entry;
      }

      final metadataEntry = reader.findEntry('metadata.json');
      reader.preflightSelectedEntries([
        ...entriesByKey.values.map((entry) => entry.name),
        if (metadataEntry != null) metadataEntry.name,
      ]);

      final sourcePlatform = await _readMetadata(reader, jsonFile);
      if (entriesByKey.isEmpty) {
        throw const InvalidBackupException(
          message: 'The archive does not contain any recognized data sections.',
          reason: 'no_recognized_sections',
        );
      }
      for (final entry in entriesByKey.entries) {
        await _validateSection(
          reader,
          sectionsByKey[entry.key]!,
          entry.value,
          jsonFile,
          extensionsAuthorized: extensionsAuthorized,
        );
      }

      final affectedPluginIds = await _ownedPluginStorageIds(
        reader,
        entriesByKey,
        sectionsByKey,
        jsonFile,
      );
      final containsPluginStorage = affectedPluginIds.isNotEmpty;
      final containsSensitiveSettings = entriesByKey.keys.any(
        (key) => sectionsByKey[key] is SettingsExportSection,
      );
      var effectiveExtensionsAuthorized = extensionsAuthorized;
      if ((containsPluginStorage || containsSensitiveSettings) &&
          authorizationRevalidator != null) {
        try {
          effectiveExtensionsAuthorized =
              extensionsAuthorized && await authorizationRevalidator();
        } catch (error, stackTrace) {
          _log.warning(
            'Import authorization revalidation failed',
            error,
            stackTrace,
          );
          return DataImportOutcome(
            recognizedSections: entriesByKey.length,
            phase: DataTransferPhaseOutcome.failed(
              error: 'Authorization revoked',
              message: 'The import authority could not be revalidated.',
              reason: 'authorization_revoked',
            ),
          );
        }
      }
      if (containsPluginStorage && !effectiveExtensionsAuthorized) {
        return DataImportOutcome(
          recognizedSections: entriesByKey.length,
          phase: DataTransferPhaseOutcome.failed(
            error: 'Authorization revoked',
            message: 'The import contains protected plugin storage.',
            reason: 'authorization_revoked',
          ),
        );
      }
      Future<DataImportOutcome?> deferWholeImport() async {
        if (authorizationRevalidator == null) {
          return DataImportOutcome(
            recognizedSections: entriesByKey.length,
            phase: DataTransferPhaseOutcome.failed(
              error: 'Authorization revalidation unavailable',
              message: 'Deferred plugin storage import cannot be authorized.',
              reason: 'authorization_revalidation_unavailable',
            ),
          );
        }
        try {
          final pending = await _deferImport(
            zipFile,
            strategy,
            sections,
            authorizationRevalidator,
            affectedPluginIds,
            containsPluginStorage,
          );
          return DataImportOutcome(
            recognizedSections: entriesByKey.length,
            phase: DataTransferPhaseOutcome.deferred(importId: pending.id),
            pendingImportId: pending.id,
          );
        } on StateError catch (error) {
          return DataImportOutcome(
            recognizedSections: entriesByKey.length,
            phase: DataTransferPhaseOutcome.failed(
              error: 'Import deferred capacity exceeded',
              message: '$error',
              reason: 'deferred_capacity',
            ),
          );
        }
      }

      if (containsPluginStorage &&
          pluginStorageSessionActive != null &&
          pluginStorageSessionActive!(affectedPluginIds)) {
        if (!allowDeferral) throw const _ImportAdmissionDeferred();
        final deferred = await deferWholeImport();
        return deferred!;
      }

      if (allowDeferral &&
          containsPluginStorage &&
          pluginStorageRestoreSafe != null &&
          !await _isPluginStorageRestoreSafe()) {
        final deferred = await deferWholeImport();
        return deferred!;
      }

      RestorationLease? restorationLease;
      if (containsPluginStorage && admission != null) {
        if (pluginStorageSessionActive != null &&
            pluginStorageSessionActive!(affectedPluginIds)) {
          if (!allowDeferral) throw const _ImportAdmissionDeferred();
          final deferred = await deferWholeImport();
          return deferred!;
        }
        final result = admission!.tryAcquireRestoration();
        if (result.isRefused) {
          if (result.code == AdmissionRefusalCode.shutdown) {
            throw const StorageOperationException(StorageErrorCode.maintenance);
          }
          if (!allowDeferral) {
            if (result.code == AdmissionRefusalCode.activeOperation) {
              throw const _ImportAdmissionDeferred();
            }
            throw const StorageOperationException(StorageErrorCode.maintenance);
          }
          final deferred = await deferWholeImport();
          return deferred!;
        }
        restorationLease = result.value;
        if (pluginStorageSessionActive != null &&
            pluginStorageSessionActive!(affectedPluginIds)) {
          admission!.release(restorationLease!);
          if (!allowDeferral) throw const _ImportAdmissionDeferred();
          final deferred = await deferWholeImport();
          return deferred!;
        }
      }

      try {
        final results = <String, dynamic>{};
        String? storeRefusal;
        var cancellationRequested = false;
        try {
          if (executionGuard != null && !await executionGuard()) {
            throw const _ImportExecutionCancelled();
          }
          for (final key in [
            ...entriesByKey.keys.where(
              (key) => sectionsByKey[key] is KvStoreExportSection,
            ),
            ...entriesByKey.keys.where(
              (key) => sectionsByKey[key] is! KvStoreExportSection,
            ),
          ]) {
            if (executionGuard != null && !await executionGuard()) {
              throw const _ImportExecutionCancelled();
            }
            final section = sectionsByKey[key]!;
            if (storeRefusal != null) {
              results[key] = {
                'errors': [storeRefusal],
              };
              continue;
            }

            try {
              var result = await _importSection(
                reader,
                section,
                entriesByKey[key]!,
                strategy,
                jsonFile,
                extensionsAuthorized: effectiveExtensionsAuthorized,
                authorizationRevalidator: authorizationRevalidator,
                restorationLease: restorationLease,
                executionGuard: executionGuard,
                mutationDispatched: mutationDispatched,
                mutationSettled: mutationSettled,
              );

              if (section.filename == 'settings.json' &&
                  sourcePlatform != null &&
                  sourcePlatform != Platform.operatingSystem) {
                final warnings = List<String>.from(result.warnings);
                warnings.add(
                  'Device preferences imported from \'$sourcePlatform\' may not '
                  'work on \'${Platform.operatingSystem}\' — device IDs are '
                  'platform-specific. Devices will need to be re-paired.',
                );
                result = SectionImportResult(
                  imported: result.imported,
                  skipped: result.skipped,
                  errors: result.errors,
                  warnings: warnings,
                );
              }
              if (result.errors.isNotEmpty &&
                  result.imported == 0 &&
                  result.skipped == 0) {
                results[key] = {'errors': result.errors};
              } else {
                results[key] = result.toJson();
              }
            } on StorageOperationException catch (e) {
              storeRefusal =
                  '${section.filename} could not be restored while plugin '
                  'storage is busy (${e.code.wireName}). Nothing was imported; '
                  'retry once plugin storage settles or after restarting the app.';
              results[key] = {
                'errors': [storeRefusal],
              };
            } catch (e, st) {
              if (e is InvalidBackupException ||
                  e is _ImportExecutionCancelled) {
                rethrow;
              }
              _log.severe('Error importing ${section.filename}', e, st);
              results[key] = {
                'errors': ['Failed to process ${section.filename}: $e'],
              };
            }
          }
        } on _ImportExecutionCancelled {
          cancellationRequested = true;
        }

        final expectedSections = sections == null
            ? results.keys.toList(growable: false)
            : selectedSectionKeys;
        var phase = DataTransferPhaseOutcome.fromSections(
          rawSections: results,
          expectedSections: expectedSections,
        );
        if (cancellationRequested) {
          final committed = phase.sections.values.any(
            (section) => section.hasProgress,
          );
          phase = DataTransferPhaseOutcome(
            status: phase.status == DataTransferStatus.complete
                ? committed
                      ? DataTransferStatus.partial
                      : DataTransferStatus.failed
                : phase.status,
            sections: phase.sections,
            error: 'Import cancelled',
            message: committed
                ? 'Import cancellation requested after committed sections.'
                : 'Import cancellation requested before any section committed.',
            reason: 'cancelled',
            cancellationRequested: true,
          );
        }
        return DataImportOutcome(
          recognizedSections: entriesByKey.length,
          phase: phase,
        );
      } finally {
        if (restorationLease != null) {
          admission?.release(restorationLease);
        }
      }
    } finally {
      await reader.close();
      await jsonTempDir?.dispose();
    }
  }

  Future<void> _validateSection(
    StreamingZipReader reader,
    DataExportSection section,
    ArchiveFile entry,
    File jsonFile, {
    required bool extensionsAuthorized,
  }) async {
    try {
      await reader.writeEntryToFile(entry, jsonFile);
      final validator = _FileJsonInput(jsonFile, _limits);
      final kind = await validator.open();
      if (section is KvStoreExportSection) {
        await runZoned(
          () => section.validateJson(validator),
          zoneValues: {
            kvStoreExtensionAuthorizationZoneKey: extensionsAuthorized,
          },
        );
      } else {
        final expected = section.jsonEventDepth == 1
            ? JsonContainerKind.array
            : JsonContainerKind.object;
        if (kind != expected) {
          throw const JsonStreamFormatException(
            'Unexpected section JSON root.',
          );
        }
        await for (final _ in validator.valuesAtDepth(
          section.jsonEventDepth,
        )) {}
      }
    } on ZipReadException catch (e) {
      throw InvalidBackupException(
        message: 'Could not read the backup ZIP archive: ${e.message}',
        reason: e.reason,
        cause: e,
      );
    } on InvalidPluginStorageOwnershipClaims {
      throw const InvalidBackupException(
        message: 'The backup archive contains invalid ownership claims.',
        reason: 'invalid_ownership_claims',
      );
    } on JsonStreamFormatException catch (e, st) {
      _log.warning('Section ${section.filename} failed validation', e, st);
      throw InvalidBackupException(
        message: 'The ${section.filename} entry is invalid: ${e.message}',
        reason: 'invalid_section_json',
        cause: e,
      );
    } finally {
      if (await jsonFile.exists()) await jsonFile.delete();
    }
  }

  Future<SectionImportResult> _importSection(
    StreamingZipReader reader,
    DataExportSection section,
    ArchiveFile entry,
    ConflictStrategy strategy,
    File jsonFile, {
    required bool extensionsAuthorized,
    Future<bool> Function()? authorizationRevalidator,
    RestorationLease? restorationLease,
    Future<bool> Function()? executionGuard,
    void Function()? mutationDispatched,
    void Function()? mutationSettled,
  }) async {
    try {
      if (executionGuard != null && !await executionGuard()) {
        throw const _ImportExecutionCancelled();
      }
      await reader.writeEntryToFile(entry, jsonFile);
      if (executionGuard != null && !await executionGuard()) {
        throw const _ImportExecutionCancelled();
      }
      final input = _FileJsonInput(jsonFile, _limits);
      final isKvStore = section is KvStoreExportSection;
      if (!isKvStore) mutationDispatched?.call();
      try {
        return await runZoned(
          () => section is SettingsExportSection
              ? section.importJson(
                  input,
                  strategy,
                  extensionsAuthorized: extensionsAuthorized,
                )
              : section.importJson(input, strategy),
          zoneValues: {
            ...?(authorizationRevalidator == null
                ? null
                : {
                    kvStoreCurrentAuthorizationZoneKey:
                        authorizationRevalidator,
                  }),
            if (section is KvStoreExportSection) ...{
              kvStoreExtensionAuthorizationZoneKey: extensionsAuthorized,
              ...?(pluginStorageRestoreSafe == null
                  ? null
                  : {kvStoreRestoreSafetyZoneKey: pluginStorageRestoreSafe}),
              ...?(restorationLease == null
                  ? null
                  : {kvStoreRestorationLeaseZoneKey: restorationLease}),
              ...?(executionGuard == null
                  ? null
                  : {kvStoreExecutionGuardZoneKey: executionGuard}),
              ...?(mutationDispatched == null
                  ? null
                  : {kvStoreMutationDispatchedZoneKey: mutationDispatched}),
              ...?(mutationSettled == null
                  ? null
                  : {kvStoreMutationSettledZoneKey: mutationSettled}),
            },
          },
        );
      } finally {
        if (!isKvStore) mutationSettled?.call();
      }
    } on ZipReadException catch (e) {
      throw InvalidBackupException(
        message: 'Could not read the backup ZIP archive: ${e.message}',
        reason: e.reason,
        cause: e,
      );
    } finally {
      if (await jsonFile.exists()) await jsonFile.delete();
    }
  }

  Future<Response> _handleImport(Request request) async {
    final onConflict = request.url.queryParameters['onConflict'] ?? 'skip';
    final ConflictStrategy strategy;
    switch (onConflict) {
      case 'skip':
        strategy = ConflictStrategy.skip;
      case 'overwrite':
        strategy = ConflictStrategy.overwrite;
      default:
        return jsonBadRequest({
          'error': 'Invalid onConflict value',
          'message': 'Valid values: skip, overwrite',
        });
    }

    final tempDir = await TempArchiveDir.create(
      'reaprime-import-',
      parent: _tempDirParent,
    );
    try {
      final zipFile = File(tempDir.filePath('import.zip'));
      final raf = await zipFile.open(mode: FileMode.write);
      var received = 0;
      try {
        await for (final chunk in request.read().timeout(
          _limits.syncIdleTimeout,
        )) {
          received += chunk.length;
          if (received > _limits.maxImportRequestBytes) {
            throw const InvalidBackupException(
              message: 'The import archive exceeds the size limit.',
              reason: 'request_too_large',
            );
          }
          raf.writeFromSync(chunk);
        }
      } finally {
        await raf.close();
      }

      final authorizationRevalidator =
          request.context[extensionManagementRevalidatorContextKey]
              is ExtensionManagementRevalidator
          ? (request.context[extensionManagementRevalidatorContextKey]
                as ExtensionManagementRevalidator)
          : null;
      var extensionsAuthorized = false;
      Future<bool> Function()? liveAuthorization;
      if (authorizationRevalidator != null) {
        try {
          extensionsAuthorized = await authorizationRevalidator.current();
        } catch (error, stackTrace) {
          _log.warning(
            'Import authorization revalidation failed',
            error,
            stackTrace,
          );
        }
        var useInitialDecision = true;
        liveAuthorization = () async {
          if (useInitialDecision) {
            useInitialDecision = false;
            return extensionsAuthorized;
          }
          return authorizationRevalidator.current();
        };
      }
      final outcome = await importFromZipFile(
        zipFile,
        strategy,
        extensionsAuthorized: extensionsAuthorized,
        authorizationRevalidator: liveAuthorization,
      );
      if (outcome.pendingImportId != null) {
        return Response(
          202,
          body: jsonEncode(outcome.toJson()),
          headers: {'content-type': 'application/json'},
        );
      }
      return outcome.hasFailures
          ? jsonMultiStatus(outcome.toJson())
          : jsonOk(outcome.toJson());
    } on InvalidBackupException catch (e) {
      _log.warning('Import rejected: ${e.reason}', e);
      return jsonBadRequest({
        'error': 'Invalid backup archive',
        'message': e.message,
        if (e.reason == 'too_many_entries') 'reason': e.reason,
      });
    } on TimeoutException {
      return jsonRequestTimeout({
        'error': 'Request body timed out',
        'message': 'The import body stopped arriving.',
      });
    } catch (e, st) {
      _log.severe('Error in _handleImport', e, st);
      return jsonError({'error': 'Internal server error', 'message': '$e'});
    } finally {
      await tempDir.dispose();
    }
  }

  Future<Set<String>> _ownedPluginStorageIds(
    StreamingZipReader reader,
    Map<String, ArchiveFile> entriesByKey,
    Map<String, DataExportSection> sectionsByKey,
    File jsonFile,
  ) async {
    final pluginIds = <String>{};
    for (final entry in entriesByKey.entries) {
      final section = sectionsByKey[entry.key];
      if (section is! KvStoreExportSection) continue;
      await reader.writeEntryToFile(entry.value, jsonFile);
      try {
        pluginIds.addAll(
          await section.ownedStorageIds(_FileJsonInput(jsonFile, _limits)),
        );
      } finally {
        if (await jsonFile.exists()) await jsonFile.delete();
      }
    }
    return pluginIds;
  }

  Future<bool> _isPluginStorageRestoreSafe() async {
    try {
      return await pluginStorageRestoreSafe!();
    } catch (error, stackTrace) {
      _log.warning(
        'Plugin storage restore safety check failed',
        error,
        stackTrace,
      );
      return false;
    }
  }

  String _newImportId() {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    final id = base64UrlEncode(bytes).replaceAll('=', '');
    return _pendingImports.containsKey(id) ? _newImportId() : id;
  }

  Future<_PendingImport> _deferImport(
    File zipFile,
    ConflictStrategy strategy,
    List<String>? sections,
    Future<bool> Function()? authorizationRevalidator,
    Set<String> affectedPluginIds,
    bool containsPluginStorage,
  ) => _withPendingMutation(() async {
    if (_disposed) throw StateError('Import handler has been disposed');
    final active = _pendingImports.values.where(
      (pending) => pending.status == 'pending' || pending.executing,
    );
    if (active.length >= _maxPendingImports) {
      throw StateError('Only one deferred import may be pending at a time');
    }
    final pendingDir = await TempArchiveDir.create(
      'reaprime-pending-import-',
      parent: _tempDirParent,
    );
    try {
      final archive = File(pendingDir.filePath('import.zip'));
      await zipFile.copy(archive.path);
      if (_disposed) throw StateError('Import handler has been disposed');
      final pending = _PendingImport(
        id: _newImportId(),
        archive: archive,
        directory: pendingDir,
        strategy: strategy,
        sections: sections == null ? null : List.unmodifiable(sections),
        authorizationRevalidator: authorizationRevalidator,
        affectedPluginIds: Set.unmodifiable(affectedPluginIds),
        containsPluginStorage: containsPluginStorage,
      );
      _pendingImports[pending.id] = pending;
      _trimTerminalImports();
      _pendingTimer ??= Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => unawaited(_pumpPendingImports()),
      );
      return pending;
    } catch (_) {
      await pendingDir.dispose();
      rethrow;
    }
  });

  Future<T> _withPendingMutation<T>(Future<T> Function() action) {
    final previous = _pendingMutation;
    final next = Completer<void>();
    _pendingMutation = next.future;
    return previous.then((_) => action()).whenComplete(next.complete);
  }

  Future<void> _pumpPendingImports() {
    final previous = _pendingPump;
    final next = previous.then((_) => _pumpPendingImportsSerial());
    _pendingPump = next.catchError((_) {});
    return next;
  }

  Future<void> _pumpPendingImportsSerial() async {
    final epoch = _pendingEpoch;
    for (final pending in _pendingImports.values.toList()) {
      if (!_pendingUsable(pending, epoch)) continue;
      final revalidator = pending.authorizationRevalidator;
      if (revalidator != null) {
        bool authorized;
        try {
          authorized = await revalidator();
        } catch (_) {
          authorized = false;
        }
        if (!_pendingUsable(pending, epoch)) continue;
        if (!authorized) {
          pending.status = 'cancelled';
          pending.authorizationRevalidator = null;
          await _deletePendingArchive(pending);
          _trimTerminalImports();
          continue;
        }
      }
      if (pending.containsPluginStorage &&
          pluginStorageSessionActive != null &&
          pluginStorageSessionActive!(pending.affectedPluginIds)) {
        continue;
      }
      if (pending.containsPluginStorage) {
        final safe = await _isPluginStorageRestoreSafe();
        if (!_pendingUsable(pending, epoch)) continue;
        if (!safe) continue;
      }
      pending.executing = true;
      var keepPending = false;
      void mutationDispatched() {
        pending.mutationDispatched = true;
        pending.mutationInFlight = true;
      }

      void mutationSettled() {
        pending.mutationInFlight = false;
      }

      try {
        final outcome = await importFromZipFile(
          pending.archive,
          pending.strategy,
          sections: pending.sections,
          extensionsAuthorized: true,
          authorizationRevalidator: revalidator,
          allowDeferral: false,
          executionGuard: () async => _pendingUsable(pending, epoch),
          mutationDispatched: mutationDispatched,
          mutationSettled: mutationSettled,
        );
        if (!_pendingUsable(pending, epoch) && !pending.mutationDispatched) {
          if (pending.cancellationRequested) {
            pending.status = 'cancelled';
          }
          continue;
        }
        pending.outcome = outcome;
        pending.status = outcome.phase.complete ? 'completed' : 'failed';
      } on _ImportAdmissionDeferred {
        keepPending = true;
      } catch (error) {
        if (!_pendingUsable(pending, epoch) && !pending.mutationDispatched) {
          if (pending.cancellationRequested) {
            pending.status = 'cancelled';
          }
          continue;
        }
        pending.error = '$error';
        pending.status = 'failed';
      } finally {
        pending.executing = false;
        if (!keepPending) {
          pending.authorizationRevalidator = null;
          await _deletePendingArchive(pending);
          _trimTerminalImports();
        }
      }
    }
    if (!_disposed &&
        _pendingImports.values.every(
          (pending) => pending.status != 'pending' && !pending.executing,
        )) {
      _pendingTimer?.cancel();
      _pendingTimer = null;
    }
  }

  bool _pendingUsable(_PendingImport pending, int epoch) =>
      !_disposed &&
      epoch == _pendingEpoch &&
      pending.status == 'pending' &&
      (!pending.cancellationRequested || pending.mutationInFlight);

  void _trimTerminalImports() {
    const maxTerminalImports = 16;
    final terminal = _pendingImports.values
        .where((pending) => !pending.executing && pending.status != 'pending')
        .toList();
    while (terminal.length > maxTerminalImports) {
      final removed = terminal.removeAt(0);
      _pendingImports.remove(removed.id);
    }
  }

  Future<Response> _handlePendingStatus(Request request) async {
    final refusal = await requireLiveExtensionManagement(
      request,
      action: 'GET /api/v1/data/import status',
    );
    if (refusal != null) return refusal;
    final id = request.params['id'];
    final pending = id == null ? null : _pendingImports[id];
    if (pending == null) return Response.notFound('Not found');
    return Response(
      pending.status == 'pending' || pending.executing ? 202 : 200,
      body: jsonEncode(pending.toJson()),
      headers: {'content-type': 'application/json'},
    );
  }

  Future<Response> _handlePendingCancel(Request request) async {
    final refusal = await requireLiveExtensionManagement(
      request,
      action: '${request.method} /api/v1/data/import cancel',
    );
    if (refusal != null) return refusal;
    final id = request.params['id'];
    final pending = id == null ? null : _pendingImports[id];
    if (pending == null) return Response.notFound('Not found');
    if (pending.status == 'pending') {
      if (pending.executing && pending.mutationDispatched) {
        pending.cancellationRequested = true;
      } else {
        pending.status = 'cancelled';
        pending.authorizationRevalidator = null;
        _pendingEpoch++;
        if (!pending.executing) {
          await _deletePendingArchive(pending);
          _trimTerminalImports();
        }
      }
    }
    return Response(
      200,
      body: jsonEncode(pending.toJson()),
      headers: {'content-type': 'application/json'},
    );
  }

  Future<void> _deletePendingArchive(_PendingImport pending) async {
    try {
      await pending.directory.dispose();
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pendingEpoch++;
    _pendingTimer?.cancel();
    _pendingTimer = null;
    for (final pending in _pendingImports.values) {
      if (pending.status == 'pending' && !pending.executing) {
        pending.status = 'cancelled';
        pending.authorizationRevalidator = null;
      }
    }
    await _pendingPump;
    for (final pending in _pendingImports.values) {
      pending.authorizationRevalidator = null;
      await _deletePendingArchive(pending);
    }
    _pendingImports.clear();
  }

  Future<String?> _readMetadata(
    StreamingZipReader reader,
    File jsonFile,
  ) async {
    final metadataFile = reader.findEntry('metadata.json');
    if (metadataFile == null) {
      _log.warning('Import archive missing metadata.json');
      return null;
    }

    final Uint8List bytes;
    try {
      await reader.writeEntryToFile(
        metadataFile,
        jsonFile,
        maxBytes: _limits.maxMetadataBytes,
      );
      bytes = await jsonFile.readAsBytes();
    } on ZipReadException catch (e) {
      throw InvalidBackupException(
        message: 'Could not read the backup metadata: ${e.message}',
        reason: e.reason,
        cause: e,
      );
    } finally {
      if (await jsonFile.exists()) await jsonFile.delete();
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (e, st) {
      _log.severe('Error decoding backup metadata', e, st);
      throw InvalidBackupException(
        message: 'The archive metadata is invalid.',
        reason: 'invalid_metadata_json',
        cause: e,
      );
    }

    if (decoded is! Map) {
      throw const InvalidBackupException(
        message: 'The archive metadata is invalid.',
        reason: 'metadata_not_object',
      );
    }

    final metadata = Map<String, dynamic>.from(decoded);
    final formatVersion = metadata['formatVersion'];
    if (formatVersion != null && formatVersion is! int) {
      throw const InvalidBackupException(
        message: 'The archive metadata formatVersion must be an integer.',
        reason: 'invalid_format_version_type',
      );
    }
    if (formatVersion is int && formatVersion > _currentFormatVersion) {
      throw InvalidBackupException(
        message:
            'This archive was created with format version $formatVersion, '
            'but this app only supports up to version $_currentFormatVersion. '
            'Please update the app.',
        reason: 'unsupported_format_version',
      );
    }

    final sourcePlatform = metadata['platform'];
    if (sourcePlatform != null && sourcePlatform is! String) {
      throw const InvalidBackupException(
        message: 'The archive metadata is invalid.',
        reason: 'invalid_platform_type',
      );
    }
    return sourcePlatform as String?;
  }

  List<String> _resolveImportSectionKeys(List<String>? sections) {
    if (sections == null) return sectionKeys;

    final requested = <String>[];
    for (final key in sections) {
      if (!requested.contains(key)) requested.add(key);
    }
    final unknown = requested
        .where((key) => !sectionKeys.contains(key))
        .toList();
    if (unknown.isNotEmpty) {
      throw InvalidBackupException(
        message: 'Unknown requested backup section(s): ${unknown.join(', ')}',
        reason: 'unknown_selected_section',
      );
    }

    return requested;
  }

  String _sectionKey(DataExportSection section) =>
      section.filename.replaceAll('.json', '');
}

class _EntryJsonSink implements JsonSink {
  final ZipEntrySink _entry;
  final DataTransferLimits _limits;

  _EntryJsonSink(this._entry, this._limits);

  @override
  void writeRaw(String fragment) {
    final encoded = utf8.encode(fragment);
    _checkRecordSize(encoded.length);
    _entry.write(encoded);
  }

  @override
  void writeDeflated(DeflatedSegment segment) {
    _checkRecordSize(segment.uncompressedLength);
    _entry.writeDeflated(segment);
  }

  void _checkRecordSize(int length) {
    if (length > _limits.maxRecordBytes) {
      throw DataExportException(
        message: 'A data record exceeds the maximum size limit.',
        failedSections: const {},
      );
    }
  }
}

class _FileJsonInput implements SectionJsonInput {
  final File _file;
  final DataTransferLimits _limits;

  _FileJsonInput(this._file, this._limits);

  @override
  Future<JsonContainerKind> open() async {
    await for (final chunk in _file.openRead()) {
      for (final byte in chunk) {
        if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) {
          continue;
        }
        if (byte == 0x7B) return JsonContainerKind.object;
        if (byte == 0x5B) return JsonContainerKind.array;
        throw const JsonStreamFormatException(
          'The JSON payload must be an object or array.',
        );
      }
    }
    throw const JsonStreamFormatException('The JSON payload is empty.');
  }

  @override
  Stream<JsonValueEvent> valuesAtDepth(
    int depth, {
    void Function(
      int depth,
      List<String> keys,
      JsonContainerKind? containerKind,
    )?
    onValueStart,
  }) async* {
    final parser = IncrementalJsonParser(
      eventDepth: depth,
      maxValueBytes: _limits.maxRecordBytes,
      maxKeyBytes: _limits.maxKeyBytes,
      maxNestingDepth: _limits.maxNestingDepth,
      onValueStart: onValueStart,
    );
    try {
      final textStream = utf8.decoder.bind(_file.openRead());
      await for (final text in textStream) {
        parser.feed(text);
        for (final event in parser.drain()) {
          yield event;
        }
      }
      parser.finish();
      for (final event in parser.drain()) {
        yield event;
      }
    } on JsonStreamFormatException {
      rethrow;
    } catch (e) {
      throw JsonStreamFormatException('Failed to parse section JSON: $e');
    }
  }

  @override
  Future<Object?> readWhole() async {
    Object? value;
    var seen = 0;
    await for (final event in valuesAtDepth(0)) {
      value = event.value;
      seen++;
      if (seen > 1) {
        throw const JsonStreamFormatException(
          'The JSON payload must contain a single value.',
        );
      }
    }
    if (seen == 0) {
      throw const JsonStreamFormatException('The JSON payload is empty.');
    }
    return value;
  }
}

extension DataExportSectionJsonDepth on DataExportSection {
  int get jsonEventDepth => switch (filename) {
    'store.json' => 3,
    'settings.json' || 'workflow.json' => 0,
    _ => 1,
  };
}
