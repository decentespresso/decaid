import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/steam_record.dart' as domain_steam;
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';

/// Timestamps are stored as TEXT, so one table can hold `…Z` (UTC) and
/// `…+02:00` (local) forms of nearby moments. These tests write the TEXT
/// directly, so they mean the same thing in every process time zone, and
/// check that every read returns records in true chronological order.
/// Run them under several `TZ=` values (CI runs UTC).
void main() {
  late AppDatabase db;
  late DriftStorageService storage;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    storage = DriftStorageService(db);
  });

  tearDown(() async {
    await db.close();
  });

  domain.ShotRecord shot(String id, DateTime ts) => domain.ShotRecord(
    id: id,
    timestamp: ts,
    measurements: const [],
    workflow: WorkflowController().currentWorkflow,
  );

  domain_steam.SteamRecord steam(String id, DateTime ts) =>
      domain_steam.SteamRecord(
        id: id,
        timestamp: ts,
        measurements: const [],
        workflow: WorkflowController().currentWorkflow,
      );

  /// Store shots, then overwrite each stored timestamp with the exact TEXT
  /// given, the way rows written by different paths end up on disk.
  Future<void> storeShotsAs(Map<String, String> textById) async {
    for (final e in textById.entries) {
      await storage.storeShot(shot(e.key, DateTime.parse(e.value)));
      await db.customStatement(
        'UPDATE shot_records SET timestamp = ? WHERE id = ?',
        [e.value, e.key],
      );
    }
  }

  Future<void> storeSteamsAs(Map<String, String> textById) async {
    for (final e in textById.entries) {
      await storage.storeSteam(steam(e.key, DateTime.parse(e.value)));
      await db.customStatement(
        'UPDATE steam_records SET timestamp = ? WHERE id = ?',
        [e.value, e.key],
      );
    }
  }

  /// Ids ordered newest first by the instant each TEXT names, to the
  /// millisecond (SQLite's julianday() precision; two shots never fall in the
  /// same millisecond), ties broken by id descending.
  List<String> newestFirst(Map<String, String> textById) {
    int ms(String id) => DateTime.parse(textById[id]!).millisecondsSinceEpoch;
    return textById.keys.toList()..sort((a, b) {
      final c = ms(b).compareTo(ms(a));
      return c != 0 ? c : b.compareTo(a);
    });
  }

  // A is 10:00 UTC. B is 09:30 UTC written as 11:30+02:00: earlier, but its
  // TEXT sorts after A's, which is the regression the review reproduced.
  const mixed = {
    'a': '2026-08-18T10:00:00.000Z',
    'b': '2026-08-18T11:30:00.000+02:00',
  };

  // Positive, negative and fractional offsets, and both sides of the
  // Europe/Berlin DST change on 2026-10-25 (02:30+02:00 = 00:30Z happens
  // before 02:15+01:00 = 01:15Z although its TEXT sorts later).
  const offsets = {
    'utc': '2026-10-25T01:00:00.000Z', // 01:00Z
    'la': '2026-10-24T18:20:00.000-07:00', // 01:20Z
    'kathmandu': '2026-10-25T06:50:00.000+05:45', // 01:05Z
    'marquesas': '2026-10-24T15:40:00.000-09:30', // 01:10Z
    'cest': '2026-10-25T02:30:00.000+02:00', // 00:30Z
    'cet': '2026-10-25T02:15:00.000+01:00', // 01:15Z
    // 1µs after 'utc': the same millisecond, so the id decides.
    'micro': '2026-10-25T01:00:00.000001Z',
  };

  group('shots in chronological order across TEXT forms', () {
    test('latest shot and latest metadata pick the true newest', () async {
      await storeShotsAs(mixed);
      expect((await storage.getLatestShot())!.id, 'a');
      expect((await storage.getLatestShotMeta())!.id, 'a');
    });

    test('lists, pages and the export cursor follow the instant', () async {
      await storeShotsAs(offsets);
      final expected = newestFirst(offsets);

      final all = await db.shotDao.getAllShots();
      expect(all.map((r) => r.id), expected);
      final watched = await db.shotDao.watchAllShots().first;
      expect(watched.map((r) => r.id), expected);

      final desc = await db.shotDao.getShotsPaginated(limit: 100);
      expect(desc.map((r) => r.id), expected);
      final asc = await db.shotDao.getShotsPaginated(
        limit: 100,
        ascending: true,
      );
      expect(asc.map((r) => r.id), expected.reversed);

      final paged = <String>[];
      for (var offset = 0; offset < expected.length; offset += 3) {
        final page = await db.shotDao.getShotsPaginated(
          limit: 3,
          offset: offset,
        );
        paged.addAll(page.map((r) => r.id));
      }
      expect(paged, expected);

      final exported = <String>[];
      DateTime? cursorTs;
      String? cursorId;
      while (true) {
        final page = await db.shotDao.getShotsForExport(
          limit: 2,
          cursorTimestamp: cursorTs,
          cursorId: cursorId,
        );
        if (page.isEmpty) break;
        exported.addAll(page.map((r) => r.id));
        cursorTs = page.last.timestamp;
        cursorId = page.last.id;
      }
      expect(exported, expected);
      expect((await storage.getLatestShot())!.id, expected.first);
    });

    test('equal instants in different forms come back in id order', () async {
      await storeShotsAs({
        'x': '2026-08-18T10:00:00.000Z',
        'y': '2026-08-18T12:00:00.000+02:00',
        'z': '2026-08-18T03:00:00.000-07:00',
      });
      final all = await db.shotDao.getAllShots();
      expect(all.map((r) => r.id), ['z', 'y', 'x']);
      expect((await storage.getLatestShot())!.id, 'z');
      expect((await storage.getLatestShotMeta())!.id, 'z');
    });

    test(
      'editing annotations on an older shot does not make it latest',
      () async {
        await storage.storeShot(shot('new', DateTime.utc(2026, 8, 18, 10)));
        await storage.storeShot(shot('old', DateTime.utc(2026, 8, 18, 9, 30)));

        // The REST PATCH and backup import paths: record -> JSON -> record.
        final old = (await storage.getShot('old'))!;
        final edited = domain.ShotRecord.fromJson(
          old.toJson(),
        ).copyWith(annotations: const ShotAnnotations(espressoNotes: 'edited'));
        await storage.updateShot(edited);

        final reread = (await storage.getShot('old'))!;
        expect(reread.timestamp.isAtSameMomentAs(old.timestamp), isTrue);
        expect(reread.annotations?.espressoNotes, 'edited');
        expect((await storage.getLatestShot())!.id, 'new');
        expect((await storage.getLatestShotMeta())!.id, 'new');
      },
    );

    test(
      'an offset-bearing import keeps its instant through storage',
      () async {
        final imported = domain.ShotRecord.fromJson(
          shot('imp', DateTime.utc(2026, 8, 18, 9, 30)).toJson()
            ..['timestamp'] = '2026-08-18T15:15:00.000+05:45',
        );
        await storage.storeShot(imported);
        final reread = (await storage.getShot('imp'))!;
        expect(
          reread.timestamp.isAtSameMomentAs(DateTime.utc(2026, 8, 18, 9, 30)),
          isTrue,
        );
      },
    );
  });

  group('steams in chronological order across TEXT forms', () {
    test('latest steam and latest metadata pick the true newest', () async {
      await storeSteamsAs(mixed);
      expect((await storage.getLatestSteam())!.id, 'a');
      expect((await storage.getLatestSteamMeta())!.id, 'a');
    });

    test('list and export cursor follow the instant', () async {
      await storeSteamsAs(offsets);
      final expected = newestFirst(offsets);

      final all = await db.steamDao.getAllSteams();
      expect(all.map((r) => r.id), expected);

      // Steam export walks oldest first.
      final exported = <String>[];
      DateTime? cursorTs;
      String? cursorId;
      while (true) {
        final page = await db.steamDao.getSteamsForExport(
          limit: 2,
          cursorTimestamp: cursorTs,
          cursorId: cursorId,
        );
        if (page.isEmpty) break;
        exported.addAll(page.map((r) => r.id));
        cursorTs = page.last.timestamp;
        cursorId = page.last.id;
      }
      expect(exported, expected.reversed);
      expect((await storage.getLatestSteam())!.id, expected.first);
    });
  });
}
