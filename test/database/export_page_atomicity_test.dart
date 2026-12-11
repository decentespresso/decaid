import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/main.dart' as app;
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/steam_record.dart' as domain_steam;
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/database/mappers/steam_mapper.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/webserver/data_export/shot_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/steam_export_section.dart';

import '../data_export/streaming_test_helpers.dart';

/// A page read picks its ids and then reads those rows. If a delete lands
/// between the two, the page comes back short (or empty) although later
/// records exist, and export reads a short page as the end of the data. These
/// tests delete records while the first page is being read and check that
/// every record that survives is still exported.
///
/// The interleaving is deterministic: Drift runs statements in the order they
/// are issued, and each delete is issued after the page's first read is, but
/// before its second read could be.
void main() {
  late AppDatabase db;
  late DriftStorageService storage;
  late PersistenceController persistence;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    storage = DriftStorageService(db);
    persistence = PersistenceController(storageService: storage);
  });

  tearDown(() async {
    await db.close();
  });

  final workflow = WorkflowController().currentWorkflow;
  // a (oldest) .. e (newest), one minute apart.
  const ids = ['a', 'b', 'c', 'd', 'e'];
  DateTime at(String id) => DateTime.utc(2026, 9, 1, 10, ids.indexOf(id));

  test('shot export keeps every surviving shot when the first page\'s '
      'shots are deleted mid-read', () async {
    for (final id in ids) {
      await storage.storeShot(
        domain.ShotRecord(
          id: id,
          timestamp: at(id),
          measurements: const [],
          workflow: workflow,
        ),
      );
    }

    var first = true;
    final section = ShotExportSection(
      controller: persistence,
      pageShots: (limit, {afterTimestamp, afterCreatedAt, afterId}) {
        final page = app.pageShotsForExport(
          db,
          limit,
          afterTimestamp: afterTimestamp,
          afterCreatedAt: afterCreatedAt,
          afterId: afterId,
        );
        if (first) {
          first = false;
          // Shots export newest first, so the first page is e and d. Deleting
          // both used to return an empty page, which ended the export.
          storage.deleteShot('e');
          storage.deleteShot('d');
        }
        return page;
      },
      pageSize: 2,
    );
    final sink = CapturingJsonSink();
    await section.exportJson(sink);

    final exported = (jsonDecode(sink.json) as List).map((s) => s['id']);
    expect(exported, containsAllInOrder(['c', 'b', 'a']));
    expect(await storage.getShotIds(), unorderedEquals(['a', 'b', 'c']));
  });

  test('steam export keeps every surviving record when one on the first '
      'page is deleted mid-read', () async {
    for (final id in ids) {
      await storage.storeSteam(
        domain_steam.SteamRecord(
          id: id,
          timestamp: at(id),
          measurements: const [],
          workflow: workflow,
        ),
      );
    }

    var first = true;
    final section = SteamExportSection(
      controller: persistence,
      pageSteams: (limit, {afterTimestamp, afterCreatedAt, afterId}) {
        final page = db.steamDao
            .getSteamsForExport(
              limit: limit,
              cursorTimestamp: afterTimestamp,
              cursorId: afterId,
            )
            .then((rows) => rows.map(SteamMapper.fromRow).toList());
        if (first) {
          first = false;
          // Steam exports oldest first, so the first page is a and b.
          // Deleting a used to return [b], a short page that ended the export.
          storage.deleteSteam('a');
        }
        return page;
      },
      pageSize: 2,
    );
    final sink = CapturingJsonSink();
    await section.exportJson(sink);

    final exported = (jsonDecode(sink.json) as List).map((s) => s['id']);
    expect(exported, containsAllInOrder(['b', 'c', 'd', 'e']));
  });

  test('latest shot and steam are read in one statement', () async {
    for (final id in ids) {
      await storage.storeShot(
        domain.ShotRecord(
          id: id,
          timestamp: at(id),
          measurements: const [],
          workflow: workflow,
        ),
      );
      await storage.storeSteam(
        domain_steam.SteamRecord(
          id: id,
          timestamp: at(id),
          measurements: const [],
          workflow: workflow,
        ),
      );
    }
    final shot = db.shotDao.getLatestShot();
    final steam = db.steamDao.getLatestSteam();
    // Issued after the reads: the newest records must still come back whole.
    storage.deleteShot('e');
    storage.deleteSteam('e');
    expect((await shot)?.id, 'e');
    expect((await steam)?.id, 'e');
    expect((await db.shotDao.getLatestShot())?.id, 'd');
    expect((await db.steamDao.getLatestSteam())?.id, 'd');
  });
}
