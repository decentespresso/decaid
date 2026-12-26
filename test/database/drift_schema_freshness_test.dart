import 'dart:convert';
import 'dart:io';

import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/database/database.dart';

import 'generated_migrations/schema.dart';

void main() {
  test('checked-in schema snapshot covers the current schemaVersion', () {
    final latestVersion = GeneratedHelper.versions.last;
    expect(
      latestVersion,
      AppDatabase.currentSchemaVersion,
      reason:
          'The latest generated schema snapshot is v$latestVersion but '
          'AppDatabase.currentSchemaVersion is '
          '${AppDatabase.currentSchemaVersion}. '
          'Run: dart run drift_dev schema dump '
          'lib/src/services/database/database.dart drift_schemas/ '
          '&& dart run drift_dev schema generate drift_schemas/ '
          'test/database/generated_migrations/',
    );
  });

  test('current table definitions match the checked-in snapshot', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final connection = await verifier.startAt(AppDatabase.currentSchemaVersion);
    final db = AppDatabase(connection);
    addTearDown(db.close);

    await expectLater(
      db.validateDatabaseSchema(
        options: const ValidationOptions(validateDropped: true),
      ),
      completes,
      reason:
          'The table definitions differ from the '
          'v${AppDatabase.currentSchemaVersion} snapshot. Bump '
          'AppDatabase.currentSchemaVersion, add a migration and follow the '
          'schema snapshot workflow in doc/AI_STORAGE_NOTES.md.',
    );
  });

  test('drift_schema_v${AppDatabase.currentSchemaVersion}.json is checked in', () {
    final schemaFile = File(
      'drift_schemas/drift_schema_v${AppDatabase.currentSchemaVersion}.json',
    );
    expect(
      schemaFile.existsSync(),
      isTrue,
      reason:
          'Missing drift_schemas/drift_schema_v${AppDatabase.currentSchemaVersion}.json. '
          'Run: dart run drift_dev schema dump '
          'lib/src/services/database/database.dart drift_schemas/',
    );
  });

  test('generated schema helper has an entry for every schema version', () {
    for (var v = 1; v <= AppDatabase.currentSchemaVersion; v++) {
      expect(
        GeneratedHelper.versions,
        contains(v),
        reason:
            'GeneratedHelper is missing version $v. '
            'Ensure drift_schemas/drift_schema_v$v.json exists and re-run: '
            'dart run drift_dev schema generate drift_schemas/ '
            'test/database/generated_migrations/',
      );
    }
  });

  test('checked-in snapshot entity count matches current schema', () {
    final schemaFile = File(
      'drift_schemas/drift_schema_v${AppDatabase.currentSchemaVersion}.json',
    );
    if (!schemaFile.existsSync()) {
      fail('Schema file missing; see the snapshot freshness test above');
    }
    final schema =
        jsonDecode(schemaFile.readAsStringSync()) as Map<String, dynamic>;
    final entities = schema['entities'] as List;
    final fixedSql = schema['fixed_sql'] as List;
    final tableNames = entities
        .where((e) => (e as Map)['type'] == 'table')
        .map((e) => (e as Map)['data']['name'] as String)
        .toSet();
    final sqlNames = fixedSql.map((e) => (e as Map)['name'] as String).toSet();

    expect(
      tableNames,
      sqlNames,
      reason:
          'Entity list and fixed_sql list diverge in the checked-in '
          'snapshot. Re-dump: dart run drift_dev schema dump '
          'lib/src/services/database/database.dart drift_schemas/',
    );
  });
}
