import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

const _v1Schema = <String>[
  'CREATE TABLE "beans" ("id" TEXT NOT NULL, "roaster" TEXT NOT NULL, '
      '"name" TEXT NOT NULL, "species" TEXT NULL, '
      '"decaf" INTEGER NOT NULL DEFAULT 0 CHECK ("decaf" IN (0, 1)), '
      '"decaf_process" TEXT NULL, "country" TEXT NULL, "region" TEXT NULL, '
      '"producer" TEXT NULL, "variety" TEXT NULL, "altitude" TEXT NULL, '
      '"processing" TEXT NULL, "notes" TEXT NULL, '
      '"archived" INTEGER NOT NULL DEFAULT 0 CHECK ("archived" IN (0, 1)), '
      '"created_at" TEXT NOT NULL, "updated_at" TEXT NOT NULL, '
      '"extras" TEXT NULL, PRIMARY KEY ("id"))',
  'CREATE TABLE "bean_batches" ("id" TEXT NOT NULL, '
      '"bean_id" TEXT NOT NULL REFERENCES beans (id), '
      '"roast_date" TEXT NULL, "roast_level" TEXT NULL, '
      '"harvest_date" TEXT NULL, "quality_score" REAL NULL, '
      '"price" REAL NULL, "currency" TEXT NULL, "weight" REAL NULL, '
      '"weight_remaining" REAL NULL, "buy_date" TEXT NULL, '
      '"open_date" TEXT NULL, "best_before_date" TEXT NULL, '
      '"freeze_date" TEXT NULL, "unfreeze_date" TEXT NULL, '
      '"frozen" INTEGER NOT NULL DEFAULT 0 CHECK ("frozen" IN (0, 1)), '
      '"archived" INTEGER NOT NULL DEFAULT 0 CHECK ("archived" IN (0, 1)), '
      '"notes" TEXT NULL, "created_at" TEXT NOT NULL, '
      '"updated_at" TEXT NOT NULL, "extras" TEXT NULL, PRIMARY KEY ("id"))',
  'CREATE TABLE "grinders" ("id" TEXT NOT NULL, "model" TEXT NOT NULL, '
      '"burrs" TEXT NULL, "burr_size" REAL NULL, "burr_type" TEXT NULL, '
      '"notes" TEXT NULL, '
      '"archived" INTEGER NOT NULL DEFAULT 0 CHECK ("archived" IN (0, 1)), '
      '"setting_type" TEXT NOT NULL DEFAULT \'numeric\', '
      '"setting_values" TEXT NULL, "setting_small_step" REAL NULL, '
      '"setting_big_step" REAL NULL, "rpm_small_step" REAL NULL, '
      '"rpm_big_step" REAL NULL, "created_at" TEXT NOT NULL, '
      '"updated_at" TEXT NOT NULL, "extras" TEXT NULL, PRIMARY KEY ("id"))',
  'CREATE TABLE "profile_records" ("id" TEXT NOT NULL, '
      '"metadata_hash" TEXT NOT NULL, "compound_hash" TEXT NOT NULL, '
      '"parent_id" TEXT NULL, '
      '"visibility" TEXT NOT NULL DEFAULT \'visible\', '
      '"is_default" INTEGER NOT NULL DEFAULT 0 '
      'CHECK ("is_default" IN (0, 1)), '
      '"created_at" TEXT NOT NULL, "updated_at" TEXT NOT NULL, '
      '"profile_json" TEXT NOT NULL, "metadata" TEXT NULL, '
      'PRIMARY KEY ("id"))',
  'CREATE TABLE "shot_records" ("id" TEXT NOT NULL, '
      '"timestamp" TEXT NOT NULL, "profile_title" TEXT NULL, '
      '"grinder_id" TEXT NULL, "grinder_model" TEXT NULL, '
      '"grinder_setting" TEXT NULL, "bean_batch_id" TEXT NULL, '
      '"coffee_name" TEXT NULL, "coffee_roaster" TEXT NULL, '
      '"target_dose_weight" REAL NULL, "target_yield" REAL NULL, '
      '"enjoyment" REAL NULL, "espresso_notes" TEXT NULL, '
      '"workflow_json" TEXT NOT NULL, "annotations_json" TEXT NULL, '
      '"measurements_json" TEXT NOT NULL, PRIMARY KEY ("id"))',
  'CREATE TABLE "workflows" ("id" TEXT NOT NULL, '
      '"workflow_json" TEXT NOT NULL, "updated_at" TEXT NOT NULL, '
      'PRIMARY KEY ("id"))',
];

Map<String, Object?> _shotAt(
  String id, {
  required double? enjoyment,
  String timestamp = '2025-03-01T12:00:00.000Z',
}) {
  return {
    'id': id,
    'timestamp': timestamp,
    'enjoyment': enjoyment,
    'espresso_notes': 'legacy notes',
    'workflow_json': jsonEncode(WorkflowController().currentWorkflow.toJson()),
    'annotations_json': jsonEncode({
      'enjoyment': ?enjoyment,
      'espressoNotes': 'legacy notes',
    }),
    'measurements_json': '[]',
  };
}

Future<String> _createV1Database(
  Directory tempDir,
  List<Map<String, Object?>> shots,
) async {
  final file = File('${tempDir.path}/v1.db');
  final legacy = sqlite3.sqlite3.open(file.path);
  try {
    for (final statement in _v1Schema) {
      legacy.execute(statement);
    }
    legacy.execute('PRAGMA user_version = 1');
    legacy.execute(
      'INSERT INTO beans (id, roaster, name, created_at, updated_at) '
      "VALUES ('bean-1', 'Roaster', 'Name', ?, ?)",
      ['2025-01-01T00:00:00.000Z', '2025-01-01T00:00:00.000Z'],
    );
    legacy.execute(
      'INSERT INTO bean_batches (id, bean_id, created_at, updated_at) '
      "VALUES ('batch-1', 'bean-1', ?, ?)",
      ['2025-01-01T00:00:00.000Z', '2025-01-01T00:00:00.000Z'],
    );
    legacy.execute(
      'INSERT INTO grinders (id, model, created_at, updated_at) '
      "VALUES ('grinder-1', 'Model', ?, ?)",
      ['2025-01-01T00:00:00.000Z', '2025-01-01T00:00:00.000Z'],
    );
    legacy.execute(
      'INSERT INTO workflows (id, workflow_json, updated_at) VALUES (?, ?, ?)',
      [
        'current',
        jsonEncode(WorkflowController().currentWorkflow.toJson()),
        '2025-01-01T00:00:00.000Z',
      ],
    );
    legacy.execute(
      'INSERT INTO profile_records (id, metadata_hash, compound_hash, '
      'created_at, updated_at, profile_json) VALUES (?, ?, ?, ?, ?, ?)',
      [
        'profile-1',
        'metadata-hash',
        'compound-hash',
        '2025-01-01T00:00:00.000Z',
        '2025-01-01T00:00:00.000Z',
        '{}',
      ],
    );
    for (final shot in shots) {
      final columns = shot.keys.toList();
      legacy.execute(
        'INSERT INTO shot_records (${columns.join(', ')}) '
        'VALUES (${List.filled(columns.length, '?').join(', ')})',
        [for (final column in columns) shot[column]],
      );
    }
  } finally {
    legacy.close();
  }
  return file.path;
}

Map<String, Object?> _schemaSnapshot(String dbPath) {
  final raw = sqlite3.sqlite3.open(dbPath);
  try {
    final tables = raw
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .map((row) => row['name'] as String)
        .toList();
    final tableColumns = <String, Object?>{};
    for (final table in tables) {
      final columns = raw
          .select('PRAGMA table_info($table)')
          .map(
            (row) => <String, Object?>{
              'name': row['name'],
              'type': (row['type'] as String).toUpperCase(),
              'notnull': row['notnull'],
              'default': row['dflt_value'],
              'pk': row['pk'],
            },
          )
          .toList();
      columns.sort(
        (a, b) => (a['name'] as String).compareTo(b['name'] as String),
      );
      tableColumns[table] = columns;
    }
    final indexes = raw
        .select(
          "SELECT name, tbl_name, sql FROM sqlite_master WHERE type = 'index' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .map(
          (row) => <String, Object?>{
            'name': row['name'],
            'table': row['tbl_name'],
            'sql': row['sql'],
          },
        )
        .toList();
    return {'tables': tables, 'columns': tableColumns, 'indexes': indexes};
  } finally {
    raw.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('reaprime_v1_migration');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('v1 database upgrades directly to current schema with steam index and '
      'table', () async {
    final path = await _createV1Database(tempDir, [
      _shotAt('de1app-1500', enjoyment: 85),
      _shotAt(
        'native-1',
        enjoyment: 8.5,
        timestamp: '2025-03-02T12:00:00.000Z',
      ),
    ]);

    final db = AppDatabase(NativeDatabase(File(path)));
    try {
      await db.initialize();
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.data['user_version'], 6);
    } finally {
      await db.close();
    }

    final referencePath = '${tempDir.path}/reference.db';
    final reference = AppDatabase(NativeDatabase(File(referencePath)));
    try {
      await reference.initialize();
    } finally {
      await reference.close();
    }

    final migrated = _schemaSnapshot(path);
    final expected = _schemaSnapshot(referencePath);
    expect(migrated['tables'], expected['tables']);
    expect(migrated['columns'], expected['columns']);
    expect(migrated['indexes'], expected['indexes']);

    final raw = sqlite3.sqlite3.open(path);
    try {
      final steamColumns = raw
          .select('PRAGMA table_info(steam_records)')
          .map((row) => row['name'])
          .toList();
      expect(steamColumns, [
        'id',
        'timestamp',
        'workflow_json',
        'annotations_json',
        'measurements_json',
      ]);

      final indexes = raw
          .select(
            "SELECT name, tbl_name, sql FROM sqlite_master "
            "WHERE type = 'index' AND name LIKE 'idx_%' ORDER BY name",
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      expect(indexes, hasLength(2));
      expect(indexes[0]['name'], 'idx_shot_records_timestamp');
      expect(indexes[0]['tbl_name'], 'shot_records');
      expect(indexes[0]['sql'], contains('timestamp DESC'));
      expect(indexes[1]['name'], 'idx_steam_records_timestamp');
      expect(indexes[1]['tbl_name'], 'steam_records');
      expect(indexes[1]['sql'], contains('timestamp DESC'));

      final shotColumns = raw
          .select('PRAGMA table_info(shot_records)')
          .map((row) => row['name'])
          .toSet();
      expect(
        shotColumns,
        containsAll(['stop_reason', 'created_at', 'updated_at']),
      );

      final shots = raw.select(
        'SELECT id, enjoyment, annotations_json, created_at, updated_at, '
        'stop_reason FROM shot_records ORDER BY id',
      );
      expect(shots, hasLength(2));
      expect(shots[0]['id'], 'de1app-1500');
      expect(shots[0]['enjoyment'], 8.5);
      expect(
        (jsonDecode(shots[0]['annotations_json'] as String)
            as Map)['enjoyment'],
        8.5,
      );
      expect(shots[0]['created_at'], '2025-03-01T12:00:00.000Z');
      expect(shots[0]['updated_at'], '2025-03-01T12:00:00.000Z');
      expect(shots[0]['stop_reason'], isNull);
      expect(shots[1]['id'], 'native-1');
      expect(shots[1]['enjoyment'], 8.5);
      expect(shots[1]['created_at'], '2025-03-02T12:00:00.000Z');
      expect(shots[1]['updated_at'], '2025-03-02T12:00:00.000Z');

      expect(raw.select('SELECT id, name FROM beans').single['name'], 'Name');
      expect(
        raw.select('SELECT id, bean_id FROM bean_batches').single['bean_id'],
        'bean-1',
      );
      expect(
        raw.select('SELECT id, model FROM grinders').single['model'],
        'Model',
      );
      expect(raw.select('SELECT id FROM workflows').single['id'], 'current');
      expect(
        raw.select('SELECT id FROM profile_records').single['id'],
        'profile-1',
      );
    } finally {
      raw.close();
    }

    final reopened = AppDatabase(NativeDatabase(File(path)));
    try {
      await reopened.initialize();
      final shot = ShotMapper.fromRow(
        (await reopened.shotDao.getShotById('de1app-1500'))!,
      );
      expect(shot.createdAt, DateTime.utc(2025, 3, 1, 12));
      expect(shot.updatedAt, DateTime.utc(2025, 3, 1, 12));
      expect(shot.stopReason, isNull);
      expect(shot.annotations?.enjoyment, 8.5);
    } finally {
      await reopened.close();
    }
  });

  test('v2 database upgrades directly to current schema', () async {
    final path = await _createV1Database(tempDir, [
      _shotAt('native-1', enjoyment: 8.5),
    ]);
    final raw = sqlite3.sqlite3.open(path);
    try {
      raw.execute(
        'CREATE INDEX idx_shot_records_timestamp '
        'ON shot_records (timestamp DESC)',
      );
      raw.execute('PRAGMA user_version = 2');
    } finally {
      raw.close();
    }

    final db = AppDatabase(NativeDatabase(File(path)));
    try {
      await db.initialize();
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.data['user_version'], 6);
    } finally {
      await db.close();
    }

    final referencePath = '${tempDir.path}/reference_v2.db';
    final reference = AppDatabase(NativeDatabase(File(referencePath)));
    try {
      await reference.initialize();
    } finally {
      await reference.close();
    }

    expect(_schemaSnapshot(path), _schemaSnapshot(referencePath));
  });
}
