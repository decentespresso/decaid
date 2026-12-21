import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart' as domain_profile;
import 'package:reaprime/src/models/data/profile_record.dart' as domain_record;
import 'package:reaprime/src/models/data/workflow.dart' as domain_workflow;
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/storage/database_recovery.dart';
import 'package:reaprime/src/services/storage/drift_profile_storage.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

const String databaseFileName = 'streamline_bridge.sqlite';

const String probeGuardVariable = 'NEW_OWNER_RESET_PROBE_GUARD';

bool get isPosix => !Platform.isWindows;

typedef ResetCandidateOutcome = ({
  bool guarded,
  bool isClean,
  DatabaseOwnerResetReport? report,
});

Future<ResetCandidateOutcome> runResetCandidate({
  required String root,
  required String databaseFileName,
  required String legacyGuard,
}) async {
  if (Platform.environment[probeGuardVariable] == legacyGuard) {
    final legacy = await DatabaseReset(
      driftFile: p.join(root, databaseFileName),
      hiveDir: null,
    ).run();
    return (guarded: true, isClean: legacy.isClean, report: null);
  }
  final report = await DatabaseReset.resetOwnedDatabase(
    root: root,
    databaseFileName: databaseFileName,
  );
  return (guarded: false, isClean: report.isClean, report: report);
}

Future<Directory> createTempDir() async {
  final directory = await Directory.systemTemp.createTemp('owned-db-reset-');
  addTearDown(() async {
    if (!await directory.exists()) return;
    if (isPosix) {
      await Process.run('chmod', ['-R', 'u+rwx', directory.path]);
    }
    await directory.delete(recursive: true);
  });
  return directory;
}

Future<String> createRoot(Directory temp) async {
  final root = Directory(p.join(temp.path, 'appdata'));
  await root.create();
  return root.path;
}

String databasePathIn(String root) => p.join(root, databaseFileName);

String quarantinePathFor(String root) =>
    p.join(root, '.$databaseFileName.owner-reset');

Map<String, String> ownedFixtureBytes() => {
  databaseFileName: 'factory database',
  '$databaseFileName-wal': 'factory wal',
  '$databaseFileName-shm': 'factory shm',
  '$databaseFileName-journal': 'factory journal',
  'notes.txt': 'unrelated canary',
};

Future<void> seedOwnedFixture(String root, Map<String, String> bytes) async {
  for (final entry in bytes.entries) {
    await File(p.join(root, entry.key)).writeAsString(entry.value);
  }
}

Future<void> expectOwnedFixtureUnchanged(
  String root,
  Map<String, String> bytes,
  String label,
) async {
  for (final entry in bytes.entries) {
    final file = File(p.join(root, entry.key));
    expect(
      await file.exists(),
      isTrue,
      reason: '$label: ${entry.key} disappeared',
    );
    expect(
      await file.readAsString(),
      entry.value,
      reason: '$label: ${entry.key} was rewritten',
    );
  }
  expect(
    await listNames(root),
    orderedEquals(bytes.keys.toList()..sort()),
    reason: '$label: the fixture directory changed shape',
  );
}

Future<void> expectLinkedRootUnchanged(
  String linkPath,
  String target,
  String label,
) async {
  expect(
    await FileSystemEntity.type(linkPath, followLinks: false),
    FileSystemEntityType.link,
    reason: '$label: the linked root is no longer a link',
  );
  expect(
    await Link(linkPath).target(),
    target,
    reason: '$label: the linked root changed target',
  );
}

Future<Directory> createRelativeTempDir() async {
  final directory = Directory(
    p.join(
      Directory.current.path,
      '.dart_tool',
      'owned-db-reset-relative-${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await directory.create(recursive: true);
  addTearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  return directory;
}

Future<AppDatabase> openDatabase(String path) async {
  final db = AppDatabase(NativeDatabase(File(path)));
  await db.initialize();
  return db;
}

Future<ProfileController> openProfiles(AppDatabase db) async {
  final controller = ProfileController(storage: DriftProfileStorageService(db));
  await controller.initialize();
  return controller;
}

Future<List<String>> listNames(String directory) async {
  final entries = await Directory(directory).list(followLinks: false).toList();
  return entries.map((entry) => p.basename(entry.path)).toList()..sort();
}

Future<Map<String, dynamic>> bundledProfileJson(String filename) async {
  final raw = await rootBundle.loadString('assets/defaultProfiles/$filename');
  return jsonDecode(raw) as Map<String, dynamic>;
}

Future<List<String>> bundledProfileFiles() async {
  final manifest = jsonDecode(
    await rootBundle.loadString('assets/defaultProfiles/manifest.json'),
  ) as Map<String, dynamic>;
  return (manifest['profiles'] as List).cast<String>();
}

Future<Map<String, dynamic>> factoryWorkflowJson() async {
  final files = await bundledProfileFiles();
  final profileJson = await bundledProfileJson(files.first);
  profileJson['title'] = 'Factory profile';
  profileJson['author'] = 'Factory';
  profileJson['tank_temperature'] = 96.5;
  final json = {
    'id': 'factory-workflow',
    'name': 'Factory workflow',
    'description': 'Provisioning workflow edited by factory staff',
    'profile': profileJson,
    'context': {'targetDoseWeight': 18.0, 'targetYield': 36.0},
    'steamSettings': {'targetTemperature': 150, 'duration': 50, 'flow': 0.8},
    'hotWaterData': {
      'targetTemperature': 90,
      'duration': 15,
      'volume': 100,
      'flow': 4.0,
    },
    'rinseData': {'targetTemperature': 90, 'duration': 10, 'flow': 6.0},
  };
  return domain_workflow.Workflow.fromJson(json).toJson();
}

Map<String, dynamic> workflowContent(domain_workflow.Workflow workflow) {
  return Map<String, dynamic>.of(workflow.toJson())..remove('id');
}

Future<({String editedDefaultId, String factoryProfileId})>
provisionFactoryDatabase(String path) async {
  final db = await openDatabase(path);
  try {
    final now = DateTime.utc(2026, 2, 3, 4, 5, 6);
    final workflowJson = await factoryWorkflowJson();

    await db
        .into(db.beans)
        .insert(
          BeansCompanion.insert(
            id: 'bean-factory',
            roaster: 'Factory Roaster',
            name: 'Factory Bean',
            country: const Value('Ethiopia'),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db
        .into(db.beanBatches)
        .insert(
          BeanBatchesCompanion.insert(
            id: 'batch-factory',
            beanId: 'bean-factory',
            roastDate: Value(DateTime.utc(2026, 1, 20)),
            weightRemaining: const Value(250),
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db
        .into(db.grinders)
        .insert(
          GrindersCompanion.insert(
            id: 'grinder-factory',
            model: 'Factory Grinder',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db
        .into(db.shotRecords)
        .insert(
          ShotRecordsCompanion.insert(
            id: 'shot-uploaded',
            timestamp: DateTime.utc(2026, 2, 1, 8),
            workflowJson: workflowJson,
            measurementsJson: '[]',
            beanBatchId: const Value('batch-factory'),
            annotationsJson: const Value({
              'extras': {'uploaded_to_decent': true, 'visualizerId': 'vz-1'},
            }),
          ),
        );
    await db
        .into(db.shotRecords)
        .insert(
          ShotRecordsCompanion.insert(
            id: 'shot-unuploaded',
            timestamp: DateTime.utc(2026, 2, 2, 8),
            workflowJson: workflowJson,
            measurementsJson: '[]',
            annotationsJson: const Value({
              'espressoNotes': 'factory test shot',
            }),
          ),
        );
    await db
        .into(db.steamRecords)
        .insert(
          SteamRecordsCompanion.insert(
            id: 'steam-factory',
            timestamp: DateTime.utc(2026, 2, 2, 9),
            workflowJson: workflowJson,
            measurementsJson: '[]',
          ),
        );
    await db.workflowDao.saveCurrentWorkflow(
      WorkflowsCompanion(
        workflowJson: Value(workflowJson),
        updatedAt: Value(now),
      ),
    );

    final storage = DriftProfileStorageService(db);
    final files = await bundledProfileFiles();
    final editedDefaultJson = await bundledProfileJson(files.first);
    editedDefaultJson['tank_temperature'] = 88.5;
    final editedDefault = domain_record.ProfileRecord.create(
      profile: domain_profile.Profile.fromJson(editedDefaultJson),
      isDefault: true,
      metadata: {'source': 'bundled', 'filename': files.first},
    );
    await storage.store(editedDefault);
    final factoryProfileJson = Map<String, dynamic>.of(editedDefaultJson);
    final factorySteps = (factoryProfileJson['steps'] as List)
        .cast<Map<String, dynamic>>()
        .map(Map<String, dynamic>.of)
        .toList();
    factorySteps.first['seconds'] = 7.0;
    factoryProfileJson['steps'] = factorySteps;
    final factoryProfile = domain_record.ProfileRecord.create(
      profile: domain_profile.Profile.fromJson(factoryProfileJson),
      metadata: {'source': 'factory'},
    );
    await storage.store(factoryProfile);

    final shots = await db.shotDao.getAllShots();
    expect(
      shots.map((shot) => shot.id),
      unorderedEquals(['shot-uploaded', 'shot-unuploaded']),
    );
    final uploaded = await db.shotDao.getShotById('shot-uploaded');
    expect(
      uploaded!.annotationsJson,
      containsPair('extras', {
        'uploaded_to_decent': true,
        'visualizerId': 'vz-1',
      }),
    );
    expect(
      (await db.workflowDao.loadCurrentWorkflow())?.workflowJson['name'],
      'Factory workflow',
    );
    expect(await db.profileDao.getAllProfiles(), hasLength(2));
    final counts = await tableRowCounts(db);
    expect(counts['beans'], 1);
    expect(counts['bean_batches'], 1);
    expect(counts['grinders'], 1);
    expect(counts['steam_records'], 1);
    expect(counts['workflows'], 1);

    return (
      editedDefaultId: editedDefault.id,
      factoryProfileId: factoryProfile.id,
    );
  } finally {
    await db.close();
  }
}

Future<List<Map<String, Object?>>> profileContentRows(AppDatabase db) async {
  final rows = await db
      .customSelect(
        'SELECT id, metadata_hash, compound_hash, parent_id, visibility, '
        'is_default, profile_json, metadata FROM profile_records ORDER BY id',
      )
      .get();
  return rows.map((row) => row.data).toList();
}

Future<Map<String, int>> tableRowCounts(AppDatabase db) async {
  final counts = <String, int>{};
  for (final table in emptyInstallTables) {
    final row = await db
        .customSelect('SELECT COUNT(*) AS c FROM $table')
        .getSingle();
    counts[table] = row.data['c'] as int;
  }
  return counts;
}

const List<String> emptyInstallTables = [
  'beans',
  'bean_batches',
  'grinders',
  'shot_records',
  'steam_records',
  'workflows',
  'profile_records',
];

final Map<String, int> emptyTableRowCounts = {
  for (final table in emptyInstallTables) table: 0,
};

Future<void> leaveCapturedWalSidecars(String path) async {
  final db = await openDatabase(path);
  final journalMode = await db
      .customSelect('PRAGMA journal_mode=WAL')
      .getSingle();
  expect(journalMode.data.values.first, 'wal');
  await db
      .into(db.beans)
      .insert(
        BeansCompanion.insert(
          id: 'wal-bean',
          roaster: 'Wal Roaster',
          name: 'Wal Bean',
          createdAt: DateTime.utc(2026, 2, 3),
          updatedAt: DateTime.utc(2026, 2, 3),
        ),
      );
  final wal = File('$path-wal');
  final shm = File('$path-shm');
  expect(await wal.exists(), isTrue, reason: 'real WAL sidecar expected');
  expect(await shm.exists(), isTrue, reason: 'real SHM sidecar expected');
  final walBytes = await wal.readAsBytes();
  final shmBytes = await shm.readAsBytes();
  expect(walBytes.length, greaterThan(0));
  expect(shmBytes.length, greaterThan(0));
  await db.close();
  await wal.writeAsBytes(walBytes, flush: true);
  await shm.writeAsBytes(shmBytes, flush: true);
}

Future<void> leaveCapturedRollbackJournal(String path) async {
  final raw = sqlite3.sqlite3.open(path);
  try {
    raw.execute('PRAGMA journal_mode=DELETE');
    raw.execute('BEGIN IMMEDIATE');
    raw.execute(
      'INSERT INTO grinders (id, model, created_at, updated_at) '
      "VALUES ('journal-grinder', 'Journal Grinder', 0, 0)",
    );
    final journal = File('$path-journal');
    expect(await journal.exists(), isTrue, reason: 'real hot journal expected');
    final journalBytes = await journal.readAsBytes();
    expect(journalBytes.length, greaterThan(0));
    raw.execute('ROLLBACK');
    await journal.writeAsBytes(journalBytes, flush: true);
  } finally {
    raw.close();
  }
}

Future<bool> isCaseInsensitiveDirectory(String path) async {
  final probe = File(p.join(path, 'case-probe'));
  await probe.writeAsString('probe');
  final alias = await File(p.join(path, 'CASE-PROBE')).exists();
  await probe.delete();
  return alias;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('production-like installation', () {
    test(
      'a closed WAL database resets and reopens as a clean install',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final path = databasePathIn(root);
        final provisioned = await provisionFactoryDatabase(path);
        await leaveCapturedWalSidecars(path);
        expect(await File('$path-wal').exists(), isTrue);
        expect(await File('$path-shm').exists(), isTrue);

        final report = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(report.failures, isEmpty);
        expect(report.status, DatabaseOwnerResetStatus.reset);
        expect(report.isClean, isTrue);
        expect(
          report.removedPaths,
          unorderedEquals([path, '$path-wal', '$path-shm']),
        );
        expect(await listNames(root), isEmpty);
        expect(await Directory(quarantinePathFor(root)).exists(), isFalse);

        final reopened = await openDatabase(path);
        addTearDown(reopened.close);
        expect(await tableRowCounts(reopened), {
          'beans': 0,
          'bean_batches': 0,
          'grinders': 0,
          'shot_records': 0,
          'steam_records': 0,
          'workflows': 0,
          'profile_records': 0,
        });
        final version = await reopened
            .customSelect('PRAGMA user_version')
            .getSingle();
        expect(version.data['user_version'], 6);

        final profiles = await openProfiles(reopened);
        addTearDown(profiles.dispose);
        final defaultIds = (await reopened.profileDao.getAllProfiles())
            .map((row) => row.id)
            .toSet();
        expect(defaultIds, isNotEmpty);
        expect(
          (await reopened.workflowDao.loadCurrentWorkflow()),
          isNull,
          reason: 'a clean install has no stored current workflow',
        );

        final referenceRoot = p.join(temp.path, 'clean-install');
        await Directory(referenceRoot).create();
        final reference = await openDatabase(databasePathIn(referenceRoot));
        addTearDown(reference.close);
        final referenceProfiles = await openProfiles(reference);
        addTearDown(referenceProfiles.dispose);

        expect(
          await profileContentRows(reopened),
          await profileContentRows(reference),
        );
        expect(await tableRowCounts(reopened), await tableRowCounts(reference));

        final files = await bundledProfileFiles();
        final pristine = domain_record.ProfileRecord.create(
          profile: domain_profile.Profile.fromJson(
            await bundledProfileJson(files.first),
          ),
          isDefault: true,
          metadata: {'source': 'bundled', 'filename': files.first},
        );
        expect(
          await reopened.profileDao.getProfileById(pristine.id),
          isNotNull,
          reason: 'the pristine bundled default is restored by its own owner',
        );
        expect(
          await reopened.profileDao.getProfileById(provisioned.editedDefaultId),
          isNull,
          reason: 'the factory edit of a bundled default is gone',
        );
        expect(
          await reopened.profileDao.getProfileById(
            provisioned.factoryProfileId,
          ),
          isNull,
          reason: 'the factory-created profile is gone',
        );
      },
    );

    test('SQLite alone holds no stock profiles or workflow defaults', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await provisionFactoryDatabase(path);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );
      expect(report.isClean, isTrue);

      final reopened = await openDatabase(path);
      addTearDown(reopened.close);
      expect(
        await tableRowCounts(reopened),
        emptyTableRowCounts,
        reason:
            'stock profiles are seeded by ProfileController from the bundled '
            'assets on every start, so the reset guarantees an empty schema '
            'here, not seeded stock content',
      );

      final profiles = await openProfiles(reopened);
      addTearDown(profiles.dispose);
      final seeded = await reopened.profileDao.getAllProfiles();
      expect(seeded.length, (await bundledProfileFiles()).length);
      expect(seeded.every((row) => row.isDefault), isTrue);
      expect(
        await reopened.workflowDao.loadCurrentWorkflow(),
        isNull,
        reason:
            'a fresh install stores no current workflow, so the memory owner '
            'has to supply the stock workflow',
      );

      final persistence = PersistenceController(
        storageService: DriftStorageService(reopened),
      );
      addTearDown(persistence.dispose);
      final workflowController = WorkflowController();
      addTearDown(workflowController.dispose);
      final stored = await persistence.loadWorkflow();
      expect(stored, isNull);
      if (stored != null) workflowController.setWorkflow(stored);

      final referenceRoot = p.join(temp.path, 'clean-install');
      await Directory(referenceRoot).create();
      final reference = await openDatabase(databasePathIn(referenceRoot));
      addTearDown(reference.close);
      final referencePersistence = PersistenceController(
        storageService: DriftStorageService(reference),
      );
      addTearDown(referencePersistence.dispose);
      final referenceWorkflowController = WorkflowController();
      addTearDown(referenceWorkflowController.dispose);
      final referenceStored = await referencePersistence.loadWorkflow();
      expect(referenceStored, isNull);
      if (referenceStored != null) {
        referenceWorkflowController.setWorkflow(referenceStored);
      }

      expect(
        workflowContent(workflowController.currentWorkflow),
        workflowContent(referenceWorkflowController.currentWorkflow),
        reason:
            'the reset installation must reach the same stock workflow as a '
            'separately created clean installation through the normal load',
      );
      expect(
        workflowController.currentWorkflow.id,
        isNot(referenceWorkflowController.currentWorkflow.id),
      );
    });

    test('a real rollback-journal file is removed with the database', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await provisionFactoryDatabase(path);
      await leaveCapturedRollbackJournal(path);
      expect(await File('$path-journal').exists(), isTrue);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.isClean, isTrue);
      expect(report.removedPaths, unorderedEquals([path, '$path-journal']));
      expect(await listNames(root), isEmpty);
    });

    test('plain-file sidecar controls are removed by exact name', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('database-shape fixture');
      await File('$path-wal').writeAsString('wal-shape fixture');
      await File('$path-shm').writeAsString('shm-shape fixture');
      await File('$path-journal').writeAsString('journal-shape fixture');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.isClean, isTrue);
      expect(await listNames(root), isEmpty);
    });
  });

  group('refusals fail closed', () {
    test('a missing root is not evidence of a clean database', () async {
      final temp = await createTempDir();
      final missing = p.join(temp.path, 'absent-root');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: missing,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(report.failures, contains(DatabaseOwnerResetFailure.rootMissing));
      expect(report.removedPaths, isEmpty);
      expect(await Directory(missing).exists(), isFalse);
    });

    test('a raw parent component in the root spelling is refused', () async {
      final temp = await createTempDir();
      final relativeTemp = p.relative(temp.path);
      final spellings = <String>[
        p.join(relativeTemp, 'inert-root', '..'),
        p.join(relativeTemp, '..'),
        p.join(relativeTemp, 'inert', '.', '..', 'inert-root'),
        p.join(relativeTemp, 'inert', 'inert', '..', '..', 'inert-root'),
        '${p.join(relativeTemp, 'inert-root', '..')}${p.separator}',
        '${p.join(relativeTemp, 'inert-root')}${p.separator}..',
        p.join(temp.path, 'inert-root', '..'),
        p.join(temp.path, '..'),
        '${p.join(temp.path, 'inert-root', '..')}${p.separator}.',
      ];
      if (Platform.isWindows) {
        final alternateSeparator = p.separator == '/' ? r'\' : '/';
        spellings.addAll([
          '${p.join(relativeTemp, 'inert-root')}$alternateSeparator..',
          '${p.join(temp.path, 'inert-root', '..')}$alternateSeparator',
        ]);
      }

      for (final spelling in spellings) {
        final report = await DatabaseReset.resetOwnedDatabase(
          root: spelling,
          databaseFileName: databaseFileName,
        );

        expect(
          report.status,
          DatabaseOwnerResetStatus.refused,
          reason: 'spelling "$spelling" was not refused',
        );
        expect(report.failures, [
          DatabaseOwnerResetFailure.rootTraversalComponent,
        ], reason: 'spelling "$spelling" was not refused as a traversal');
        expect(report.removedPaths, isEmpty);
        expect(report.reclaimedPaths, isEmpty);
        expect(
          await listNames(temp.path),
          isEmpty,
          reason: 'spelling "$spelling" created or removed an entry',
        );
      }
    });

    test('harmless suffix spellings name the same ordinary boundary', () async {
      final temp = await createTempDir();
      final suffixes = <String>[
        '',
        p.separator,
        p.separator * 2,
        '${p.separator}.',
        '${p.separator}.${p.separator}',
      ];
      if (Platform.isWindows) {
        final alternateSeparator = p.separator == '/' ? r'\' : '/';
        suffixes.addAll([
          alternateSeparator,
          '$alternateSeparator.',
          alternateSeparator * 2,
        ]);
      }

      for (var index = 0; index < suffixes.length; index++) {
        final suffix = suffixes[index];
        final root = Directory(p.join(temp.path, 'appdata-$index'));
        await root.create();
        final path = p.join(root.path, databaseFileName);
        await File(path).writeAsString('database for suffix "$suffix"');

        final report = await DatabaseReset.resetOwnedDatabase(
          root: '${root.path}$suffix',
          databaseFileName: databaseFileName,
        );

        expect(
          report.status,
          DatabaseOwnerResetStatus.reset,
          reason: 'absolute suffix "$suffix" was not accepted as a boundary',
        );
        expect(report.failures, isEmpty);
        expect(report.removedPaths, [path]);
        expect(await listNames(root.path), isEmpty);
      }

      final relativeTemp = await createRelativeTempDir();
      for (var index = 0; index < suffixes.length; index++) {
        final suffix = suffixes[index];
        final root = Directory(p.join(relativeTemp.path, 'appdata-$index'));
        await root.create();
        final base = p.relative(root.path);
        final path = p.join(base, databaseFileName);
        await File(path).writeAsString('relative database for "$suffix"');

        final report = await DatabaseReset.resetOwnedDatabase(
          root: '$base$suffix',
          databaseFileName: databaseFileName,
        );

        expect(
          report.status,
          DatabaseOwnerResetStatus.reset,
          reason: 'relative suffix "$suffix" was not accepted as a boundary',
        );
        expect(report.failures, isEmpty);
        expect(report.removedPaths, [path]);
        expect(await listNames(root.path), isEmpty);
      }
    });

    test('a symlinked root does not grant ownership outside it', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final canary = File(databasePathIn(root));
      await canary.writeAsString('factory database');
      final link = Link(p.join(temp.path, 'linked-root'));
      await link.create(root);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: link.path,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(report.failures, contains(DatabaseOwnerResetFailure.rootIsLink));
      expect(await canary.exists(), isTrue);
      expect(await canary.readAsString(), 'factory database');
      expect(await link.exists(), isTrue);
    });

    test(
      'a traversal spelling beside a linked root is refused untouched',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final ownedBytes = ownedFixtureBytes();
        await seedOwnedFixture(root, ownedBytes);
        final outside = Directory(p.join(temp.path, 'outside'));
        await outside.create();
        final outsideBytes = ownedFixtureBytes();
        await seedOwnedFixture(outside.path, outsideBytes);
        final linkedRoot = Link(p.join(temp.path, 'linked-root'));
        await linkedRoot.create(root);

        final spellings = <String>[
          p.join(linkedRoot.path, '..', 'outside'),
          p.join(linkedRoot.path, '.', '..', 'outside'),
          '${p.join(linkedRoot.path, '..', 'outside')}${p.separator}',
          '${p.join(linkedRoot.path, '..')}${p.separator}outside',
        ];
        if (Platform.isWindows) {
          final alternateSeparator = p.separator == '/' ? r'\' : '/';
          spellings.addAll([
            '${p.join(linkedRoot.path, '..')}${alternateSeparator}outside',
            '${p.join(linkedRoot.path)}$alternateSeparator..'
                '${alternateSeparator}outside',
          ]);
        }

        for (final spelling in spellings) {
          final report = await DatabaseReset.resetOwnedDatabase(
            root: spelling,
            databaseFileName: databaseFileName,
          );

          expect(
            report.status,
            DatabaseOwnerResetStatus.refused,
            reason: 'spelling "$spelling" was not refused',
          );
          expect(report.failures, [
            DatabaseOwnerResetFailure.rootTraversalComponent,
          ], reason: 'spelling "$spelling" was not refused as a traversal');
          expect(report.removedPaths, isEmpty);
          expect(report.reclaimedPaths, isEmpty);
          await expectLinkedRootUnchanged(
            linkedRoot.path,
            root,
            'spelling "$spelling"',
          );
          await expectOwnedFixtureUnchanged(
            root,
            ownedBytes,
            'spelling "$spelling" link target',
          );
          await expectOwnedFixtureUnchanged(
            outside.path,
            outsideBytes,
            'spelling "$spelling" outside directory',
          );
        }
      },
      skip: isPosix ? null : 'POSIX link creation required',
    );

    test('a harmless suffix does not soften a linked root', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final ownedBytes = ownedFixtureBytes();
      await seedOwnedFixture(root, ownedBytes);
      final linkedRoot = Link(p.join(temp.path, 'linked-root'));
      await linkedRoot.create(root);

      final spellings = <String>[
        '${linkedRoot.path}${p.separator}',
        '${linkedRoot.path}${p.separator}.',
        '${linkedRoot.path}${p.separator}${p.separator}',
        '${linkedRoot.path}${p.separator}.${p.separator}',
      ];
      if (Platform.isWindows) {
        final alternateSeparator = p.separator == '/' ? r'\' : '/';
        spellings.addAll([
          '${linkedRoot.path}$alternateSeparator',
          '${linkedRoot.path}$alternateSeparator.',
        ]);
      }

      for (final spelling in spellings) {
        final report = await DatabaseReset.resetOwnedDatabase(
          root: spelling,
          databaseFileName: databaseFileName,
        );

        expect(
          report.status,
          DatabaseOwnerResetStatus.refused,
          reason: 'spelling "$spelling" was not refused',
        );
        expect(report.failures, [
          DatabaseOwnerResetFailure.rootIsLink,
        ], reason: 'spelling "$spelling" was not refused as a link');
        expect(report.removedPaths, isEmpty);
        expect(report.reclaimedPaths, isEmpty);
        await expectLinkedRootUnchanged(
          linkedRoot.path,
          root,
          'spelling "$spelling"',
        );
        await expectOwnedFixtureUnchanged(
          root,
          ownedBytes,
          'spelling "$spelling" link target',
        );
      }
    }, skip: isPosix ? null : 'POSIX link creation required');

    test('a root that is a regular file is refused', () async {
      final temp = await createTempDir();
      final root = File(p.join(temp.path, 'root-file'));
      await root.writeAsString('not a directory');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root.path,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.rootNotDirectory),
      );
      expect(await root.readAsString(), 'not a directory');
    });

    test('an unlistable root leaves every entry untouched', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');
      await Process.run('chmod', ['000', root]);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.rootUnlistable),
      );
      await Process.run('chmod', ['700', root]);
      expect(await File(path).readAsString(), 'factory database');
    }, skip: isPosix ? null : 'POSIX permissions required');

    test(
      'a database file name outside the supported name contract is refused',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final owned = File(p.join(root, databaseFileName));
        await owned.writeAsString('db');
        final traversalCanary = File(p.join(temp.path, 'escape.sqlite'));
        await traversalCanary.writeAsString('traversal canary');
        final absoluteDirectory = Directory(p.join(temp.path, 'absolute'));
        await absoluteDirectory.create();
        final absoluteCanary = File(
          p.join(absoluteDirectory.path, databaseFileName),
        );
        await absoluteCanary.writeAsString('absolute canary');

        for (final name in [
          '',
          '.',
          '..',
          '.$databaseFileName',
          '$databaseFileName.',
          ' $databaseFileName',
          '$databaseFileName ',
          'streamline:bridge.sqlite',
          '$databaseFileName:stream',
          'nested/$databaseFileName',
          '../escape.sqlite',
          p.join(absoluteDirectory.path, databaseFileName),
          r'nested\streamline_bridge.sqlite',
          'CON',
          'con.sqlite',
          'Nul.db',
          'com1',
          'lpt9.sqlite',
          'café.sqlite',
        ]) {
          final report = await DatabaseReset.resetOwnedDatabase(
            root: root,
            databaseFileName: name,
          );
          expect(report.status, DatabaseOwnerResetStatus.refused, reason: name);
          expect(
            report.failures,
            contains(DatabaseOwnerResetFailure.invalidDatabaseFileName),
            reason: name,
          );
        }
        expect(await owned.readAsString(), 'db');
        expect(await traversalCanary.readAsString(), 'traversal canary');
        expect(await absoluteCanary.readAsString(), 'absolute canary');
      },
    );

    test(
      'a symlinked database path is refused and its target survives',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final target = File(p.join(temp.path, 'factory-database.sqlite'));
        await target.writeAsString('factory database');
        final link = Link(databasePathIn(root));
        await link.create(target.path);

        final report = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(report.status, DatabaseOwnerResetStatus.refused);
        expect(
          report.failures,
          contains(DatabaseOwnerResetFailure.ownedPathIsLink),
        );
        expect(await target.readAsString(), 'factory database');
        expect(await link.exists(), isTrue);
      },
    );

    test('a directory owning the database name is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final squatter = Directory(databasePathIn(root));
      await squatter.create();
      await File(p.join(squatter.path, 'inner')).writeAsString('inner');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.ownedPathIsDirectory),
      );
      expect(
        await File(p.join(squatter.path, 'inner')).readAsString(),
        'inner',
      );
    });

    test('a non-regular database path is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final fifoPath = databasePathIn(root);
      final result = await Process.run('mkfifo', [fifoPath]);
      expect(result.exitCode, 0);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.ownedPathNotRegularFile),
      );
      expect(
        await FileSystemEntity.type(fifoPath),
        isNot(FileSystemEntityType.notFound),
      );
    }, skip: isPosix ? null : 'POSIX permissions required');

    test(
      'a case-fold-equal sibling name makes the owned name ambiguous',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        if (await isCaseInsensitiveDirectory(root)) {
          markTestSkipped('filesystem cannot hold a case-variant sibling');
          return;
        }
        await File(databasePathIn(root)).writeAsString('factory database');
        await File(p.join(root, 'STREAMLINE_BRIDGE.SQLITE'))
            .writeAsString('unowned sibling');

        final report = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(report.status, DatabaseOwnerResetStatus.refused);
        expect(
          report.failures,
          contains(DatabaseOwnerResetFailure.ambiguousOwnedName),
        );
        expect(
          await File(databasePathIn(root)).readAsString(),
          'factory database',
        );
        expect(
          await File(p.join(root, 'STREAMLINE_BRIDGE.SQLITE')).readAsString(),
          'unowned sibling',
        );
      },
      skip: isPosix
          ? null
          : 'case-variant siblings are not creatable on Windows',
    );

    test('a symlinked quarantine path is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final outside = Directory(p.join(temp.path, 'outside'));
      await outside.create();
      final canary = File(p.join(outside.path, databaseFileName));
      await canary.writeAsString('outside database');
      await Link(quarantinePathFor(root)).create(outside.path);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.quarantineIsLink),
      );
      expect(await canary.readAsString(), 'outside database');
      expect(
        await File(databasePathIn(root)).readAsString(),
        'factory database',
      );
    });

    test('a quarantine path that is not a directory is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final squatter = File(quarantinePathFor(root));
      await squatter.writeAsString('not a quarantine');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.quarantineNotDirectory),
      );
      expect(await squatter.readAsString(), 'not a quarantine');
      expect(await File(databasePathIn(root)).exists(), isTrue);
    });

    test('a mixed quarantine is refused, not deleted', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final quarantine = Directory(quarantinePathFor(root));
      await quarantine.create();
      final expected = File(p.join(quarantine.path, '$databaseFileName-wal'));
      await expected.writeAsString('stranded wal');
      final unexpected = File(p.join(quarantine.path, 'someone-elses.bin'));
      await unexpected.writeAsString('unowned bytes');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.unexpectedQuarantineEntry),
      );
      expect(await expected.readAsString(), 'stranded wal');
      expect(await unexpected.readAsString(), 'unowned bytes');
      expect(
        await File(databasePathIn(root)).readAsString(),
        'factory database',
      );
      expect(await quarantine.exists(), isTrue);
    });

    test('a non-regular quarantine entry is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final quarantine = Directory(quarantinePathFor(root));
      await quarantine.create();
      final target = File(p.join(temp.path, 'quarantine-target'));
      await target.writeAsString('target bytes');
      final link = Link(p.join(quarantine.path, databaseFileName));
      await link.create(target.path);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.quarantineEntryNotRegularFile),
      );
      expect(await target.readAsString(), 'target bytes');
      expect(await link.exists(), isTrue);
    });

    test('an unlistable quarantine directory is refused', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final quarantine = Directory(quarantinePathFor(root));
      await quarantine.create();
      await Process.run('chmod', ['000', quarantine.path]);

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.quarantineUnlistable),
      );
      await Process.run('chmod', ['700', quarantine.path]);
      expect(await File(databasePathIn(root)).exists(), isTrue);
    }, skip: isPosix ? null : 'POSIX permissions required');

    test(
      'a possible legacy quarantine blocks the reset and survives',
      () async {
        for (final prefix in [
          '$databaseFileName.reset-',
          '$databaseFileName-wal.reset-',
          '$databaseFileName-shm.reset-',
          '$databaseFileName-journal.reset-',
        ]) {
          final temp = await createTempDir();
          final root = await createRoot(temp);
          final path = databasePathIn(root);
          await File(path).writeAsString('factory database');
          await File('$path-wal').writeAsString('factory wal');
          final legacy = File(p.join(root, '${prefix}2026-01-01T00-00-00'));
          await legacy.writeAsString('possible legacy quarantine bytes');

          final report = await DatabaseReset.resetOwnedDatabase(
            root: root,
            databaseFileName: databaseFileName,
          );

          expect(
            report.status,
            DatabaseOwnerResetStatus.refused,
            reason: prefix,
          );
          expect(report.isClean, isFalse, reason: prefix);
          expect(
            report.failures,
            contains(DatabaseOwnerResetFailure.legacyQuarantinePresent),
            reason: prefix,
          );
          expect(report.removedPaths, isEmpty, reason: prefix);
          expect(report.reclaimedPaths, isEmpty, reason: prefix);
          expect(
            await legacy.readAsString(),
            'possible legacy quarantine bytes',
            reason: prefix,
          );
          expect(await File(path).readAsString(), 'factory database');
          expect(await File('$path-wal').readAsString(), 'factory wal');
          expect(await Directory(quarantinePathFor(root)).exists(), isFalse);
        }
      },
    );

    test('a possible legacy quarantine directory survives untouched', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final legacy = Directory(
        p.join(root, '$databaseFileName.reset-2026-01-01T00-00-00'),
      );
      await legacy.create();
      final inner = File(p.join(legacy.path, 'quarantined.sqlite'));
      await inner.writeAsString('quarantined bytes');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(report.isClean, isFalse);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.legacyQuarantinePresent),
      );
      expect(await inner.readAsString(), 'quarantined bytes');
      expect(
        await File(databasePathIn(root)).readAsString(),
        'factory database',
      );
    });

    test('a non-ASCII sibling blocks the reset on every platform', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      await File(databasePathIn(root)).writeAsString('factory database');
      final sibling = File(p.join(root, 'café-notes.txt'));
      await sibling.writeAsString('unrelated non-ASCII bytes');

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(report.isClean, isFalse);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.nonAsciiEntryName),
      );
      expect(report.removedPaths, isEmpty);
      expect(await sibling.readAsString(), 'unrelated non-ASCII bytes');
      expect(
        await File(databasePathIn(root)).readAsString(),
        'factory database',
      );
    });

    test('a host-resolved long-s database name is never deleted', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final longSName = '\u017ftreamline_bridge.sqlite';
      final canary = File(p.join(root, longSName));
      await canary.writeAsString('long-s database bytes');
      if (!(await listNames(root)).contains(longSName)) {
        markTestSkipped('host does not retain the long-s entry name');
        return;
      }
      if (!await File(databasePathIn(root)).exists()) {
        markTestSkipped('host does not resolve the long-s alias');
        return;
      }

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.status, DatabaseOwnerResetStatus.refused);
      expect(report.isClean, isFalse);
      expect(
        report.failures,
        contains(DatabaseOwnerResetFailure.nonAsciiEntryName),
      );
      expect(report.removedPaths, isEmpty);
      expect(await canary.readAsString(), 'long-s database bytes');
      expect(await listNames(root), [longSName]);
    });
  });

  group('root boundary parser', () {
    test('raw Windows parent components are refused', () {
      const spellings = [
        r'C:..',
        r'C:../x',
        r'C:..\x',
        r'C:/..',
        r'C:\a\..\b',
        r'C:/a\..\b',
        r'\a/..\b',
        r'..\a',
        r'C:a\..\b',
        r'\\server\..\share',
        r'\\..\share\x',
        r'\\server\share\..\x',
        r'\\server\share\a\..',
        r'\\?\C:\..\x',
      ];

      for (final spelling in spellings) {
        final boundary = DatabaseReset.validatedRootBoundary(
          spelling,
          style: p.Style.windows,
        );

        expect(
          boundary.spelling,
          isNull,
          reason: 'spelling "$spelling" produced a boundary',
        );
        expect(
          boundary.failure,
          DatabaseOwnerResetFailure.rootTraversalComponent,
          reason: 'spelling "$spelling" was not refused as a traversal',
        );
      }
    });

    test('ordinary Windows roots and harmless suffixes are preserved', () {
      const cases = <String, String>{
        r'C:\': r'C:\',
        'C:': 'C:',
        r'C:\Users\app\': r'C:\Users\app',
        r'C:\Users\app\.': r'C:\Users\app',
        'C:/Users/app/': 'C:/Users/app',
        r'\\server\share': r'\\server\share',
        r'\\server\share\': r'\\server\share',
        r'\\server\share\data\.': r'\\server\share\data',
        r'\\?\C:\': r'\\?\C:\',
        r'\\?\UNC\server\share\data': r'\\?\UNC\server\share\data',
      };

      for (final entry in cases.entries) {
        final boundary = DatabaseReset.validatedRootBoundary(
          entry.key,
          style: p.Style.windows,
        );

        expect(
          boundary.failure,
          isNull,
          reason: 'spelling "${entry.key}" was refused',
        );
        expect(
          boundary.spelling,
          entry.value,
          reason: 'spelling "${entry.key}" was rewritten',
        );
      }
    });

    test('POSIX roots and literal backslashes are preserved', () {
      const cases = <String, String>{
        '/': '/',
        '//': '//',
        '/a/b/': '/a/b',
        '/a/b/.': '/a/b',
        '/a/./b': '/a/./b',
        'appdata/': 'appdata',
        'appdata/.': 'appdata',
        r'a\..\b': r'a\..\b',
        r'/a/b\..': r'/a/b\..',
        r'C:..': r'C:..',
      };

      for (final entry in cases.entries) {
        final boundary = DatabaseReset.validatedRootBoundary(
          entry.key,
          style: p.Style.posix,
        );

        expect(
          boundary.failure,
          isNull,
          reason: 'spelling "${entry.key}" was refused',
        );
        expect(
          boundary.spelling,
          entry.value,
          reason: 'spelling "${entry.key}" was rewritten',
        );
      }
    });

    test('POSIX parent components are refused', () {
      const spellings = [
        '..',
        '../a',
        'a/..',
        '/..',
        '/a/../b',
        '/a/./../b',
        'a/./..',
      ];

      for (final spelling in spellings) {
        final boundary = DatabaseReset.validatedRootBoundary(
          spelling,
          style: p.Style.posix,
        );

        expect(
          boundary.spelling,
          isNull,
          reason: 'spelling "$spelling" produced a boundary',
        );
        expect(
          boundary.failure,
          DatabaseOwnerResetFailure.rootTraversalComponent,
          reason: 'spelling "$spelling" was not refused as a traversal',
        );
      }
    });

    test('the host default style names the same boundary as host style', () {
      final defaultBoundary = DatabaseReset.validatedRootBoundary('appdata/');
      final hostBoundary = DatabaseReset.validatedRootBoundary(
        'appdata/',
        style: p.Style.platform,
      );

      expect(defaultBoundary.failure, isNull);
      expect(hostBoundary.failure, isNull);
      expect(defaultBoundary.spelling, 'appdata');
      expect(hostBoundary.spelling, defaultBoundary.spelling);
    });
  });

  group('failure, retry and repeatability', () {
    test(
      'an unremovable quarantine reports incomplete and a retry finishes',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final path = databasePathIn(root);
        final quarantine = Directory(quarantinePathFor(root));
        await quarantine.create();
        final stranded = File('$path-wal');
        await File(p.join(quarantine.path, '$databaseFileName-wal'))
            .writeAsString('stranded wal');
        await File(path).writeAsString('factory database');
        await Process.run('chmod', ['500', quarantine.path]);

        final first = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(first.status, DatabaseOwnerResetStatus.incomplete);
        expect(first.isClean, isFalse);
        expect(
          first.failures,
          contains(DatabaseOwnerResetFailure.deleteFailed),
        );
        expect(first.removedPaths, isEmpty);
        expect(await File(path).readAsString(), 'factory database');
        expect(
          await File(p.join(quarantine.path, '$databaseFileName-wal')).exists(),
          isTrue,
        );

        await Process.run('chmod', ['700', quarantine.path]);

        final second = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(second.failures, isEmpty);
        expect(second.status, DatabaseOwnerResetStatus.reset);
        expect(second.reclaimedPaths, [
          p.join(quarantine.path, '$databaseFileName-wal'),
        ]);
        expect(second.removedPaths, [path]);
        expect(await listNames(root), isEmpty);
        expect(await stranded.exists(), isFalse);

        final third = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(third.status, DatabaseOwnerResetStatus.alreadyClean);
        expect(third.isClean, isTrue);
        expect(third.removedPaths, isEmpty);
      },
      skip: isPosix ? null : 'POSIX permissions required',
    );

    test(
      'an unwritable root reports incomplete and leaves the database',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final path = databasePathIn(root);
        await File(path).writeAsString('factory database');
        await Process.run('chmod', ['500', root]);

        final report = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(report.status, DatabaseOwnerResetStatus.incomplete);
        expect(report.isClean, isFalse);
        expect(
          report.failures,
          contains(DatabaseOwnerResetFailure.quarantineCreateFailed),
        );
        await Process.run('chmod', ['700', root]);
        expect(await File(path).readAsString(), 'factory database');

        final retry = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(retry.isClean, isTrue);
        expect(await listNames(root), isEmpty);
      },
      skip: isPosix ? null : 'POSIX permissions required',
    );

    test('a reset is idempotent on an empty owned root', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);

      final first = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );
      final second = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(first.status, DatabaseOwnerResetStatus.alreadyClean);
      expect(second.status, DatabaseOwnerResetStatus.alreadyClean);
      expect(second.removedPaths, isEmpty);
      expect(second.failures, isEmpty);
    });
  });

  group('isolation', () {
    test('unrelated siblings and Hive state survive the reset', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');
      await File('$path-wal').writeAsString('factory wal');
      await File(p.join(root, 'other.sqlite'))
          .writeAsString('unrelated database');
      await File(p.join(root, 'other.sqlite-wal'))
          .writeAsString('unrelated wal');
      final logs = Directory(p.join(root, 'logs'));
      await logs.create();
      await File(p.join(logs.path, 'log.txt')).writeAsString('factory log');
      final plugins = Directory(p.join(root, 'plugins'));
      await plugins.create();
      await File(p.join(plugins.path, 'factory.reaplugin'))
          .writeAsString('zip');
      final storePath = p.join(root, 'store');
      await Directory(storePath).create();
      Hive.init(storePath);
      final box = await Hive.openBox<String>('factoryState');
      await box.put('token', 'factory-token');
      await box.close();

      final report = await DatabaseReset.resetOwnedDatabase(
        root: root,
        databaseFileName: databaseFileName,
      );

      expect(report.isClean, isTrue);
      expect(
        await listNames(root),
        ['logs', 'other.sqlite', 'other.sqlite-wal', 'plugins', 'store']
          ..sort(),
      );
      expect(
        await File(p.join(root, 'other.sqlite')).readAsString(),
        'unrelated database',
      );
      expect(
        await File(p.join(root, 'other.sqlite-wal')).readAsString(),
        'unrelated wal',
      );
      expect(
        await File(p.join(logs.path, 'log.txt')).readAsString(),
        'factory log',
      );
      expect(
        await File(p.join(plugins.path, 'factory.reaplugin')).readAsString(),
        'zip',
      );

      await Hive.close();
      Hive.init(storePath);
      final reopened = await Hive.openBox<String>('factoryState');
      addTearDown(() async {
        await Hive.close();
      });
      expect(reopened.get('token'), 'factory-token');
    });
  });

  group('negative controls', () {
    test('a possible legacy quarantine is never deleted', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');
      final legacy = File(
        p.join(root, '$databaseFileName.reset-2026-01-01T00-00-00'),
      );
      await legacy.writeAsString('possible legacy quarantine bytes');

      final outcome = await runResetCandidate(
        root: root,
        databaseFileName: databaseFileName,
        legacyGuard: 'legacy_quarantine',
      );

      expect(
        await legacy.exists(),
        isTrue,
        reason:
            'NEGATIVE_CONTROL_FAILED:legacy_quarantine: a basename prefix was '
            'treated as authority to delete a possible legacy quarantine '
            '(isClean=${outcome.isClean})',
      );
      expect(
        await legacy.readAsString(),
        'possible legacy quarantine bytes',
        reason:
            'NEGATIVE_CONTROL_FAILED:legacy_quarantine: the possible legacy '
            'quarantine was rewritten',
      );
      expect(
        await File(path).exists(),
        isTrue,
        reason:
            'NEGATIVE_CONTROL_FAILED:legacy_quarantine: the live database was '
            'removed while a possible legacy quarantine was unresolved',
      );
      expect(
        await File(path).readAsString(),
        'factory database',
        reason:
            'NEGATIVE_CONTROL_FAILED:legacy_quarantine: the live database was '
            'rewritten while a possible legacy quarantine was unresolved',
      );
      expect(
        outcome.isClean,
        isFalse,
        reason:
            'NEGATIVE_CONTROL_FAILED:legacy_quarantine: a possible legacy '
            'quarantine was reported resolved',
      );
      if (!outcome.guarded) {
        expect(
          outcome.report!.failures,
          contains(DatabaseOwnerResetFailure.legacyQuarantinePresent),
        );
        expect(outcome.report!.removedPaths, isEmpty);
        expect(outcome.report!.reclaimedPaths, isEmpty);
      }
    });

    test('the guarded candidate still resets an ordinary owned root', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');
      await File('$path-wal').writeAsString('factory wal');

      final outcome = await runResetCandidate(
        root: root,
        databaseFileName: databaseFileName,
        legacyGuard: 'legacy_quarantine',
      );

      expect(outcome.isClean, isTrue);
      expect(await listNames(root), isEmpty);
      if (!outcome.guarded) {
        expect(outcome.report!.status, DatabaseOwnerResetStatus.reset);
        expect(
          outcome.report!.removedPaths,
          unorderedEquals([path, '$path-wal']),
        );
      }
    });

    test('a linked root is not an ownership boundary', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');
      final link = Link(p.join(temp.path, 'linked-root'));
      await link.create(root);

      final outcome = await runResetCandidate(
        root: link.path,
        databaseFileName: databaseFileName,
        legacyGuard: 'root_link',
      );

      expect(
        await File(path).exists(),
        isTrue,
        reason:
            'NEGATIVE_CONTROL_FAILED:root_link: a symlinked root was treated '
            'as an ownership boundary and the database behind it was removed '
            '(isClean=${outcome.isClean})',
      );
      expect(
        await File(path).readAsString(),
        'factory database',
        reason:
            'NEGATIVE_CONTROL_FAILED:root_link: the database behind the '
            'linked root was rewritten',
      );
      expect(
        outcome.isClean,
        isFalse,
        reason:
            'NEGATIVE_CONTROL_FAILED:root_link: a reset below a symlinked '
            'root was reported clean',
      );
      if (!outcome.guarded) {
        expect(outcome.report!.status, DatabaseOwnerResetStatus.refused);
        expect(
          outcome.report!.failures,
          contains(DatabaseOwnerResetFailure.rootIsLink),
        );
      }
    });

    test('the guarded candidate still resets a real directory root', () async {
      final temp = await createTempDir();
      final root = await createRoot(temp);
      final path = databasePathIn(root);
      await File(path).writeAsString('factory database');

      final outcome = await runResetCandidate(
        root: root,
        databaseFileName: databaseFileName,
        legacyGuard: 'root_link',
      );

      expect(outcome.isClean, isTrue);
      expect(await listNames(root), isEmpty);
      if (!outcome.guarded) {
        expect(outcome.report!.status, DatabaseOwnerResetStatus.reset);
        expect(outcome.report!.removedPaths, [path]);
      }
    });

    test('a missing root is not a clean result', () async {
      final temp = await createTempDir();
      final missing = p.join(temp.path, 'absent-root');

      final outcome = await runResetCandidate(
        root: missing,
        databaseFileName: databaseFileName,
        legacyGuard: 'absent_root',
      );

      expect(
        outcome.isClean,
        isFalse,
        reason:
            'NEGATIVE_CONTROL_FAILED:absent_root: a root that was never '
            'listed was reported clean',
      );
      expect(await Directory(missing).exists(), isFalse);
      if (!outcome.guarded) {
        expect(outcome.report!.status, DatabaseOwnerResetStatus.refused);
        expect(
          outcome.report!.failures,
          contains(DatabaseOwnerResetFailure.rootMissing),
        );
      }
    });

    test(
      'the guarded candidate still reports a known existing root clean',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);

        final outcome = await runResetCandidate(
          root: root,
          databaseFileName: databaseFileName,
          legacyGuard: 'absent_root',
        );

        expect(outcome.isClean, isTrue);
        expect(await Directory(root).exists(), isTrue);
        expect(await listNames(root), isEmpty);
        if (!outcome.guarded) {
          expect(outcome.report!.status, DatabaseOwnerResetStatus.alreadyClean);
        }
      },
    );

    test('a parent-component root spelling is not an ownership boundary', () {
      const marker = 'NEGATIVE_CONTROL_FAILED:root_traversal';
      final guarded =
          Platform.environment[probeGuardVariable] == 'root_traversal';
      final ({String? spelling, DatabaseOwnerResetFailure? failure}) boundary;
      if (guarded) {
        boundary = (
          spelling: null,
          failure: DatabaseOwnerResetFailure.rootMissing,
        );
      } else {
        boundary = DatabaseReset.validatedRootBoundary(
          r'C:..',
          style: p.Style.windows,
        );
      }

      expect(
        boundary.failure,
        DatabaseOwnerResetFailure.rootTraversalComponent,
        reason:
            '$marker: a raw parent component in the root spelling was '
            'classified as ${boundary.failure} instead of a refused traversal '
            'boundary',
      );
      expect(
        boundary.spelling,
        isNull,
        reason: '$marker: the traversal spelling produced a boundary',
      );
    });

    test('an ordinary spelling is accepted by the host style parser', () {
      const marker = 'NEGATIVE_CONTROL_FAILED:root_traversal';
      final boundary = DatabaseReset.validatedRootBoundary('appdata/');

      expect(
        boundary.failure,
        isNull,
        reason: '$marker: an ordinary spelling was refused',
      );
      expect(
        boundary.spelling,
        'appdata',
        reason: '$marker: an ordinary spelling was rewritten',
      );
    });

    test(
      'an ordinary boundary is accepted beside a refused spelling',
      () async {
        final temp = await createTempDir();
        final root = await createRoot(temp);
        final path = databasePathIn(root);
        await File(path).writeAsString('factory database');
        await File('$path-wal').writeAsString('factory wal');

        final report = await DatabaseReset.resetOwnedDatabase(
          root: root,
          databaseFileName: databaseFileName,
        );

        expect(report.status, DatabaseOwnerResetStatus.reset);
        expect(report.failures, isEmpty);
        expect(await listNames(root), isEmpty);
      },
    );
  });
}
