import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/steam_record.dart' as domain;
import 'package:reaprime/src/models/data/steam_snapshot.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/shot_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/steam_export_section.dart';
import 'package:reaprime/src/services/webserver/steams_handler.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../data_export/streaming_test_helpers.dart';

const _substatesReadableByV096Beta2 = {
  'idle',
  'preparingForShot',
  'preinfusion',
  'pouring',
  'pouringDone',
  'cleaningStart',
  'cleaningGroup',
  'cleanSoaking',
  'cleaningSteam',
  'pausedSteam',
  'puffing',
  'refillStopped',
  'errorNaN',
  'errorInf',
  'errorGeneric',
  'errorAcc',
  'errorTSensor',
  'errorPSensor',
  'errorWLevel',
  'errorDip',
  'errorAssertion',
  'errorUnsafe',
  'errorInvalidParam',
  'errorFlash',
  'errorOOM',
  'errorDeadline',
  'errorHiCurrent',
  'errorLoCurrent',
  'errorBootFill',
  'errorNoAC',
  'pumpPurgeNeeded',
  'purgeCheck',
  'purgeOpen',
  'purgeFill',
  'purgeFast',
  'purgeBottom',
  'purgeRetractM1',
  'purgeWalkM1',
  'purgeSeatM1',
  'purgeRetractM2',
  'purgeWalkM2',
  'purgeSeatM2',
  'purgeRetractSlow',
  'purgeFlush',
  'purgeDone',
  'purgeUnknown',
};

const _unknownSubstate = 'errorFromANewerDecaid';

MachineSnapshot _terminal(MachineSubstate substate) => MachineSnapshot(
  timestamp: DateTime.utc(2026, 12, 30, 12),
  state: MachineStateSnapshot(state: MachineState.idle, substate: substate),
  flow: 0,
  pressure: 0,
  targetFlow: 0,
  targetPressure: 0,
  mixTemperature: 90,
  groupTemperature: 90,
  targetMixTemperature: 93,
  targetGroupTemperature: 93,
  profileFrame: 0,
  steamTemperature: 140,
);

domain.SteamRecord _steam(String id, MachineSubstate substate) =>
    domain.SteamRecord(
      id: id,
      timestamp: DateTime.utc(2026, 12, 30, 12),
      measurements: [SteamSnapshot(machine: _terminal(substate))],
      workflow: WorkflowController().currentWorkflow,
    );

domain.ShotRecord _shot(String id, MachineSubstate substate) =>
    domain.ShotRecord(
      id: id,
      timestamp: DateTime.utc(2026, 12, 30, 12),
      measurements: [ShotSnapshot(machine: _terminal(substate))],
      workflow: WorkflowController().currentWorkflow,
    );

Object? _substateIn(Object? measurements) =>
    (measurements as List).single['machine']['state']['substate'];

Map<String, dynamic> _withUnknownSubstate(Map<String, dynamic> record) {
  final json = jsonDecode(jsonEncode(record)) as Map<String, dynamic>;
  json['measurements'].single['machine']['state']['substate'] =
      _unknownSubstate;
  return json;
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

  for (final substate in MachineSubstate.values) {
    test('${substate.name} is recorded under a name v0.9.6-beta.2 reads', () {
      expect(
        _substatesReadableByV096Beta2,
        contains(_substateIn(_steam('s', substate).toJson()['measurements'])),
      );
      expect(
        _substatesReadableByV096Beta2,
        contains(_substateIn(_shot('s', substate).toJson()['measurements'])),
      );
    });
  }

  test('live snapshots keep the front switch substate', () {
    expect(_terminal(MachineSubstate.errorFrontSwitchOff).toJson()['state'], {
      'state': 'idle',
      'substate': 'errorFrontSwitchOff',
    });
  });

  test('stored shots and steams keep the previous format', () async {
    await persistence.persistSteam(
      _steam('steam', MachineSubstate.errorFrontSwitchOff),
    );
    await storage.storeShot(_shot('shot', MachineSubstate.errorFrontSwitchOff));

    final steam = await db.select(db.steamRecords).getSingle();
    final shot = await db.select(db.shotRecords).getSingle();
    expect(_substateIn(jsonDecode(steam.measurementsJson)), 'idle');
    expect(_substateIn(jsonDecode(shot.measurementsJson)), 'idle');
  });

  test('an unknown stored substate does not break the listings', () async {
    await storage.storeSteam(_steam('good', MachineSubstate.idle));
    await storage.storeSteam(_steam('newer', MachineSubstate.idle));
    await storage.storeShot(_shot('newer', MachineSubstate.idle));
    for (final table in ['steam_records', 'shot_records']) {
      await db.customStatement(
        "UPDATE $table SET measurements_json = replace(measurements_json, "
        "'\"substate\":\"idle\"', '\"substate\":\"$_unknownSubstate\"') "
        "WHERE id = 'newer'",
      );
    }
    final stored = await db.steamDao.getSteamById('newer');
    expect(stored!.measurementsJson, contains(_unknownSubstate));

    final app = Router().plus;
    SteamsHandler(controller: persistence).addRoutes(app);
    final response = await app.call(
      Request('GET', Uri.parse('http://localhost/api/v1/steams')),
    );

    expect(response.statusCode, 200);
    expect([
      for (final item in jsonDecode(await response.readAsString())) item['id'],
    ], unorderedEquals(['good', 'newer']));
    expect((await storage.getAllShots()).single.id, 'newer');
  });

  test('a backup with an unknown substate imports without errors', () async {
    final steams = SteamExportSection(
      controller: persistence,
      pageSteams: (_, {afterTimestamp, afterCreatedAt, afterId}) async =>
          const [],
    );
    final shots = ShotExportSection(
      controller: persistence,
      pageShots: (_, {afterTimestamp, afterCreatedAt, afterId}) async =>
          const [],
    );

    final steamResult = await importSectionJson(
      steams,
      jsonEncode([
        _withUnknownSubstate(_steam('steam', MachineSubstate.idle).toJson()),
      ]),
      ConflictStrategy.skip,
    );
    final shotResult = await importSectionJson(
      shots,
      jsonEncode([
        _withUnknownSubstate(_shot('shot', MachineSubstate.idle).toJson()),
      ]),
      ConflictStrategy.skip,
    );

    for (final result in [steamResult, shotResult]) {
      expect(result.imported, 1);
      expect(result.errors, isEmpty);
    }
    expect(
      (await storage.getSteam('steam'))!
          .measurements
          .single
          .machine
          .state
          .substate,
      MachineSubstate.idle,
    );
  });

  test(
    'export and overwrite import rewrites records in the old format',
    () async {
      await storage.storeSteam(_steam('steam', MachineSubstate.idle));
      await storage.storeShot(_shot('shot', MachineSubstate.idle));
      for (final table in ['steam_records', 'shot_records']) {
        await db.customStatement(
          "UPDATE $table SET measurements_json = replace(measurements_json, "
          "'\"substate\":\"idle\"', '\"substate\":\"errorFrontSwitchOff\"')",
        );
      }
      final steams = CapturingJsonSink();
      final shots = CapturingJsonSink();
      final steamSection = SteamExportSection(
        controller: persistence,
        pageSteams: (_, {afterTimestamp, afterCreatedAt, afterId}) async =>
            afterId == null ? await storage.getAllSteams() : const [],
      );
      final shotSection = ShotExportSection(
        controller: persistence,
        pageShots: (_, {afterTimestamp, afterCreatedAt, afterId}) async =>
            afterId == null ? await db.select(db.shotRecords).get() : const [],
      );
      await steamSection.exportJson(steams);
      await shotSection.exportJson(shots);

      await importSectionJson(
        steamSection,
        steams.json,
        ConflictStrategy.overwrite,
      );
      await importSectionJson(
        shotSection,
        shots.json,
        ConflictStrategy.overwrite,
      );

      final steam = await db.select(db.steamRecords).getSingle();
      final shot = await db.select(db.shotRecords).getSingle();
      expect(_substateIn(jsonDecode(steam.measurementsJson)), 'idle');
      expect(_substateIn(jsonDecode(shot.measurementsJson)), 'idle');
    },
  );
}
