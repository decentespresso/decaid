import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/main.dart' as app;
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/database/shot_export_encoder.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/export/deflated_segment.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/shot_export_section.dart';

import '../data_export/streaming_test_helpers.dart';

class _TurnRecordingSink implements JsonSink {
  _TurnRecordingSink(this._turn);

  final int Function() _turn;
  final List<int> shotTurns = [];

  @override
  void writeRaw(String fragment) {}

  @override
  void writeDeflated(DeflatedSegment segment) {
    if (segment.uncompressedLength > 1) shotTurns.add(_turn());
  }
}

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
    persistence.dispose();
    await db.close();
  });

  Future<List<domain.ShotRecord>> storeShots(
    int count,
    int snapshots, {
    String prefix = 'shot',
  }) async {
    final start = DateTime.utc(2026, 9, 1, 10);
    final shots = [
      for (var i = 0; i < count; i++)
        domain.ShotRecord(
          id: '$prefix-$i',
          timestamp: start.add(Duration(minutes: i)),
          workflow: WorkflowController().currentWorkflow,
          measurements: [
            for (var s = 0; s < snapshots; s++)
              ShotSnapshot(
                machine: MachineSnapshot(
                  timestamp: start.add(Duration(minutes: i, milliseconds: s)),
                  state: const MachineStateSnapshot(
                    state: MachineState.espresso,
                    substate: MachineSubstate.pouring,
                  ),
                  flow: 2,
                  pressure: 9,
                  targetFlow: 2,
                  targetPressure: 9,
                  mixTemperature: 93,
                  groupTemperature: 93,
                  targetMixTemperature: 93,
                  targetGroupTemperature: 93,
                  profileFrame: 1,
                  steamTemperature: 140,
                ),
                volume: s / 10,
              ),
          ],
        ),
    ];
    for (final shot in shots) {
      await storage.storeShot(shot);
    }
    return shots;
  }

  test('the event loop keeps running while a page is encoded', () async {
    final shots = await storeShots(10, 750);
    var turns = 0;
    var encoding = true;
    Future<void> countTurns() async {
      while (encoding) {
        await Future<void>.delayed(Duration.zero);
        turns++;
      }
    }

    final counting = countTurns();
    final page = await encodeShotRows(await app.pageShotsForExport(db, 10));
    encoding = false;
    await counting;

    expect(turns, greaterThan(20));
    expect(
      [for (final shot in page) jsonDecode(utf8.decode(inflateSegment(shot)))],
      [
        for (final shot in shots.reversed)
          jsonDecode(jsonEncode((await storage.getShot(shot.id))!.toJson())),
      ],
    );
  });

  test('pages encoded in parallel are written in order', () async {
    for (final snapshots in [400, 1]) {
      await storeShots(4, snapshots, prefix: '$snapshots');
    }
    final expected = [
      for (final row in await app.pageShotsForExport(db, 100)) row.id,
    ];
    final section = ShotExportSection(
      controller: persistence,
      pageShots: (limit, {afterTimestamp, afterCreatedAt, afterId}) =>
          app.pageShotsForExport(
            db,
            limit,
            afterTimestamp: afterTimestamp,
            afterCreatedAt: afterCreatedAt,
            afterId: afterId,
          ),
      pageSize: 1,
    );
    final sink = CapturingJsonSink();

    await section.exportJson(sink);

    expect(expected, hasLength(8));
    expect((jsonDecode(sink.json) as List).map((s) => s['id']), expected);
  });

  test('a failed page read ends the export with that error', () async {
    await storeShots(4, 1);
    var reads = 0;
    final section = ShotExportSection(
      controller: persistence,
      pageShots: (limit, {afterTimestamp, afterCreatedAt, afterId}) {
        if (++reads == 2) throw StateError('read failed');
        return app.pageShotsForExport(db, limit);
      },
      pageSize: 2,
    );

    await expectLater(
      section.exportJson(CapturingJsonSink()),
      throwsA(isA<StateError>()),
    );
    expect(reads, 2);
  });

  test('each shot is written in its own event loop turn', () async {
    await storeShots(5, 1);
    var turn = 0;
    final timer = Timer.periodic(Duration.zero, (_) => turn++);
    addTearDown(timer.cancel);
    final section = ShotExportSection(
      controller: persistence,
      pageShots: (limit, {afterTimestamp, afterCreatedAt, afterId}) =>
          app.pageShotsForExport(
            db,
            limit,
            afterTimestamp: afterTimestamp,
            afterCreatedAt: afterCreatedAt,
            afterId: afterId,
          ),
    );
    final sink = _TurnRecordingSink(() => turn);

    await section.exportJson(sink);

    expect(sink.shotTurns, hasLength(5));
    expect(sink.shotTurns.toSet(), hasLength(5));
  });
}
