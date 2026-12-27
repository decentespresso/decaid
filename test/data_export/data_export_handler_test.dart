import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/database/shot_export_encoder.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/shot_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_limits.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_result.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/workflow_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import 'streaming_test_helpers.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/shot_event_storage.dart';
import '../helpers/workflow_import_mock_de1.dart';
import '../plugins/plugin_test_helpers.dart';

void corruptCentralDirectoryCrc(List<int> zipBytes, String filename) {
  final nameBytes = utf8.encode(filename);
  var namePosition = -1;
  for (var i = 0; i <= zipBytes.length - nameBytes.length; i++) {
    var matches = true;
    for (var j = 0; j < nameBytes.length; j++) {
      if (zipBytes[i + j] != nameBytes[j]) {
        matches = false;
        break;
      }
    }
    if (matches) namePosition = i;
  }
  if (namePosition < 0) throw StateError('$filename not found');
  zipBytes[namePosition - 46 + 16] ^= 0xFF;
}

class MockExportSection implements DataExportSection {
  @override
  final String filename;

  final Object? exportData;
  final SectionImportResult importResult;
  final bool failExport;
  final String? importPayload;

  ConflictStrategy? lastStrategy;
  int importCalls = 0;

  int maxFragmentLength = 0;

  MockExportSection({
    required this.filename,
    this.exportData = const {'mock': true},
    this.importResult = const SectionImportResult(imported: 1),
    this.failExport = false,
    this.importPayload,
  });

  @override
  Future<void> exportJson(JsonSink output) async {
    if (failExport) throw Exception('Export failed');
    final fragment = jsonEncode(exportData);
    maxFragmentLength = fragment.length > maxFragmentLength
        ? fragment.length
        : maxFragmentLength;
    output.writeRaw(fragment);
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    importCalls++;
    lastStrategy = strategy;
    if (importPayload != null) {
      final validator = StringJsonInput(importPayload!);
      await for (final _ in validator.valuesAtDepth(1)) {}
      return importResult;
    }
    return importResult;
  }
}

class _ThrowingImportSection implements DataExportSection {
  _ThrowingImportSection(this.filename);

  @override
  final String filename;

  @override
  Future<void> exportJson(JsonSink output) async => output.writeRaw('[]');

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async => throw StateError('later section failed');
}

class _CountingRestoreAdmission extends DeviceOperationAdmission {
  int refusedMachineWriteAttempts = 0;

  @override
  AdmissionResult<HostOperationLease> tryAcquireHostOperation(
    HostOperationKind kind,
  ) {
    final result = super.tryAcquireHostOperation(kind);
    if (kind == HostOperationKind.machineWrite &&
        result.code == AdmissionRefusalCode.restorationInProgress) {
      refusedMachineWriteAttempts++;
    }
    return result;
  }
}

class _BoundedSpinAdmission extends DeviceOperationAdmission {
  int machineWriteAttempts = 0;
  int? spinLimit;
  bool spinGuardTriggered = false;

  void reset() {
    machineWriteAttempts = 0;
    spinLimit = null;
    spinGuardTriggered = false;
  }

  @override
  AdmissionResult<HostOperationLease> tryAcquireHostOperation(
    HostOperationKind kind,
  ) {
    if (kind == HostOperationKind.machineWrite) {
      machineWriteAttempts++;
      final limit = spinLimit;
      if (limit != null && machineWriteAttempts > limit) {
        spinGuardTriggered = true;
        throw StateError('bounded import dispatch spin guard triggered');
      }
    }
    return super.tryAcquireHostOperation(kind);
  }
}

class _BlockingImportSection implements DataExportSection {
  final started = Completer<void>();
  final release = Completer<void>();
  var completed = false;

  @override
  final filename = 'profiles.json';

  @override
  Future<void> exportJson(JsonSink output) async => output.writeRaw('[]');

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    started.complete();
    await release.future;
    completed = true;
    return const SectionImportResult(imported: 1);
  }
}

class OversizeExportSection implements DataExportSection {
  @override
  final String filename;
  OversizeExportSection(this.filename);

  @override
  Future<void> exportJson(JsonSink output) async {
    output.writeRaw('[');
    output.writeRaw('"${'x' * 1024 * 1024}"');
    output.writeRaw(']');
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async => const SectionImportResult();
}

class _CancelableStore extends FakeKeyValueStoreService {
  final readStarted = Completer<void>();
  final releaseRead = Completer<void>();

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    if (!readStarted.isCompleted) readStarted.complete();
    await releaseRead.future;
    return super.get(namespace: namespace, key: key);
  }
}

class _CountingStore extends FakeKeyValueStoreService {
  int setCalls = 0;
  final Completer<void> firstSet = Completer<void>();

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
    if (!firstSet.isCompleted) firstSet.complete();
    await super.set(namespace: namespace, key: key, value: value);
  }
}

class _FailingStore extends FakeKeyValueStoreService {
  final Completer<void> setCalled = Completer<void>();
  final Completer<void> setFinished = Completer<void>();

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    if (!setCalled.isCompleted) setCalled.complete();
    try {
      throw StateError('write failed');
    } finally {
      if (!setFinished.isCompleted) setFinished.complete();
    }
  }
}

class _RevocationStore extends FakeKeyValueStoreService {
  final Completer<void> readStarted = Completer<void>();
  final Completer<void> releaseRead = Completer<void>();
  int setCalls = 0;

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    if (!readStarted.isCompleted) readStarted.complete();
    await releaseRead.future;
    return super.get(namespace: namespace, key: key);
  }

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
    await super.set(namespace: namespace, key: key, value: value);
  }
}

class _DispatchingStore extends FakeKeyValueStoreService {
  final Completer<void> setStarted = Completer<void>();
  final Completer<void> releaseSet = Completer<void>();
  int setCalls = 0;

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
    if (!setStarted.isCompleted) {
      setStarted.complete();
      await releaseSet.future;
    }
    await super.set(namespace: namespace, key: key, value: value);
  }
}

class _RevocationAfterFirstReadStore extends FakeKeyValueStoreService {
  final Completer<void> secondReadStarted = Completer<void>();
  final Completer<void> releaseSecondRead = Completer<void>();
  int getCalls = 0;
  int setCalls = 0;

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    getCalls++;
    if (getCalls == 2) {
      if (!secondReadStarted.isCompleted) secondReadStarted.complete();
      await releaseSecondRead.future;
    }
    return super.get(namespace: namespace, key: key);
  }

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    setCalls++;
    await super.set(namespace: namespace, key: key, value: value);
  }
}

class ControlledPeriodicTimer implements Timer {
  ControlledPeriodicTimer(this._callback);

  final void Function(Timer) _callback;
  var _active = true;
  var _tick = 0;

  void fire() {
    if (!_active) return;
    _tick++;
    _callback(this);
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;
}

Future<T> runWithControlledPeriodicTimer<T>(
  Future<T> Function() operation,
  void Function(ControlledPeriodicTimer timer) onTimer,
) => runZoned(
  operation,
  zoneSpecification: ZoneSpecification(
    createPeriodicTimer: (self, parent, zone, duration, callback) {
      final timer = ControlledPeriodicTimer(callback);
      onTimer(timer);
      return timer;
    },
  ),
);

class PumpController {
  PumpController(this._pump);

  final void Function() _pump;

  void elapse(Duration _) => _pump();
}

Future<void> runFakeAsyncTest(Future<void> Function(PumpController pump) body) {
  late ControlledPeriodicTimer timer;
  return runWithControlledPeriodicTimer(
    () => body(PumpController(() => timer.fire())),
    (value) => timer = value,
  );
}

class UnicodeExportSection implements DataExportSection {
  @override
  final String filename;
  UnicodeExportSection(this.filename);

  @override
  Future<void> exportJson(JsonSink output) async {
    output.writeRaw('["${'\u00E9' * 40}"]');
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async => const SectionImportResult();
}

class ControlledTimer implements Timer {
  ControlledTimer(this.duration, this._callback);

  final Duration duration;
  final void Function() _callback;
  var _active = true;
  var _tick = 0;

  void fire() {
    if (!_active) return;
    _active = false;
    _tick = 1;
    _callback();
  }

  @override
  void cancel() {
    _active = false;
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DataExportHandler handler;
  late MockExportSection profileSection;
  late MockExportSection shotsSection;
  late Handler httpHandler;
  late Directory scratchDir;

  setUp(() async {
    profileSection = MockExportSection(
      filename: 'profiles.json',
      exportData: [
        {'id': 'p1', 'name': 'Default'},
      ],
      importResult: const SectionImportResult(imported: 1, skipped: 0),
    );

    shotsSection = MockExportSection(
      filename: 'shots.json',
      exportData: [
        {'id': 's1', 'timestamp': '2024-01-01'},
      ],
      importResult: const SectionImportResult(imported: 2, skipped: 1),
    );

    scratchDir = await Directory.systemTemp.createTemp('export-handler-test-');
    handler = DataExportHandler(
      sections: [profileSection, shotsSection],
      tempDirParent: scratchDir,
    );

    final app = Router().plus;
    handler.addRoutes(app);
    httpHandler = app.call;
  });

  tearDown(() async {
    if (await scratchDir.exists()) {
      await scratchDir.delete(recursive: true);
    }
  });

  Future<Response> sendGet(String path) async {
    return await httpHandler(
      Request('GET', Uri.parse('http://localhost$path')),
    );
  }

  Future<Response> sendPost(String path, {required List<int> body}) async {
    return await httpHandler(
      Request(
        'POST',
        Uri.parse('http://localhost$path'),
        body: body,
        headers: {'content-type': 'application/octet-stream'},
      ),
    );
  }

  List<int> buildZip(Map<String, dynamic> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      final jsonStr = jsonEncode(entry.value);
      archive.addFile(ArchiveFile.string(entry.key, jsonStr));
    }
    return ZipEncoder().encode(archive);
  }

  List<int> buildZipEntries(Map<String, String> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.addFile(ArchiveFile.string(entry.key, entry.value));
    }
    return ZipEncoder().encode(archive);
  }

  Future<List<int>> responseBytes(Response response) async {
    return await response.read().expand((b) => b).toList();
  }

  Future<Directory> deferredTempDir(String suffix) async {
    final directory = await Directory.systemTemp.createTemp(
      'deferred-$suffix-',
    );
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    return directory;
  }

  group('DataExportHandler', () {
    group('GET /api/v1/data/export', () {
      test(
        'actual ZIP backup round-trips complete grinder workflow values',
        () async {
          final sourceStorage = ShotEventStorage();
          final sourceController = PersistenceController(
            storageService: sourceStorage,
          );
          final original = eventShot().copyWith(
            workflow: eventShot().workflow.copyWith(
              id: eventShot().workflow.id,
              context: const WorkflowContext(
                grinderId: 'grinder-1',
                grinderModel: 'EG1',
                grinderBurrs: 'Core',
                grinderSetting: '12.5',
                grinderRpm: 1200,
                extras: {
                  'plugin.grinder': {
                    'feedingRate': 4.5,
                    'rpmProfile': [900, 1200],
                  },
                },
              ),
            ),
          );
          sourceStorage.shots[original.id] = original;
          final sourceSection = ShotExportSection(
            controller: sourceController,
            pageShots: (
              limit, {
              afterTimestamp,
              afterCreatedAt,
              afterId,
            }) async => afterTimestamp == null ? [encodeShot(original)] : [],
          );

          final destinationStorage = ShotEventStorage();
          final destinationController = PersistenceController(
            storageService: destinationStorage,
          );
          final destinationSection = ShotExportSection(
            controller: destinationController,
            pageShots: (
              limit, {
              afterTimestamp,
              afterCreatedAt,
              afterId,
            }) async => [],
          );
          final exporter = DataExportHandler(sections: [sourceSection]);
          final importer = DataExportHandler(sections: [destinationSection]);
          final tempDir = await Directory.systemTemp.createTemp(
            'grinder-backup-',
          );
          addTearDown(() async {
            sourceController.dispose();
            destinationController.dispose();
            await tempDir.delete(recursive: true);
          });

          final zipFile = await exporter.exportToZipFile(tempDir);
          final outcome = await importer.importFromZipFile(
            zipFile,
            ConflictStrategy.overwrite,
          );

          expect(outcome.phase.complete, isTrue);
          final restored = destinationStorage.shots[original.id]!;
          final context = restored.workflow.context!;
          expect(context.grinderId, 'grinder-1');
          expect(context.grinderModel, 'EG1');
          expect(context.grinderBurrs, 'Core');
          expect(context.grinderSetting, '12.5');
          expect(context.grinderRpm, 1200);
          expect(context.extras, {
            'plugin.grinder': {
              'feedingRate': 4.5,
              'rpmProfile': [900, 1200],
            },
          });
        },
      );

      test(
        'returns ZIP with correct content-type and Content-Disposition',
        () async {
          final response = await sendGet('/api/v1/data/export');

          expect(response.statusCode, 200);
          expect(response.headers['content-type'], 'application/zip');
          expect(
            response.headers['content-disposition'],
            startsWith('attachment; filename="decent_export_'),
          );
          expect(response.headers['content-disposition'], endsWith('.zip"'));
        },
      );

      test('refuses delivery after ownership drift', () async {
        SharedPreferences.setMockInitialValues({});
        final store = FakeKeyValueStoreService();
        await store.set(
          namespace: 'protected.namespace',
          key: 'secret',
          value: 'PROTECTED_EXPORT_VALUE',
        );
        final ownership = PluginStorageOwnershipRegistry(
          preferencesKey: 'export.delivery-drift.ownership',
          namespaceIdentity: (identity) =>
              identity == 'protected.plugin' ? 'protected.namespace' : identity,
        );
        await ownership.initialize();
        final exportHandler = DataExportHandler(
          sections: [
            KvStoreExportSection(
              store: store,
              ownership: ownership,
              coordinator: StorageOperationCoordinator(),
            ),
          ],
          tempDirParent: scratchDir,
          beforeArchiveDelivery: () async {
            await ownership.registerExplicit(
              pluginId: 'protected.plugin',
              namespace: 'protected.namespace',
            );
          },
        );
        final app = Router().plus;
        exportHandler.addRoutes(app);

        final response = await app.call(
          Request('GET', Uri.parse('http://localhost/api/v1/data/export')),
        );
        final body = await response.readAsString();

        expect(
          response.statusCode,
          409,
          reason: 'EXPORT_DELIVERED_AFTER_OWNERSHIP_DRIFT',
        );
        expect(body, contains('ownership changed during export; retry'));
        expect(
          body,
          isNot(contains('PROTECTED_EXPORT_VALUE')),
          reason: 'EXPORT_DELIVERED_AFTER_OWNERSHIP_DRIFT',
        );
        expect(
          body,
          isNot(contains('protected.plugin')),
          reason: 'EXPORT_DELIVERED_AFTER_OWNERSHIP_DRIFT',
        );
        expect(
          body,
          isNot(contains('protected.namespace')),
          reason: 'EXPORT_DELIVERED_AFTER_OWNERSHIP_DRIFT',
        );
        expect(
          await scratchDir.list(recursive: true).toList(),
          isEmpty,
          reason: 'EXPORT_DELIVERED_AFTER_OWNERSHIP_DRIFT',
        );
      });

      test('ZIP contains metadata.json with correct fields', () async {
        final response = await sendGet('/api/v1/data/export');
        final bytes = await responseBytes(response);
        final archive = ZipDecoder().decodeBytes(bytes);

        final metadataFile = archive.findFile('metadata.json');
        expect(metadataFile, isNotNull);
        final metadata = jsonDecode(
          utf8.decode(metadataFile!.content),
        ) as Map<String, dynamic>;
        expect(metadata['formatVersion'], 1);
        expect(metadata.containsKey('appVersion'), isTrue);
        expect(metadata.containsKey('commitSha'), isTrue);
        expect(metadata.containsKey('branch'), isTrue);
        expect(metadata.containsKey('exportTimestamp'), isTrue);
        expect(metadata.containsKey('platform'), isTrue);
      });

      test(
        'a foreign origin is refused before any export data is built',
        () async {
          SharedPreferences.setMockInitialValues({});
          final store = FakeKeyValueStoreService();
          await store.set(namespace: 'ordinary', key: 'visible', value: true);
          await store.set(
            namespace: 'foreign.plugin',
            key: 'secret',
            value: true,
          );
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'export.origin.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'foreign.plugin',
            namespace: 'foreign.plugin',
          );
          final exportHandler = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                coordinator: StorageOperationCoordinator(),
                ownership: ownership,
              ),
            ],
            tempDirParent: scratchDir,
          );
          final app = Router().plus;
          exportHandler.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'export-origin-manager',
              const ProxyCaller(
                id: 'export-origin-manager',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final guarded = const Pipeline()
              .addMiddleware(
                browserAdmissionMiddleware(
                  ExtensionManagementBrowserOrigins(
                    apiListenerPort: () => 8080,
                    pagePorts: () => const {25707},
                    deviceAddresses: () async => const {'192.168.12.64'},
                  ),
                ),
              )
              .addMiddleware(
                extensionManagementAuthMiddleware(
                  tokens,
                  requireExtensionManagementAuthorization: () async => false,
                ),
              )
              .addHandler(app.call);

          final response = await guarded(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/export'),
              headers: const {
                'origin': 'https://evil.example',
                'authorization': 'Bearer export-origin-manager',
              },
            ),
          );
          expect(response.statusCode, 403);
          expect(response.headers['access-control-allow-origin'], isNull);
          expect(
            utf8.decode(await responseBytes(response)),
            isNot(contains('visible')),
          );
        },
      );

      test('ZIP contains section files with correct data and is readable by '
          'the previous ZipDecoder', () async {
        final response = await sendGet('/api/v1/data/export');
        final bytes = await responseBytes(response);

        final archive = ZipDecoder().decodeBytes(bytes);
        expect(archive.length, 3);

        final profilesFile = archive.findFile('profiles.json');
        expect(profilesFile, isNotNull);
        final profilesData =
            jsonDecode(utf8.decode(profilesFile!.content)) as List;
        expect(profilesData.first['id'], 'p1');

        final shotsFile = archive.findFile('shots.json');
        expect(shotsFile, isNotNull);
        final shotsData = jsonDecode(utf8.decode(shotsFile!.content)) as List;
        expect(shotsData.first['id'], 's1');
      });

      test('exportToZipFile returns a valid file and streams fragments in '
          'bounded pieces', () async {
        final tempDir = await Directory.systemTemp.createTemp('export-test-');
        try {
          final file = await handler.exportToZipFile(tempDir);
          final bytes = await file.readAsBytes();
          final archive = ZipDecoder().decodeBytes(bytes);
          expect(archive.findFile('profiles.json'), isNotNull);
          expect(profileSection.maxFragmentLength, greaterThan(0));
        } finally {
          await tempDir.delete(recursive: true);
        }
      });

      test('aborts ZIP generation when a section export fails', () async {
        final failingSection = MockExportSection(
          filename: 'failing.json',
          failExport: true,
        );
        final goodSection = MockExportSection(
          filename: 'good.json',
          exportData: {'data': 'ok'},
        );

        final handlerWithFailure = DataExportHandler(
          sections: [failingSection, goodSection],
        );
        final app = Router().plus;
        handlerWithFailure.addRoutes(app);
        final response = await app.call(
          Request('GET', Uri.parse('http://localhost/api/v1/data/export')),
        );

        expect(response.statusCode, 500);
        final body = jsonDecode(await response.readAsString());
        expect(body['error'], 'Export failed');
        expect(body['sections'], contains('failing'));
      });

      test(
        'exportToZipFile deletes its temp file when a section fails',
        () async {
          final failingSection = MockExportSection(
            filename: 'failing.json',
            failExport: true,
          );
          final handlerWithFailure = DataExportHandler(
            sections: [failingSection],
          );
          final tempDir = await Directory.systemTemp.createTemp('export-fail-');
          try {
            await expectLater(
              handlerWithFailure.exportToZipFile(tempDir),
              throwsA(isA<DataExportException>()),
            );
            final leftovers = tempDir.listSync();
            expect(leftovers, isEmpty);
          } finally {
            await tempDir.delete(recursive: true);
          }
        },
      );

      test('section export failure leaves no temp directory behind on the '
          'HTTP path', () async {
        final failingSection = MockExportSection(
          filename: 'failing.json',
          failExport: true,
        );
        final handlerWithFailure = DataExportHandler(
          sections: [failingSection],
        );
        final app = Router().plus;
        handlerWithFailure.addRoutes(app);
        final tempDirsBefore = Directory.systemTemp
            .listSync()
            .whereType<Directory>()
            .where((d) => d.path.contains('reaprime-export-'))
            .length;

        await app.call(
          Request('GET', Uri.parse('http://localhost/api/v1/data/export')),
        );

        final tempDirsAfter = Directory.systemTemp
            .listSync()
            .whereType<Directory>()
            .where((d) => d.path.contains('reaprime-export-'))
            .length;
        expect(tempDirsAfter, tempDirsBefore);
      });

      test('oversized record fragments fail the export atomically', () async {
        final handlerWithOversize = DataExportHandler(
          sections: [OversizeExportSection('big.json')],
          limits: const DataTransferLimits(maxRecordBytes: 64 * 1024),
        );
        final tempDir = await Directory.systemTemp.createTemp('oversize-');
        try {
          await expectLater(
            handlerWithOversize.exportToZipFile(tempDir),
            throwsA(isA<DataExportException>()),
          );
          expect(tempDir.listSync(), isEmpty);
        } finally {
          await tempDir.delete(recursive: true);
        }
      });

      test(
        'record cap is measured in UTF-8 bytes, not UTF-16 code units',
        () async {
          final handlerWithUnicode = DataExportHandler(
            sections: [UnicodeExportSection('big.json')],
            limits: const DataTransferLimits(maxRecordBytes: 64),
          );
          final tempDir = await Directory.systemTemp.createTemp('unicode-');
          try {
            await expectLater(
              handlerWithUnicode.exportToZipFile(tempDir),
              throwsA(isA<DataExportException>()),
            );
          } finally {
            await tempDir.delete(recursive: true);
          }
        },
      );
    });

    group('POST /api/v1/data/import', () {
      test('protected middleware keeps ordinary legacy import compatible and gates plugin storage', () async {
        SharedPreferences.setMockInitialValues({});
        final ordinary = FakeKeyValueStoreService();
        final plugins = FakeKeyValueStoreService();
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: plugins.namespaceIdentity,
          preferencesKey: 'import.auth.matrix',
        );
        await ownership.initialize();
        await ownership.registerExplicit(pluginId: 'Skale', namespace: 'SKALE');
        final exportHandler = DataExportHandler(
          sections: [
            KvStoreExportSection(
              store: ordinary,
              pluginStore: plugins,
              ownership: ownership,
              coordinator: StorageOperationCoordinator(),
            ),
          ],
          tempDirParent: scratchDir,
        );
        final router = Router().plus;
        exportHandler.addRoutes(router);
        final tokens = ProxyTokenService()
          ..registerToken(
            'valid-import-token',
            const ProxyCaller(
              id: 'api:import-test',
              scopes: {ProxyTokenService.scopeExtensionsManage},
            ),
          )
          ..registerToken(
            'wrong-scope-import-token',
            const ProxyCaller(id: 'api:wrong-scope', scopes: {}),
          );
        final guarded = const Pipeline()
            .addMiddleware(
              extensionManagementAuthMiddleware(
                tokens,
                requireExtensionManagementAuthorization: () async => true,
              ),
            )
            .addHandler(router.call);
        final ordinaryZip = buildZip({
          'metadata.json': {'formatVersion': 1},
          'store.json': {
            'namespaces': {
              'legacy': {'key': 'ordinary'},
            },
          },
        });
        final ordinaryResponse = await guarded(
          Request(
            'POST',
            Uri.parse('http://localhost/api/v1/data/import'),
            body: ordinaryZip,
          ),
        );
        expect(ordinaryResponse.statusCode, 200);
        expect(await ordinary.get(namespace: 'legacy', key: 'key'), 'ordinary');

        final pluginZip = buildZip({
          'metadata.json': {'formatVersion': 1},
          'store.json': {
            'namespaces': {
              'SKALE': {'secret': 'protected'},
            },
          },
        });
        Future<Response> importWith(String? token) async => await guarded(
          Request(
            'POST',
            Uri.parse('http://localhost/api/v1/data/import'),
            body: pluginZip,
            headers: {if (token != null) 'authorization': 'Bearer $token'},
          ),
        );

        for (final token in [
          null,
          'invalid-import-token',
          'wrong-scope-import-token',
        ]) {
          final response = await importWith(token);
          expect(response.statusCode, 207, reason: '$token');
          expect(
            await plugins.get(namespace: 'SKALE', key: 'secret'),
            isNull,
            reason: '$token bypassed plugin storage authorization',
          );
        }
        final authorized = await importWith('valid-import-token');
        expect(authorized.statusCode, 200);
        expect(
          await plugins.get(namespace: 'skale', key: 'secret'),
          'protected',
        );
      });

      test(
        'protected HTTP import keeps real Default plugin storage isolated',
        () async {
          final hiveDir = await Directory.systemTemp.createTemp(
            'import-auth-default-',
          );
          addTearDown(() async {
            await Hive.close();
            await hiveDir.delete(recursive: true);
          });
          Hive.init(hiveDir.path);
          SharedPreferences.setMockInitialValues({});
          final rest = HiveStoreService(defaultNamespace: 'kvStore');
          final plugins = HiveStoreService(defaultNamespace: 'plugins');
          await rest.initialize();
          await plugins.initialize();
          await plugins.set(namespace: 'Default', key: 'secret', value: 'old');
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: plugins.namespaceIdentity,
            preferencesKey: 'import.auth.default',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'Default',
            namespace: 'Default',
          );
          final exportHandler = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: rest,
                pluginStore: plugins,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: scratchDir,
          );
          final router = Router().plus;
          exportHandler.addRoutes(router);
          final tokens = ProxyTokenService()
            ..registerToken(
              'default-import-token',
              const ProxyCaller(
                id: 'api:default-import-test',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final guarded = const Pipeline()
              .addMiddleware(
                extensionManagementAuthMiddleware(
                  tokens,
                  requireExtensionManagementAuthorization: () async => true,
                ),
              )
              .addHandler(router.call);
          final zip = buildZip({
            'metadata.json': {'formatVersion': 1},
            'store.json': {
              'namespaces': {
                'DEFAULT': {'secret': 'new'},
              },
            },
          });

          final unauthorized = await guarded(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: zip,
            ),
          );
          expect(unauthorized.statusCode, 207);
          expect(await plugins.get(namespace: 'Default', key: 'secret'), 'old');

          final authorized = await guarded(
            Request(
              'POST',
              Uri.parse(
                'http://localhost/api/v1/data/import?onConflict=overwrite',
              ),
              body: zip,
              headers: const {'authorization': 'Bearer default-import-token'},
            ),
          );
          expect(authorized.statusCode, 200);
          expect(await plugins.get(namespace: 'Default', key: 'secret'), 'new');
        },
      );

      test('LATER_SECTION_FAILURE_HID_COMMITTED_SECTION preserves earlier progress', () async {
        final first = MockExportSection(
          filename: 'profiles.json',
          importResult: const SectionImportResult(imported: 1),
        );
        final failing = _ThrowingImportSection('shots.json');
        final local = DataExportHandler(
          sections: [first, failing],
          tempDirParent: scratchDir,
        );
        final zip = File('${scratchDir.path}/later-failure.zip')
          ..writeAsBytesSync(
            buildZip({
              'metadata.json': {'formatVersion': 1},
              'profiles.json': [],
              'shots.json': [],
            }),
          );

        final outcome = await local.importFromZipFile(
          zip,
          ConflictStrategy.overwrite,
        );

        expect(
          outcome.phase.status,
          DataTransferStatus.partial,
          reason: 'LATER_SECTION_FAILURE_HID_COMMITTED_SECTION',
        );
        expect(
          outcome.phase.sections['profiles']?.result['imported'],
          1,
          reason: 'LATER_SECTION_FAILURE_HID_COMMITTED_SECTION',
        );
        expect(
          outcome.phase.sections['shots']?.result['errors'],
          contains(contains('later section failed')),
          reason: 'LATER_SECTION_FAILURE_HID_COMMITTED_SECTION',
        );
      });

      test('with a legacy in-memory ZIP returns import summary', () async {
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
          'profiles.json': [
            {'id': 'p1'},
          ],
          'shots.json': [
            {'id': 's1'},
          ],
        });

        final response = await sendPost('/api/v1/data/import', body: zipBytes);

        expect(response.statusCode, 200);
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(body.containsKey('profiles'), isTrue);
        expect(body['profiles']['imported'], 1);
        expect(body.containsKey('shots'), isTrue);
        expect(body['shots']['imported'], 2);
        expect(body['shots']['skipped'], 1);
      });

      test('round-trips a streamed export through import', () async {
        final tempDir = await Directory.systemTemp.createTemp('roundtrip-');
        try {
          final zipFile = await handler.exportToZipFile(tempDir);
          final outcome = await handler.importFromZipFile(
            zipFile,
            ConflictStrategy.skip,
          );
          expect(outcome.phase.complete, isTrue);
          expect(profileSection.importCalls, 1);
          expect(shotsSection.importCalls, 1);
        } finally {
          await tempDir.delete(recursive: true);
        }
      });

      test(
        'restoring a backup workflow section updates the connected idle DE1',
        () async {
          final initial = workflowWith();
          final deviceController = DeviceController([
            MockDeviceDiscoveryService(),
          ]);
          await deviceController.initialize();
          final workflowController = WorkflowController()..setWorkflow(initial);
          final de1Controller = De1Controller(controller: deviceController);
          wireWorkflowImports(workflowController, de1Controller);
          final machine = WorkflowImportMockDe1(initialWorkflow: initial);
          await connectWorkflowImportDe1(de1Controller, machine);
          machine.clearRecordedWrites();
          addTearDown(() async {
            await de1Controller.dispose();
            await machine.dispose();
            deviceController.dispose();
          });

          final localHandler = DataExportHandler(
            sections: [WorkflowExportSection(controller: workflowController)],
            tempDirParent: scratchDir,
          );
          final app = Router().plus;
          localHandler.addRoutes(app);
          final updated = workflowWith(
            id: 'wf-backup',
            name: 'Backup Restored',
            steamDuration: 42,
            steamFlow: 2.0,
            hotWaterVolume: 120,
            rinseDuration: 8,
            rinseFlow: 4.5,
          );
          final zipBytes = buildZip({
            'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
            'workflow.json': updated.toJson(),
          });

          final response = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: zipBytes,
              headers: {'content-type': 'application/octet-stream'},
            ),
          );

          final rawBody = await response.readAsString();
          expect(response.statusCode, 200, reason: rawBody);
          final body = jsonDecode(rawBody) as Map<String, dynamic>;
          expect(body['workflow']['imported'], 1);
          expect(workflowController.currentWorkflow.name, 'Backup Restored');

          await pumpEventQueue(times: 30);

          final settings = machine.currentShotSettings;
          expect(settings.targetSteamDuration, 42);
          expect(machine.actualSteamFlow, 2.0);
          expect(settings.targetHotWaterVolume, 120);
          expect(machine.actualRinseDuration, 8.0);
          expect(machine.actualRinseFlow, 4.5);
          expect(machine.writeCounts['steamFlow'], 1);
          expect(machine.writeCounts['hotWaterFlow'], 1);
          expect(machine.writeCounts['shotSettings'], 2);
          expect(machine.writeCounts['flushFlow'], 1);
          expect(machine.writeCounts['flushTimeout'], 1);
          expect(machine.writeCounts['flushTemp'], 1);
        },
      );

      test('a backup restore with a non-finite flow fails closed once and later work continues', () async {
        final records = <LogRecord>[];
        final previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final subscription = Logger.root.onRecord.listen(records.add);
        addTearDown(() {
          subscription.cancel();
          Logger.root.level = previousLevel;
        });
        final initial = workflowWith();
        final deviceController = DeviceController([
          MockDeviceDiscoveryService(),
        ]);
        await deviceController.initialize();
        final workflowController = WorkflowController()..setWorkflow(initial);
        final admission = _BoundedSpinAdmission()..spinLimit = 32;
        final de1Controller = De1Controller(
          controller: deviceController,
          admission: admission,
        );
        wireWorkflowImports(workflowController, de1Controller);
        final machine = WorkflowImportMockDe1(initialWorkflow: initial);
        await connectWorkflowImportDe1(de1Controller, machine);
        machine.clearRecordedWrites();
        addTearDown(() async {
          await de1Controller.dispose();
          await machine.dispose();
          deviceController.dispose();
        });

        final localHandler = DataExportHandler(
          sections: [WorkflowExportSection(controller: workflowController)],
          tempDirParent: scratchDir,
        );
        final app = Router().plus;
        localHandler.addRoutes(app);
        Future<Response> postWorkflow(Map<String, dynamic> workflowJson) async {
          final zipBytes = buildZip({
            'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
            'workflow.json': workflowJson,
          });
          return app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: zipBytes,
              headers: {'content-type': 'application/octet-stream'},
            ),
          );
        }

        final invalid = workflowWith(
          id: 'wf-nonfinite',
          name: 'Non-finite Restore',
          steamDuration: 42,
        ).toJson();
        final invalidRinse = Map<String, dynamic>.of(
          invalid['rinseData'] as Map<String, dynamic>,
        );
        invalidRinse['flow'] = 'NaN';
        invalid['rinseData'] = invalidRinse;

        final response = await postWorkflow(invalid);
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(response.statusCode, 200);
        expect(body['workflow']['imported'], 1);

        await pumpEventQueue(times: 60);

        expect(admission.spinGuardTriggered, isFalse);
        expect(admission.machineWriteAttempts, lessThanOrEqualTo(4));
        expect(machine.currentShotSettings.targetSteamDuration, 42);
        expect(machine.writeCounts['steamFlow'], 1);
        expect(machine.writeCounts['shotSettings'], 1);
        expect(machine.writeCounts['flushFlow'], isNull);
        expect(machine.writeCounts['flushTimeout'], isNull);
        expect(machine.writeCounts['flushTemp'], isNull);
        expect(
          records.where(
            (record) =>
                record.loggerName == 'De1Controller' &&
                record.level >= Level.WARNING &&
                record.message.contains('non-finite'),
          ),
          hasLength(1),
          reason: 'one warning for the affected restore request',
        );

        admission.reset();
        final valid = workflowWith(
          id: 'wf-valid-after-nonfinite',
          name: 'Valid After Non-finite',
          steamDuration: 42,
          rinseFlow: 4.5,
        ).toJson();
        final secondResponse = await postWorkflow(valid);
        expect(secondResponse.statusCode, 200);
        await pumpEventQueue(times: 60);

        expect(machine.actualRinseFlow, 4.5);
        expect(machine.writeCounts['flushFlow'], 1);
        expect(machine.writeCounts['flushTimeout'], 1);
        expect(machine.writeCounts['flushTemp'], 1);
        expect(admission.spinGuardTriggered, isFalse);
      });

      test('a backup restore admits the imported workflow write after restoration settles', () async {
        SharedPreferences.setMockInitialValues({});
        final plugins = FakeKeyValueStoreService();
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: plugins.namespaceIdentity,
          preferencesKey: 'workflow.restore.admission.ownership',
        );
        await ownership.initialize();
        await ownership.registerExplicit(
          pluginId: 'TestPlugin',
          namespace: 'testplugin',
        );
        final initial = workflowWith();
        final deviceController = DeviceController([
          MockDeviceDiscoveryService(),
        ]);
        await deviceController.initialize();
        final workflowController = WorkflowController()..setWorkflow(initial);
        final admission = _CountingRestoreAdmission();
        final de1Controller = De1Controller(
          controller: deviceController,
          admission: admission,
        );
        wireWorkflowImports(workflowController, de1Controller);
        final machine = WorkflowImportMockDe1(initialWorkflow: initial);
        await connectWorkflowImportDe1(de1Controller, machine);
        machine.clearRecordedWrites();
        addTearDown(() async {
          await de1Controller.dispose();
          await machine.dispose();
          deviceController.dispose();
        });

        final blocking = _BlockingImportSection();
        final restoreHandler = DataExportHandler(
          admission: admission,
          sections: [
            KvStoreExportSection(
              store: FakeKeyValueStoreService(),
              pluginStore: plugins,
              ownership: ownership,
              coordinator: StorageOperationCoordinator(),
              admission: admission,
            ),
            WorkflowExportSection(controller: workflowController),
            blocking,
          ],
          tempDirParent: scratchDir,
        );
        final updated = workflowWith(
          id: 'wf-restore-admission',
          name: 'Restored During Restore',
          steamDuration: 42,
          steamFlow: 2.0,
        );
        final zip = buildZip({
          'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
          'store.json': {
            'namespaces': {
              'testplugin': {'key': 'value'},
            },
            'ownership': [
              {'pluginId': 'TestPlugin', 'namespace': 'testplugin'},
            ],
          },
          'workflow.json': updated.toJson(),
          'profiles.json': <Object?>[],
        });
        final zipFile = File('${scratchDir.path}/restore-workflow.zip')
          ..writeAsBytesSync(zip);
        final restore = restoreHandler.importFromZipFile(
          zipFile,
          ConflictStrategy.overwrite,
        );
        await blocking.started.future.timeout(const Duration(seconds: 2));
        await pumpEventQueue(times: 40);
        expect(machine.writes, isEmpty);
        expect(
          admission.refusedMachineWriteAttempts,
          1,
          reason:
              'restoration deferral must wake on completion instead of '
              'retrying the refused machine write',
        );

        blocking.release.complete();
        final outcome = await restore.timeout(const Duration(seconds: 2));
        expect(outcome.phase.status, DataTransferStatus.complete);
        await pumpEventQueue(times: 30);
        expect(machine.currentShotSettings.targetSteamDuration, 42);
        expect(machine.actualSteamFlow, 2.0);
        expect(machine.writeCounts['steamFlow'], 1);
        expect(admission.refusedMachineWriteAttempts, 1);
      });

      test(
        'a backup without an applied workflow section causes no machine writes',
        () async {
          final initial = workflowWith();
          final deviceController = DeviceController([
            MockDeviceDiscoveryService(),
          ]);
          await deviceController.initialize();
          final workflowController = WorkflowController()..setWorkflow(initial);
          final de1Controller = De1Controller(controller: deviceController);
          wireWorkflowImports(workflowController, de1Controller);
          final machine = WorkflowImportMockDe1(initialWorkflow: initial);
          await connectWorkflowImportDe1(de1Controller, machine);
          machine.clearRecordedWrites();
          addTearDown(() async {
            await de1Controller.dispose();
            await machine.dispose();
            deviceController.dispose();
          });

          final localHandler = DataExportHandler(
            sections: [
              WorkflowExportSection(controller: workflowController),
              MockExportSection(filename: 'profiles.json'),
            ],
            tempDirParent: scratchDir,
          );
          final app = Router().plus;
          localHandler.addRoutes(app);

          Future<Response> postZip(List<int> body) async => await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: body,
              headers: {'content-type': 'application/octet-stream'},
            ),
          );

          final missingSection = await postZip(
            buildZip({
              'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
              'profiles.json': <Object?>[],
            }),
          );
          expect(missingSection.statusCode, 200);
          await pumpEventQueue(times: 20);
          expect(machine.writes, isEmpty);

          final rejectedSection = await postZip(
            buildZip({
              'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
              'workflow.json': {'id': 1},
            }),
          );
          expect(rejectedSection.statusCode, 207);
          final rejectedBody = jsonDecode(
            await rejectedSection.readAsString(),
          ) as Map<String, dynamic>;
          expect(rejectedBody['workflow']['errors'], hasLength(1));
          expect(workflowController.currentWorkflow.toJson(), initial.toJson());
          await pumpEventQueue(times: 20);
          expect(machine.writes, isEmpty);
        },
      );

      test('a refused store restore imports no other section', () async {
        final coordinator = StorageOperationCoordinator(
          limits: const StorageOperationLimits(
            operationTimeout: Duration(milliseconds: 50),
          ),
        );
        await expectLater(
          coordinator.write('plugin.a', 'k', () => Completer<void>().future),
          throwsA(isA<StorageOperationException>()),
        );
        final store = FakeKeyValueStoreService();
        final guarded = DataExportHandler(
          sections: [
            profileSection,
            KvStoreExportSection(store: store, coordinator: coordinator),
          ],
          tempDirParent: scratchDir,
        );
        final app = Router().plus;
        guarded.addRoutes(app);

        final response = await app.call(
          Request(
            'POST',
            Uri.parse('http://localhost/api/v1/data/import'),
            body: buildZip({
              'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
              'profiles.json': [
                {'id': 'p1'},
              ],
              'store.json': {
                'namespaces': {
                  'plugin.a': {'k': 'restored'},
                },
              },
            }),
          ),
        );

        expect(response.statusCode, 207);
        final body =
            jsonDecode(await response.readAsString()) as Map<String, dynamic>;
        expect(profileSection.importCalls, 0);
        expect(await store.get(namespace: 'plugin.a', key: 'k'), isNull);
        for (final section in ['profiles', 'store']) {
          expect(body[section]['status'], 'failed');
          expect(body[section]['errors'].single, contains('unresolved_writes'));
        }
      });

      test(
        'defers selected plugin import when runtime safety is unavailable',
        () async {
          SharedPreferences.setMockInitialValues({});
          final store = FakeKeyValueStoreService();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.import.ownership',
          );
          await ownership.initialize();
          final deferred = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: scratchDir,
            pluginStorageRestoreSafe: () async => false,
          );
          final tokens = ProxyTokenService()
            ..registerToken(
              'deferred-manager-token',
              const ProxyCaller(
                id: 'api:test',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'deferred-manager-token',
            null,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final response = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
              body: buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'deferred.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'deferred.plugin',
                      'namespace': 'deferred.plugin',
                    },
                  ],
                },
              }),
            ),
          );

          expect(response.statusCode, 202);
          final body = jsonDecode(await response.readAsString());
          expect(body['status'], 'pending');
          expect(body['importId'], isA<String>());
          expect(
            await store.get(namespace: 'deferred.plugin', key: 'key'),
            isNull,
          );
        },
      );

      test('revoked live authorization cancels deferred import', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('revoked');
          SharedPreferences.setMockInitialValues({});
          final store = FakeKeyValueStoreService();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.revoked.ownership',
          );
          await ownership.initialize();
          final tokens = ProxyTokenService()
            ..registerToken(
              'deferred-revoked-token',
              const ProxyCaller(
                id: 'api:test',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            )
            ..registerToken(
              'deferred-status-token',
              const ProxyCaller(
                id: 'api:status',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          var safe = false;
          final handlerWithPending = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          handlerWithPending.addRoutes(app);
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'deferred-revoked-token',
            null,
          );
          final authorizationChecked = Completer<void>();
          Future<bool> revalidate() async {
            final result = await revalidator.current();
            if (!authorizationChecked.isCompleted) {
              authorizationChecked.complete();
            }
            return result;
          }

          final outcome = await handlerWithPending.importFromZipFile(
            File('${deferredDir.path}/revoked.zip')..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'revoked.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'revoked.plugin',
                      'namespace': 'revoked.plugin',
                    },
                  ],
                },
              }),
            ),
            ConflictStrategy.skip,
            extensionsAuthorized: true,
            authorizationRevalidator: revalidate,
          );
          final importId = outcome.pendingImportId!;
          tokens.revokeToken('deferred-revoked-token');
          safe = true;
          async.elapse(const Duration(milliseconds: 300));
          await authorizationChecked.future;
          await Future<void>.value();
          final statusResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {
                extensionManagementRevalidatorContextKey:
                    ExtensionManagementRevalidator(
                      null,
                      tokens,
                      'deferred-status-token',
                      null,
                    ),
              },
            ),
          );
          final status = jsonDecode(await statusResponse.readAsString());
          expect(statusResponse.statusCode, 200);
          expect(status['status'], 'cancelled');
          expect(
            await store.get(namespace: 'revoked.plugin', key: 'key'),
            isNull,
          );
          await handlerWithPending.dispose();
        });
      });

      test(
        'current authorization policy is revalidated before execution',
        () async {
          await runFakeAsyncTest((async) async {
            final deferredDir = await deferredTempDir('policy');
            SharedPreferences.setMockInitialValues({});
            final store = FakeKeyValueStoreService();
            final ownership = PluginStorageOwnershipRegistry(
              namespaceIdentity: store.namespaceIdentity,
              preferencesKey: 'deferred.policy.ownership',
            );
            await ownership.initialize();
            var policyRequiresAuthorization = false;
            var safe = false;
            final tokens = ProxyTokenService()
              ..registerToken(
                'deferred-policy-status',
                const ProxyCaller(
                  id: 'api:status',
                  scopes: {ProxyTokenService.scopeExtensionsManage},
                ),
              );
            final deferred = DataExportHandler(
              sections: [
                KvStoreExportSection(
                  store: store,
                  ownership: ownership,
                  coordinator: StorageOperationCoordinator(),
                ),
              ],
              tempDirParent: deferredDir,
              pluginStorageRestoreSafe: () async => safe,
            );
            final revalidator = ExtensionManagementRevalidator(
              null,
              null,
              null,
              () async => policyRequiresAuthorization,
            );
            var authorizationChecks = 0;
            final authorizationChecked = Completer<void>();
            Future<bool> revalidate() async {
              final result = await revalidator.current();
              authorizationChecks++;
              if (authorizationChecks == 2 &&
                  !authorizationChecked.isCompleted) {
                authorizationChecked.complete();
              }
              return result;
            }

            final zip = File('${deferredDir.path}/policy.zip')
              ..writeAsBytesSync(
                buildZip({
                  'metadata.json': {'formatVersion': 1},
                  'store.json': {
                    'namespaces': {
                      'policy.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {
                        'pluginId': 'policy.plugin',
                        'namespace': 'policy.plugin',
                      },
                    ],
                  },
                }),
              );
            final outcome = await deferred.importFromZipFile(
              zip,
              ConflictStrategy.skip,
              extensionsAuthorized: true,
              authorizationRevalidator: revalidate,
            );
            final importId = outcome.pendingImportId!;
            policyRequiresAuthorization = true;
            safe = true;
            async.elapse(const Duration(milliseconds: 300));
            await authorizationChecked.future;
            await Future<void>.value();
            final app = Router().plus;
            deferred.addRoutes(app);
            final statusResponse = await app.call(
              Request(
                'GET',
                Uri.parse('http://localhost/api/v1/data/import/$importId'),
                context: {
                  extensionManagementRevalidatorContextKey:
                      ExtensionManagementRevalidator(
                        null,
                        tokens,
                        'deferred-policy-status',
                        null,
                      ),
                },
              ),
            );
            final status = jsonDecode(await statusResponse.readAsString());
            expect(status['status'], 'cancelled');
            expect(
              await store.get(namespace: 'policy.plugin', key: 'key'),
              isNull,
            );
            await deferred.dispose();
          });
        },
      );

      test(
        'cancel while plugin import is executing prevents storage mutation',
        () async {
          final store = _CancelableStore();
          SharedPreferences.setMockInitialValues({});
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.cancel.executing.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'cancel.executing.plugin',
            namespace: 'cancel.executing.plugin',
          );
          var safe = false;
          final pendingHandler = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: scratchDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          pendingHandler.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'cancel-executing-token',
              const ProxyCaller(
                id: 'api:cancel-executing',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'cancel-executing-token',
            null,
          );
          final archive = File('${scratchDir.path}/cancel-executing.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'cancel.executing.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'cancel.executing.plugin',
                      'namespace': 'cancel.executing.plugin',
                    },
                  ],
                },
              }),
            );
          final outcome = await pendingHandler.importFromZipFile(
            archive,
            ConflictStrategy.overwrite,
            extensionsAuthorized: true,
            authorizationRevalidator: revalidator.current,
          );
          final importId = outcome.pendingImportId!;
          safe = true;
          await store.readStarted.future.timeout(const Duration(seconds: 3));

          final cancel = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import/$importId/cancel'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          expect(cancel.statusCode, 200);
          final cancelBody = jsonDecode(await cancel.readAsString());
          expect(cancelBody['status'], 'pending');
          expect(cancelBody['cancellationRequested'], isTrue);

          store.releaseRead.complete();
          await pendingHandler.pendingPumpSettled;
          expect(
            await store.get(namespace: 'cancel.executing.plugin', key: 'key'),
            isNull,
          );
          await pendingHandler.dispose();
        },
      );

      test(
        'cancel while deferred safety is awaited prevents execution',
        () async {
          await runFakeAsyncTest((async) async {
            final deferredDir = await deferredTempDir('cancel');
            SharedPreferences.setMockInitialValues({});
            final store = FakeKeyValueStoreService();
            final ownership = PluginStorageOwnershipRegistry(
              namespaceIdentity: store.namespaceIdentity,
              preferencesKey: 'deferred.cancel.ownership',
            );
            await ownership.initialize();
            final tokens = ProxyTokenService()
              ..registerToken(
                'deferred-cancel-token',
                const ProxyCaller(
                  id: 'api:cancel',
                  scopes: {ProxyTokenService.scopeExtensionsManage},
                ),
              );
            var safetyChecks = 0;
            final safetyAwaited = Completer<void>();
            final gate = Completer<bool>();
            final deferred = DataExportHandler(
              sections: [
                KvStoreExportSection(
                  store: store,
                  ownership: ownership,
                  coordinator: StorageOperationCoordinator(),
                ),
              ],
              tempDirParent: deferredDir,
              pluginStorageRestoreSafe: () async {
                safetyChecks++;
                if (safetyChecks == 1) return false;
                if (!safetyAwaited.isCompleted) safetyAwaited.complete();
                return gate.future;
              },
            );
            final app = Router().plus;
            deferred.addRoutes(app);
            final revalidator = ExtensionManagementRevalidator(
              null,
              tokens,
              'deferred-cancel-token',
              null,
            );
            final zip = File('${deferredDir.path}/cancel.zip')
              ..writeAsBytesSync(
                buildZip({
                  'metadata.json': {'formatVersion': 1},
                  'store.json': {
                    'namespaces': {
                      'cancel.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {
                        'pluginId': 'cancel.plugin',
                        'namespace': 'cancel.plugin',
                      },
                    ],
                  },
                }),
              );
            final outcome = await deferred.importFromZipFile(
              zip,
              ConflictStrategy.skip,
              extensionsAuthorized: true,
              authorizationRevalidator: revalidator.current,
            );
            final importId = outcome.pendingImportId!;
            async.elapse(const Duration(milliseconds: 300));
            await safetyAwaited.future;
            final cancel = await app.call(
              Request(
                'POST',
                Uri.parse(
                  'http://localhost/api/v1/data/import/$importId/cancel',
                ),
                context: {
                  extensionManagementRevalidatorContextKey: revalidator,
                },
              ),
            );
            expect(cancel.statusCode, 200);
            gate.complete(true);
            await Future<void>.value();
            final status = jsonDecode(await cancel.readAsString());
            expect(status['status'], 'cancelled');
            expect(
              await store.get(namespace: 'cancel.plugin', key: 'key'),
              isNull,
            );
            await deferred.dispose();
          });
        },
      );

      test('CANCELLED_REPORTED_WHILE_WRITE_LANDED accounts for a later section write', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('cancel-later-section');
          SharedPreferences.setMockInitialValues({});
          final store = FakeKeyValueStoreService();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.cancel-later-section.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'cancel-later.plugin',
            namespace: 'cancel-later.plugin',
          );
          final profile = _BlockingImportSection();
          var safe = false;
          final deferred = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
              profile,
              shotsSection,
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'cancel-later-token',
              const ProxyCaller(
                id: 'api:cancel-later',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'cancel-later-token',
            null,
          );
          final zip = File('${deferredDir.path}/cancel-later.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'cancel-later.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'cancel-later.plugin',
                      'namespace': 'cancel-later.plugin',
                    },
                  ],
                },
                'profiles.json': [
                  {'id': 'profile'},
                ],
                'shots.json': [
                  {'id': 'shot'},
                ],
              }),
            );
          final outcome = await deferred.importFromZipFile(
            zip,
            ConflictStrategy.overwrite,
            authorizationRevalidator: revalidator.current,
          );
          final importId = outcome.pendingImportId!;
          safe = true;
          async.elapse(const Duration(milliseconds: 300));
          await profile.started.future;

          final cancel = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import/$importId/cancel'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          expect(cancel.statusCode, 200);
          expect(
            jsonDecode(await cancel.readAsString())['cancellationRequested'],
            isTrue,
          );

          profile.release.complete();
          await deferred.pendingPumpSettled;
          final statusResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          final status = jsonDecode(await statusResponse.readAsString());
          if (status['status'] == 'cancelled') {
            fail(
              'CANCELLED_REPORTED_WHILE_WRITE_LANDED: later section write '
              'was not accounted for',
            );
          }
          expect(profile.completed, isTrue);
          expect(
            status['status'],
            'failed',
            reason: 'CANCEL_HID_COMMITTED_SECTION',
          );
          expect(
            status['cancellationRequested'],
            isTrue,
            reason: 'CANCEL_HID_COMMITTED_SECTION',
          );
          expect(
            status['profiles']['imported'],
            greaterThan(0),
            reason: 'CANCEL_HID_COMMITTED_SECTION',
          );
          await deferred.dispose();
        });
      });

      test('keeps one deferred import pending while a host operation remains active', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('host-operation');
          SharedPreferences.setMockInitialValues({});
          final store = _CountingStore();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.host-operation.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'host-operation.plugin',
            namespace: 'host-operation.plugin',
          );
          final admission = DeviceOperationAdmission();
          final operation = admission.tryAcquireHostOperation(
            HostOperationKind.machineState,
          );
          expect(operation.isAdmitted, isTrue);
          final deferred = DataExportHandler(
            admission: admission,
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
                admission: admission,
              ),
              profileSection,
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => true,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'host-operation-token',
              const ProxyCaller(
                id: 'api:host-operation',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'host-operation-token',
            null,
          );
          final zip = File('${deferredDir.path}/host-operation.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'host-operation.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'host-operation.plugin',
                      'namespace': 'host-operation.plugin',
                    },
                  ],
                },
                'profiles.json': [
                  {'id': 'unrelated'},
                ],
              }),
            );
          final outcome = await deferred.importFromZipFile(
            zip,
            ConflictStrategy.overwrite,
            authorizationRevalidator: revalidator.current,
          );
          final importId = outcome.pendingImportId!;

          async.elapse(const Duration(milliseconds: 300));
          await deferred.pendingPumpSettled;
          async.elapse(const Duration(milliseconds: 300));
          await deferred.pendingPumpSettled;
          expect(store.setCalls, 0);
          expect(profileSection.importCalls, 0);
          final pendingResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          expect(pendingResponse.statusCode, 202);
          expect(
            jsonDecode(await pendingResponse.readAsString())['status'],
            'pending',
          );

          admission.release(operation.value!);
          async.elapse(const Duration(milliseconds: 300));
          await store.firstSet.future;
          await deferred.pendingPumpSettled;
          expect(store.setCalls, 1);
          expect(profileSection.importCalls, 1);
          expect(
            await store.get(namespace: 'host-operation.plugin', key: 'key'),
            'value',
          );
          await deferred.dispose();
        });
      });

      test(
        'rechecks authorization after a deferred destination read',
        () async {
          await runFakeAsyncTest((async) async {
            final deferredDir = await deferredTempDir('revocation-read');
            SharedPreferences.setMockInitialValues({});
            final store = _RevocationStore();
            final ownership = PluginStorageOwnershipRegistry(
              namespaceIdentity: store.namespaceIdentity,
              preferencesKey: 'deferred.revocation-read.ownership',
            );
            await ownership.initialize();
            await ownership.registerExplicit(
              pluginId: 'revocation-read.plugin',
              namespace: 'revocation-read.plugin',
            );
            var authorized = true;
            var safe = false;
            final deferred = DataExportHandler(
              sections: [
                KvStoreExportSection(
                  store: store,
                  ownership: ownership,
                  coordinator: StorageOperationCoordinator(),
                ),
              ],
              tempDirParent: deferredDir,
              pluginStorageRestoreSafe: () async => safe,
            );
            final zip = File('${deferredDir.path}/revocation-read.zip')
              ..writeAsBytesSync(
                buildZip({
                  'metadata.json': {'formatVersion': 1},
                  'store.json': {
                    'namespaces': {
                      'revocation-read.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {
                        'pluginId': 'revocation-read.plugin',
                        'namespace': 'revocation-read.plugin',
                      },
                    ],
                  },
                }),
              );
            final outcome = await deferred.importFromZipFile(
              zip,
              ConflictStrategy.overwrite,
              authorizationRevalidator: () async => authorized,
            );
            expect(outcome.pendingImportId, isNotNull);
            safe = true;
            async.elapse(const Duration(milliseconds: 300));
            await store.readStarted.future;
            authorized = false;
            store.releaseRead.complete();
            await deferred.pendingPumpSettled;
            expect(store.setCalls, 0);
            expect(
              await store.get(namespace: 'revocation-read.plugin', key: 'key'),
              isNull,
            );
            await deferred.dispose();
          });
        },
      );

      test('reports an incomplete deferred import after authorization revocation follows progress', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('revocation-progress');
          SharedPreferences.setMockInitialValues({});
          final store = _RevocationAfterFirstReadStore();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.revocation-progress.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'revocation-progress.plugin',
            namespace: 'revocation-progress.plugin',
          );
          var authorized = true;
          var safe = false;
          final deferred = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'revocation-progress-token',
              const ProxyCaller(
                id: 'api:revocation-progress',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'revocation-progress-token',
            null,
          );
          final zip = File('${deferredDir.path}/revocation-progress.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'revocation-progress.plugin': {
                      'first': 'one',
                      'second': 'two',
                    },
                  },
                  'ownership': [
                    {
                      'pluginId': 'revocation-progress.plugin',
                      'namespace': 'revocation-progress.plugin',
                    },
                  ],
                },
              }),
            );
          final outcome = await deferred.importFromZipFile(
            zip,
            ConflictStrategy.overwrite,
            authorizationRevalidator: () async => authorized,
          );
          final importId = outcome.pendingImportId!;
          safe = true;
          async.elapse(const Duration(milliseconds: 300));
          await store.secondReadStarted.future;
          authorized = false;
          store.releaseSecondRead.complete();
          await deferred.pendingPumpSettled;

          final statusResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          final status = jsonDecode(await statusResponse.readAsString());
          expect(statusResponse.statusCode, 200);
          expect(status['status'], 'failed');
          expect(status['store']['status'], 'partial');
          expect(status['store']['imported'], 1);
          expect(store.setCalls, 1);
          await deferred.dispose();
        });
      });

      test('reports an incomplete deferred import after cancellation follows progress', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('cancel-progress');
          SharedPreferences.setMockInitialValues({});
          final store = _DispatchingStore();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.cancel-progress.ownership',
          );
          await ownership.initialize();
          await ownership.registerExplicit(
            pluginId: 'cancel-progress.plugin',
            namespace: 'cancel-progress.plugin',
          );
          var safe = false;
          final deferred = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final tokens = ProxyTokenService()
            ..registerToken(
              'cancel-progress-token',
              const ProxyCaller(
                id: 'api:cancel-progress',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'cancel-progress-token',
            null,
          );
          final zip = File('${deferredDir.path}/cancel-progress.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'cancel-progress.plugin': {'first': 'one', 'second': 'two'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'cancel-progress.plugin',
                      'namespace': 'cancel-progress.plugin',
                    },
                  ],
                },
              }),
            );
          final outcome = await deferred.importFromZipFile(
            zip,
            ConflictStrategy.overwrite,
            authorizationRevalidator: revalidator.current,
          );
          final importId = outcome.pendingImportId!;
          safe = true;
          async.elapse(const Duration(milliseconds: 300));
          await store.setStarted.future;
          final cancel = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import/$importId/cancel'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          final cancelBody = jsonDecode(await cancel.readAsString());
          expect(cancel.statusCode, 200);
          expect(cancelBody['status'], 'pending');
          expect(cancelBody['cancellationRequested'], isTrue);
          store.releaseSet.complete();
          await deferred.pendingPumpSettled;

          final statusResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          final status = jsonDecode(await statusResponse.readAsString());
          expect(statusResponse.statusCode, 200);
          expect(status['status'], 'failed');
          expect(status['store']['status'], 'partial');
          expect(status['store']['imported'], 1);
          expect(store.setCalls, 1);
          await deferred.dispose();
        });
      });

      test(
        'reports settlement after cancellation follows a dispatched write',
        () async {
          await runFakeAsyncTest((async) async {
            final deferredDir = await deferredTempDir('cancel-dispatched');
            SharedPreferences.setMockInitialValues({});
            final store = _DispatchingStore();
            final ownership = PluginStorageOwnershipRegistry(
              namespaceIdentity: store.namespaceIdentity,
              preferencesKey: 'deferred.cancel-dispatched.ownership',
            );
            await ownership.initialize();
            await ownership.registerExplicit(
              pluginId: 'cancel-dispatched.plugin',
              namespace: 'cancel-dispatched.plugin',
            );
            var safe = false;
            final deferred = DataExportHandler(
              sections: [
                KvStoreExportSection(
                  store: store,
                  ownership: ownership,
                  coordinator: StorageOperationCoordinator(),
                ),
              ],
              tempDirParent: deferredDir,
              pluginStorageRestoreSafe: () async => safe,
            );
            final app = Router().plus;
            deferred.addRoutes(app);
            final tokens = ProxyTokenService()
              ..registerToken(
                'cancel-dispatched-token',
                const ProxyCaller(
                  id: 'api:cancel-dispatched',
                  scopes: {ProxyTokenService.scopeExtensionsManage},
                ),
              );
            final revalidator = ExtensionManagementRevalidator(
              null,
              tokens,
              'cancel-dispatched-token',
              null,
            );
            final zip = File('${deferredDir.path}/cancel-dispatched.zip')
              ..writeAsBytesSync(
                buildZip({
                  'metadata.json': {'formatVersion': 1},
                  'store.json': {
                    'namespaces': {
                      'cancel-dispatched.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {
                        'pluginId': 'cancel-dispatched.plugin',
                        'namespace': 'cancel-dispatched.plugin',
                      },
                    ],
                  },
                }),
              );
            final outcome = await deferred.importFromZipFile(
              zip,
              ConflictStrategy.overwrite,
              authorizationRevalidator: revalidator.current,
            );
            final importId = outcome.pendingImportId!;
            safe = true;
            async.elapse(const Duration(milliseconds: 300));
            await store.setStarted.future;

            final cancel = await app.call(
              Request(
                'POST',
                Uri.parse(
                  'http://localhost/api/v1/data/import/$importId/cancel',
                ),
                context: {
                  extensionManagementRevalidatorContextKey: revalidator,
                },
              ),
            );
            expect(cancel.statusCode, 200);
            final cancelBody = jsonDecode(await cancel.readAsString());
            expect(cancelBody['status'], 'pending');
            expect(cancelBody['cancellationRequested'], isTrue);

            store.releaseSet.complete();
            await deferred.pendingPumpSettled;
            final status = await app.call(
              Request(
                'GET',
                Uri.parse('http://localhost/api/v1/data/import/$importId'),
                context: {
                  extensionManagementRevalidatorContextKey: revalidator,
                },
              ),
            );
            final body = jsonDecode(await status.readAsString());
            expect(body['status'], 'completed');
            expect(body['store']['status'], 'complete');
            expect(body['store']['imported'], 1);
            expect(
              await store.get(
                namespace: 'cancel-dispatched.plugin',
                key: 'key',
              ),
              'value',
            );
            await deferred.dispose();
          });
        },
      );

      test('only one deferred import can be pending', () async {
        final deferredDir = await deferredTempDir('capacity');
        SharedPreferences.setMockInitialValues({});
        final store = FakeKeyValueStoreService();
        final ownership = PluginStorageOwnershipRegistry(
          namespaceIdentity: store.namespaceIdentity,
          preferencesKey: 'deferred.capacity.ownership',
        );
        await ownership.initialize();
        final deferred = DataExportHandler(
          sections: [
            KvStoreExportSection(
              store: store,
              ownership: ownership,
              coordinator: StorageOperationCoordinator(),
            ),
          ],
          tempDirParent: deferredDir,
          pluginStorageRestoreSafe: () async => false,
        );
        addTearDown(deferred.dispose);
        final zip = File('${deferredDir.path}/capacity.zip')
          ..writeAsBytesSync(
            buildZip({
              'metadata.json': {'formatVersion': 1},
              'store.json': {
                'namespaces': {
                  'capacity.plugin': {'key': 'value'},
                },
                'ownership': [
                  {
                    'pluginId': 'capacity.plugin',
                    'namespace': 'capacity.plugin',
                  },
                ],
              },
            }),
          );
        Future<bool> revalidator() async => true;
        final first = await deferred.importFromZipFile(
          zip,
          ConflictStrategy.skip,
          extensionsAuthorized: true,
          authorizationRevalidator: revalidator,
        );
        final second = await deferred.importFromZipFile(
          zip,
          ConflictStrategy.skip,
          extensionsAuthorized: true,
          authorizationRevalidator: revalidator,
        );
        expect(first.pendingImportId, isNotNull);
        expect(second.isFailed, isTrue);
        expect(second.phase.reason, 'deferred_capacity');
      });

      test(
        'concurrent pending pumps execute one deferred import once',
        () async {
          await runFakeAsyncTest((async) async {
            final deferredDir = await deferredTempDir('once');
            SharedPreferences.setMockInitialValues({});
            final store = _CountingStore();
            final ownership = PluginStorageOwnershipRegistry(
              namespaceIdentity: store.namespaceIdentity,
              preferencesKey: 'deferred.once.ownership',
            );
            await ownership.initialize();
            var safe = false;
            final deferred = DataExportHandler(
              sections: [
                KvStoreExportSection(
                  store: store,
                  ownership: ownership,
                  coordinator: StorageOperationCoordinator(),
                ),
              ],
              tempDirParent: deferredDir,
              pluginStorageRestoreSafe: () async => safe,
            );
            final zip = File('${deferredDir.path}/once.zip')
              ..writeAsBytesSync(
                buildZip({
                  'metadata.json': {'formatVersion': 1},
                  'store.json': {
                    'namespaces': {
                      'once.plugin': {'key': 'value'},
                    },
                    'ownership': [
                      {'pluginId': 'once.plugin', 'namespace': 'once.plugin'},
                    ],
                  },
                }),
              );
            final outcome = await deferred.importFromZipFile(
              zip,
              ConflictStrategy.skip,
              extensionsAuthorized: true,
              authorizationRevalidator: () async => true,
            );
            expect(outcome.pendingImportId, isNotNull);
            safe = true;
            async.elapse(const Duration(milliseconds: 300));
            await store.firstSet.future;
            await Future<void>.value();
            expect(store.setCalls, 1);
            await deferred.dispose();
          });
        },
      );

      test('terminal deferred failure is not reported as success', () async {
        await runFakeAsyncTest((async) async {
          final deferredDir = await deferredTempDir('failure');
          SharedPreferences.setMockInitialValues({});
          final store = _FailingStore();
          final ownership = PluginStorageOwnershipRegistry(
            namespaceIdentity: store.namespaceIdentity,
            preferencesKey: 'deferred.failure.ownership',
          );
          await ownership.initialize();
          final tokens = ProxyTokenService()
            ..registerToken(
              'deferred-failure-token',
              const ProxyCaller(
                id: 'api:failure',
                scopes: {ProxyTokenService.scopeExtensionsManage},
              ),
            );
          var safe = false;
          final deferred = DataExportHandler(
            sections: [
              KvStoreExportSection(
                store: store,
                ownership: ownership,
                coordinator: StorageOperationCoordinator(),
              ),
            ],
            tempDirParent: deferredDir,
            pluginStorageRestoreSafe: () async => safe,
          );
          final app = Router().plus;
          deferred.addRoutes(app);
          final revalidator = ExtensionManagementRevalidator(
            null,
            tokens,
            'deferred-failure-token',
            null,
          );
          final zip = File('${deferredDir.path}/failure.zip')
            ..writeAsBytesSync(
              buildZip({
                'metadata.json': {'formatVersion': 1},
                'store.json': {
                  'namespaces': {
                    'failure.plugin': {'key': 'value'},
                  },
                  'ownership': [
                    {
                      'pluginId': 'failure.plugin',
                      'namespace': 'failure.plugin',
                    },
                  ],
                },
              }),
            );
          final outcome = await deferred.importFromZipFile(
            zip,
            ConflictStrategy.skip,
            extensionsAuthorized: true,
            authorizationRevalidator: revalidator.current,
          );
          final importId = outcome.pendingImportId!;
          safe = true;
          async.elapse(const Duration(milliseconds: 300));
          await deferred.pendingPumpSettled;
          await store.setFinished.future;

          final statusResponse = await app.call(
            Request(
              'GET',
              Uri.parse('http://localhost/api/v1/data/import/$importId'),
              context: {extensionManagementRevalidatorContextKey: revalidator},
            ),
          );
          final status = jsonDecode(await statusResponse.readAsString());
          expect(statusResponse.statusCode, 200);
          expect(status['status'], 'failed');
          expect(status['complete'], isNot(true));
          await deferred.dispose();
        });
      });

      test('uses skip strategy by default', () async {
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
          'profiles.json': <Object?>[],
        });

        await sendPost('/api/v1/data/import', body: zipBytes);

        expect(profileSection.lastStrategy, ConflictStrategy.skip);
      });

      test('uses overwrite strategy when specified', () async {
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 1, 'platform': 'macos'},
          'profiles.json': <Object?>[],
        });

        final response = await sendPost(
          '/api/v1/data/import?onConflict=overwrite',
          body: zipBytes,
        );

        expect(response.statusCode, 200);
        expect(profileSection.lastStrategy, ConflictStrategy.overwrite);
      });

      test('returns 400 for invalid onConflict value', () async {
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 1},
        });

        final response = await sendPost(
          '/api/v1/data/import?onConflict=invalid',
          body: zipBytes,
        );

        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['error'], 'Invalid onConflict value');
      });

      test(
        'returns 400 when the body is not a recognized backup archive',
        () async {
          final response = await sendPost(
            '/api/v1/data/import',
            body: [0, 1, 2, 3, 4, 5],
          );

          expect(response.statusCode, 400);
          expect(
            response.headers['content-type'],
            contains('application/json'),
          );
          final body =
              jsonDecode(await response.readAsString()) as Map<String, dynamic>;
          expect(body['error'], 'Invalid backup archive');
          expect(body.containsKey('reason'), isFalse);
        },
      );

      test('returns 400 for an empty ZIP', () async {
        final response = await sendPost(
          '/api/v1/data/import',
          body: buildZip({}),
        );

        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['error'], 'Invalid backup archive');
      });

      test(
        'returns 400 for an archive containing only unknown files',
        () async {
          final response = await sendPost(
            '/api/v1/data/import',
            body: buildZip({'notes.txt': 'not a backup', 'unknown.json': {}}),
          );

          expect(response.statusCode, 400);
          expect(profileSection.importCalls, 0);
          expect(shotsSection.importCalls, 0);
        },
      );

      test('returns 400 when formatVersion is too high', () async {
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 999, 'platform': 'macos'},
        });

        final response = await sendPost('/api/v1/data/import', body: zipBytes);

        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['message'], contains('999'));
      });

      test('returns 400 for malformed metadata JSON', () async {
        final response = await sendPost(
          '/api/v1/data/import',
          body: buildZipEntries({
            'metadata.json': '{not json',
            'profiles.json': '[]',
          }),
        );

        expect(response.statusCode, 400);
        expect(profileSection.importCalls, 0);
      });

      test('returns 400 when metadata is not an object', () async {
        final response = await sendPost(
          '/api/v1/data/import',
          body: buildZipEntries({'metadata.json': '[1,2,3]'}),
        );

        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['error'], 'Invalid backup archive');
      });

      test('rejects oversized request bodies while streaming', () async {
        final smallHandler = DataExportHandler(
          sections: [shotsSection],
          limits: const DataTransferLimits(maxImportRequestBytes: 100),
        );
        final app = Router().plus;
        smallHandler.addRoutes(app);
        final zipBytes = buildZip({
          'metadata.json': {'formatVersion': 1},
          'shots.json': [
            {'id': 's1'},
          ],
        });
        expect(zipBytes.length, greaterThan(100));

        final response = await app.call(
          Request(
            'POST',
            Uri.parse('http://localhost/api/v1/data/import'),
            body: zipBytes,
            headers: {'content-type': 'application/octet-stream'},
          ),
        );
        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['message'], contains('size limit'));
        expect(shotsSection.importCalls, 0);
      });

      test('returns 408 and cancels a stalled import body', () async {
        const idleTimeout = Duration(milliseconds: 10);
        final stalledHandler = DataExportHandler(
          sections: [shotsSection],
          limits: const DataTransferLimits(syncIdleTimeout: idleTimeout),
        );
        final app = Router().plus;
        stalledHandler.addRoutes(app);
        final cancelled = Completer<void>();
        final body = StreamController<List<int>>(onCancel: cancelled.complete);
        addTearDown(body.close);
        final timers = <ControlledTimer>[];
        final timerArmed = Completer<void>();
        final responseFuture = runZoned(
          () => app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: body.stream,
              headers: {'content-type': 'application/octet-stream'},
            ),
          ),
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              if (duration == idleTimeout) {
                final timer = ControlledTimer(duration, callback);
                timers.add(timer);
                timerArmed.complete();
                return timer;
              }
              return parent.createTimer(zone, duration, callback);
            },
          ),
        );

        await timerArmed.future;
        expect(timers, hasLength(1));
        final timer = timers.single;
        expect(timer.duration, idleTimeout);
        expect(timer.isActive, isTrue);
        timer.fire();

        final response = await responseFuture;
        expect(response.statusCode, 408);
        await cancelled.future;
        expect(timer.isActive, isFalse);
        expect(body.hasListener, isFalse);
      });

      test('rejects an archive exceeding the entry count limit', () async {
        final files = <String, String>{'metadata.json': '{"formatVersion":1}'};
        for (var i = 0; i < 10; i++) {
          files['file$i.json'] = '{}';
        }
        final zipBytes = buildZipEntries(files);
        final smallHandler = DataExportHandler(
          sections: [shotsSection],
          limits: const DataTransferLimits(maxEntryCount: 5),
        );
        final app = Router().plus;
        smallHandler.addRoutes(app);
        final response = await app.call(
          Request(
            'POST',
            Uri.parse('http://localhost/api/v1/data/import'),
            body: zipBytes,
            headers: {'content-type': 'application/octet-stream'},
          ),
        );
        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['message'], contains('too many entries'));
        expect(body['reason'], 'too_many_entries');
      });

      test(
        'rejects a section whose JSON is truncated without importing',
        () async {
          final zipBytes = buildZipEntries({
            'metadata.json': '{"formatVersion":1}',
            'shots.json': '[{"id":"s1"},{"id":',
          });
          final response = await sendPost(
            '/api/v1/data/import',
            body: zipBytes,
          );

          expect(response.statusCode, 400);
          final body = jsonDecode(await response.readAsString());
          expect(body['error'], 'Invalid backup archive');
          expect(shotsSection.importCalls, 0);
        },
      );

      test('returns 400 when a section entry fails CRC verification', () async {
        final zipBytes = buildZipEntries({
          'metadata.json': '{"formatVersion":1}',
          'shots.json': '[{"id":"s1"}]',
        });
        corruptCentralDirectoryCrc(zipBytes, 'shots.json');

        final response = await sendPost('/api/v1/data/import', body: zipBytes);
        expect(response.statusCode, 400);
        final body = jsonDecode(await response.readAsString());
        expect(body['error'], 'Invalid backup archive');
      });

      test(
        'validates every selected entry before importing any section',
        () async {
          final zipBytes = buildZipEntries({
            'metadata.json': '{"formatVersion":1}',
            'profiles.json': '[{"id":"p1"}]',
            'shots.json': '[{"id":"s1"}]',
          });
          corruptCentralDirectoryCrc(zipBytes, 'shots.json');

          final response = await sendPost(
            '/api/v1/data/import',
            body: zipBytes,
          );

          expect(response.statusCode, 400);
          expect(profileSection.importCalls, 0);
          expect(shotsSection.importCalls, 0);
        },
      );

      test(
        'rejects a later section with the wrong root before importing',
        () async {
          final response = await sendPost(
            '/api/v1/data/import',
            body: buildZipEntries({
              'metadata.json': '{"formatVersion":1}',
              'profiles.json': '[{"id":"p1"}]',
              'shots.json': '{}',
            }),
          );

          expect(response.statusCode, 400);
          expect(profileSection.importCalls, 0);
          expect(shotsSection.importCalls, 0);
        },
      );

      test(
        'preserves partial results for individually invalid records',
        () async {
          final importPayload = '[{"id":"ok"},{"id":null}]';
          final section = MockExportSection(
            filename: 'shots.json',
            importPayload: importPayload,
            importResult: const SectionImportResult(
              imported: 1,
              errors: [
                'Failed to import shot: instance of JsonUnsupportedObjectError',
              ],
            ),
          );
          final partialHandler = DataExportHandler(
            sections: [
              MockExportSection(
                filename: 'profiles.json',
                importResult: const SectionImportResult(imported: 5),
              ),
              section,
            ],
          );
          final app = Router().plus;
          partialHandler.addRoutes(app);
          final zipBytes = buildZipEntries({
            'metadata.json': '{"formatVersion":1}',
            'shots.json': importPayload,
          });
          final response = await app.call(
            Request(
              'POST',
              Uri.parse('http://localhost/api/v1/data/import'),
              body: zipBytes,
              headers: {'content-type': 'application/octet-stream'},
            ),
          );
          expect(response.statusCode, 207);
        },
      );

      test(
        'selected-section import only processes requested sections',
        () async {
          final zipBytes = buildZip({
            'metadata.json': {'formatVersion': 1},
            'profiles.json': [
              {'id': 'p1'},
            ],
            'shots.json': [
              {'id': 's1'},
            ],
          });
          final tempDir = await Directory.systemTemp.createTemp('sel-');
          try {
            final zipFile = File('${tempDir.path}/import.zip');
            await zipFile.writeAsBytes(zipBytes);
            final outcome = await handler.importFromZipFile(
              zipFile,
              ConflictStrategy.skip,
              sections: ['profiles'],
            );
            expect(outcome.phase.complete, isTrue);
            expect(profileSection.importCalls, 1);
            expect(shotsSection.importCalls, 0);
          } finally {
            await tempDir.delete(recursive: true);
          }
        },
      );

      test('unknown selected section is rejected', () async {
        final tempDir = await Directory.systemTemp.createTemp('unknown-');
        try {
          final zipFile = File('${tempDir.path}/import.zip');
          await zipFile.writeAsBytes(
            buildZip({
              'metadata.json': {'formatVersion': 1},
            }),
          );
          await expectLater(
            handler.importFromZipFile(
              zipFile,
              ConflictStrategy.skip,
              sections: ['nope'],
            ),
            throwsA(
              isA<InvalidBackupException>().having(
                (e) => e.reason,
                'reason',
                'unknown_selected_section',
              ),
            ),
          );
        } finally {
          await tempDir.delete(recursive: true);
        }
      });

      test(
        'missing metadata.json imports with a warning (legacy behavior)',
        () async {
          final zipBytes = buildZipEntries({'profiles.json': '[{"id":"p1"}]'});
          final response = await sendPost(
            '/api/v1/data/import',
            body: zipBytes,
          );
          expect(response.statusCode, 200);
        },
      );

      test('concurrent imports use isolated temp directories', () async {
        final futures = <Future<Response>>[];
        for (var i = 0; i < 4; i++) {
          futures.add(
            sendPost(
              '/api/v1/data/import',
              body: buildZip({
                'metadata.json': {'formatVersion': 1},
                'profiles.json': [
                  {'id': 'p$i'},
                ],
              }),
            ),
          );
        }
        final responses = await Future.wait(futures);
        for (final response in responses) {
          expect(response.statusCode, 200);
        }
        final leftovers = scratchDir.listSync().whereType<Directory>().where(
          (d) => d.path.contains('reaprime-import-'),
        );
        expect(leftovers, isEmpty);
      });
    });
  });
}
