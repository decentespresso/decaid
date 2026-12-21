import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/steam_record.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/database/database.dart'
    show AppDatabase, ShotRecordsCompanion;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/services/webserver/shots_handler.dart';
import 'package:shelf_plus/shelf_plus.dart';

const String _pathMode = String.fromEnvironment(
  'SHOT_SUMMARY_PAGINATION_LEGACY_PATH',
  defaultValue: '',
);
const bool _useLegacySummaryPath = _pathMode == '1';
const String _counterexampleMarker = 'SHOT_SUMMARY_PAGINATION_COUNTEREXAMPLE';
const String _rawMetadataCounterexampleMarker =
    'SHOT_SUMMARY_RAW_METADATA_COUNTEREXAMPLE: raw-invalid metadata must fail the summary page like the full-row path';

class _LegacySummaryPathStorage implements StorageService {
  final StorageService _delegate;

  _LegacySummaryPathStorage(this._delegate);

  @override
  Future<void> storeShot(ShotRecord record) => _delegate.storeShot(record);

  @override
  Future<void> updateShot(ShotRecord record) => _delegate.updateShot(record);

  @override
  Future<void> deleteShot(String id) => _delegate.deleteShot(id);

  @override
  Future<List<String>> getShotIds() => _delegate.getShotIds();

  @override
  Future<List<ShotRecord>> getAllShots() => _delegate.getAllShots();

  @override
  Future<ShotRecord?> getShot(String id) => _delegate.getShot(id);

  @override
  Future<void> storeCurrentWorkflow(Workflow workflow) =>
      _delegate.storeCurrentWorkflow(workflow);

  @override
  Future<Workflow?> loadCurrentWorkflow() => _delegate.loadCurrentWorkflow();

  @override
  Future<List<ShotRecord>> getShotsPaginated({
    int limit = 20,
    int offset = 0,
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
    bool ascending = false,
  }) => _delegate.getShotsPaginated(
    limit: limit,
    offset: offset,
    grinderId: grinderId,
    grinderModel: grinderModel,
    beanBatchId: beanBatchId,
    beanBatchIds: beanBatchIds,
    coffeeName: coffeeName,
    coffeeRoaster: coffeeRoaster,
    profileTitle: profileTitle,
    search: search,
    minEnjoyment: minEnjoyment,
    ascending: ascending,
  );

  @override
  Future<int> countShots({
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
  }) => _delegate.countShots(
    grinderId: grinderId,
    grinderModel: grinderModel,
    beanBatchId: beanBatchId,
    beanBatchIds: beanBatchIds,
    coffeeName: coffeeName,
    coffeeRoaster: coffeeRoaster,
    profileTitle: profileTitle,
    search: search,
    minEnjoyment: minEnjoyment,
  );

  @override
  Future<ShotRecord?> getLatestShot() => _delegate.getLatestShot();

  @override
  Future<ShotRecord?> getLatestShotMeta() => _delegate.getLatestShotMeta();

  @override
  Future<void> storeSteam(SteamRecord record) => _delegate.storeSteam(record);

  @override
  Future<void> updateSteam(SteamRecord record) => _delegate.updateSteam(record);

  @override
  Future<void> deleteSteam(String id) => _delegate.deleteSteam(id);

  @override
  Future<List<String>> getSteamIds() => _delegate.getSteamIds();

  @override
  Future<List<SteamRecord>> getAllSteams() => _delegate.getAllSteams();

  @override
  Future<SteamRecord?> getSteam(String id) => _delegate.getSteam(id);

  @override
  Future<SteamRecord?> getLatestSteam() => _delegate.getLatestSteam();

  @override
  Future<SteamRecord?> getLatestSteamMeta() => _delegate.getLatestSteamMeta();
}

Workflow _workflow({
  required String id,
  String title = 'Fixture profile',
  bool imported = false,
  WorkflowContext? context,
}) {
  final base = WorkflowController().currentWorkflow;
  return base.copyWith(
    id: id,
    name: 'Fixture $id',
    description: 'Fixture workflow $id',
    context: context,
    profile: imported
        ? Profile(
            version: '2',
            title: title,
            notes: '',
            author: '',
            beverageType: BeverageType.espresso,
            steps: const [],
            targetVolumeCountStart: 0,
            tankTemperature: 0,
          )
        : base.profile.copyWith(title: title),
  );
}

ShotSnapshot _snapshot(DateTime timestamp, double weight) {
  final iso = timestamp.toIso8601String();
  return ShotSnapshot.fromJson({
    'machine': {
      'timestamp': iso,
      'state': {'state': 'espresso', 'substate': 'pouring'},
      'flow': 1.4,
      'pressure': 9.1,
      'targetFlow': 1.5,
      'targetPressure': 9.0,
      'mixTemperature': 88.5,
      'groupTemperature': 92.0,
      'targetMixTemperature': 88.0,
      'targetGroupTemperature': 92.0,
      'profileFrame': 3,
      'steamTemperature': 0,
    },
    'scale': {
      'timestamp': iso,
      'weight': weight,
      'weightFlow': 0.7,
      'battery': 88,
      'timerValue': 1500,
    },
    'volume': 12.5,
  });
}

Future<void> _storeFixtureShot(
  AppDatabase db,
  DriftStorageService storage,
  ShotRecord record, {
  required String timestamp,
  String? createdAt,
  String? updatedAt,
}) async {
  await storage.storeShot(record);
  await db.customStatement(
    'UPDATE shot_records SET timestamp = ?, created_at = ?, updated_at = ? '
    'WHERE id = ?',
    [timestamp, createdAt, updatedAt, record.id],
  );
}

Future<void> _seedRepresentativeHistory(
  AppDatabase db,
  DriftStorageService storage,
) async {
  final t0 = DateTime.utc(2026, 8, 18, 10);
  final old = DateTime.utc(2026, 8, 18, 9, 30);
  await _storeFixtureShot(
    db,
    storage,
    ShotRecord(
      id: 'shot-old',
      timestamp: old,
      measurements: [_snapshot(old.add(const Duration(milliseconds: 250)), 18)],
      workflow: _workflow(
        id: 'wf-old',
        imported: true,
        title: '',
        context: const WorkflowContext(
          grinderModel: 'Legacy grinder',
          coffeeName: 'Old coffee',
          coffeeRoaster: 'Old roaster',
          beanBatchId: 'batch-old',
        ),
      ),
    ),
    timestamp: '2026-08-18T11:30:00.000+02:00',
  );

  await _storeFixtureShot(
    db,
    storage,
    ShotRecord(
      id: 'tie-a',
      timestamp: t0,
      measurements: [
        _snapshot(t0.add(const Duration(milliseconds: 500)), 20),
        _snapshot(t0.add(const Duration(seconds: 1)), 36.2),
      ],
      workflow: _workflow(
        id: 'wf-tie-a',
        title: 'Kenya Profile',
        context: const WorkflowContext(
          grinderId: 'grinder-a',
          grinderModel: 'Niche',
          beanBatchId: 'batch-a',
          coffeeName: 'Kenya AA',
          coffeeRoaster: 'Roaster One',
          targetDoseWeight: 18,
          targetYield: 36,
          extras: {'fixture': 'tie-a'},
        ),
      ),
      annotations: const ShotAnnotations(
        actualDoseWeight: 18,
        actualYield: 36.2,
        drinkTds: 8.6,
        drinkEy: 21.5,
        enjoyment: 8.5,
        espressoNotes: 'bright and sweet',
        extras: {
          'favorite': true,
          'priority': 2,
          'tags': ['fixture', 'searchable'],
        },
      ),
      stopReason: 'targetWeight',
    ),
    timestamp: '2026-08-18T10:00:00.000Z',
    createdAt: '2026-08-18T10:00:05.000Z',
    updatedAt: '2026-08-18T10:05:00.000Z',
  );

  await _storeFixtureShot(
    db,
    storage,
    ShotRecord(
      id: 'tie-b',
      timestamp: t0,
      createdAt: DateTime.utc(2026, 8, 18, 10, 0, 3),
      measurements: [
        _snapshot(t0.add(const Duration(milliseconds: 700)), 22),
        _snapshot(t0.add(const Duration(seconds: 1, milliseconds: 200)), 34),
      ],
      workflow: _workflow(
        id: 'wf-tie-b',
        title: 'Decaf Profile',
        context: const WorkflowContext(
          grinderId: 'grinder-b',
          grinderModel: 'DF64',
          beanBatchId: 'batch-b',
          coffeeName: 'Decaf',
          coffeeRoaster: 'Roaster Two',
        ),
      ),
      annotations: const ShotAnnotations(espressoNotes: 'notes only'),
    ),
    timestamp: '2026-08-18T12:00:00.000+02:00',
    createdAt: '2026-08-18T10:00:03.000Z',
  );

  final newer = t0.add(const Duration(milliseconds: 500));
  await _storeFixtureShot(
    db,
    storage,
    ShotRecord(
      id: 'shot-new',
      timestamp: newer,
      measurements: [
        _snapshot(newer.add(const Duration(milliseconds: 500)), 24),
        _snapshot(newer.add(const Duration(seconds: 1)), 40),
        _snapshot(newer.add(const Duration(seconds: 2)), 50.2),
      ],
      workflow: _workflow(
        id: 'wf-new',
        title: 'Modern Profile',
        context: const WorkflowContext(
          grinderId: 'grinder-a',
          grinderModel: 'Niche',
          beanBatchId: 'batch-b',
          coffeeName: 'Modern blend',
          coffeeRoaster: 'Roaster One',
          extras: {'fixture': 'new'},
        ),
      ),
      annotations: const ShotAnnotations(
        actualYield: 50.2,
        enjoyment: 9,
        espressoNotes: 'modern notes',
        extras: {'uploaded_to_decent': 1767230000, 'origin': 'fixture'},
      ),
      stopReason: 'apiStop',
    ),
    timestamp: '2026-08-18T12:00:00.500+02:00',
    createdAt: '2026-08-18T10:00:00.500Z',
    updatedAt: '2026-08-18T10:02:00.000Z',
  );
}

Map<String, dynamic> _validWorkflowJson() =>
    WorkflowController().currentWorkflow.toJson();

Future<void> _insertReadableMetadataRow(
  AppDatabase db, {
  required String id,
  required DateTime timestamp,
  Map<String, dynamic>? annotations,
  required String measurementsJson,
}) {
  return db
      .into(db.shotRecords)
      .insert(
        ShotRecordsCompanion.insert(
          id: id,
          timestamp: timestamp,
          workflowJson: _validWorkflowJson(),
          annotationsJson: annotations == null
              ? const Value.absent()
              : Value(annotations),
          measurementsJson: measurementsJson,
        ),
      );
}

void main() {
  late AppDatabase db;
  late DriftStorageService storage;
  late PersistenceController persistence;
  late Handler handler;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    storage = DriftStorageService(db);
    final StorageService selected = _useLegacySummaryPath
        ? _LegacySummaryPathStorage(storage)
        : storage;
    persistence = PersistenceController(storageService: selected);
    final app = Router().plus;
    ShotsHandler(controller: persistence).addRoutes(app);
    handler = app.call;
  });

  tearDown(() async {
    persistence.dispose();
    await db.close();
  });

  Future<Response> sendGet(String path, {String? ifNoneMatch}) async {
    final headers = <String, String>{};
    if (ifNoneMatch != null) headers['if-none-match'] = ifNoneMatch;
    return handler(
      Request('GET', Uri.parse('http://localhost$path'), headers: headers),
    );
  }

  Future<Response> sendPut(String id, Map<String, dynamic> patch) async {
    return handler(
      Request(
        'PUT',
        Uri.parse('http://localhost/api/v1/shots/$id'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode(patch),
      ),
    );
  }

  Future<Map<String, dynamic>> decode(Response response) async =>
      jsonDecode(await response.readAsString()) as Map<String, dynamic>;

  String shotsPath([Map<String, String> params = const {}]) =>
      Uri(path: '/api/v1/shots', queryParameters: params).toString();

  Handler handlerFor(StorageService target) {
    final controller = PersistenceController(storageService: target);
    addTearDown(controller.dispose);
    final app = Router().plus;
    ShotsHandler(controller: controller).addRoutes(app);
    return app.call;
  }

  Future<Response> sendGetTo(Handler target, String path) async =>
      await target(Request('GET', Uri.parse('http://localhost$path')));

  Future<({int statusCode, String body, List<String> warnings})>
  callWithWarnings(Handler target, String path) async {
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final logs = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(logs.add);
    try {
      final response = await sendGetTo(target, path);
      final body = await response.readAsString();
      final warnings = logs
          .where(
            (record) =>
                record.loggerName == 'ShotMapper' &&
                record.level >= Level.WARNING,
          )
          .map((record) => record.message)
          .toList();
      return (statusCode: response.statusCode, body: body, warnings: warnings);
    } finally {
      await subscription.cancel();
      Logger.root.level = previousLevel;
    }
  }

  Future<void> expectRawMetadataFailure() async {
    final path = shotsPath(const {'limit': '20'});
    final optimized = await sendGetTo(handlerFor(storage), path);
    final legacy = await sendGetTo(
      handlerFor(_LegacySummaryPathStorage(storage)),
      path,
    );
    expect(
      [optimized.statusCode, legacy.statusCode],
      [500, 500],
      reason: _rawMetadataCounterexampleMarker,
    );
    final optimizedBody = await decode(optimized);
    final legacyBody = await decode(legacy);
    expect(optimizedBody['error'], legacyBody['error']);
    expect(optimizedBody['error'], isA<String>());
    expect(optimizedBody['error'], isNotEmpty);
  }

  test('summary payload matches independent full-read serialization', () async {
    await _seedRepresentativeHistory(db, storage);

    final legacyShots = await storage.getShotsPaginated(limit: 20);
    final legacyTotal = await storage.countShots();
    expect(legacyShots.map((shot) => shot.id).toList(), [
      'shot-new',
      'tie-b',
      'tie-a',
      'shot-old',
    ]);
    final expectedBody = jsonEncode({
      'items': [
        for (final shot in legacyShots) shot.toJsonWithoutMeasurements(),
      ],
      'total': legacyTotal,
      'limit': 20,
      'offset': 0,
    });

    final response = await sendGet('/api/v1/shots?limit=20');
    final body = await response.readAsString();
    expect(response.statusCode, 200);
    expect(body, expectedBody);
    final etag = response.headers['etag'];
    expect(etag, isNotNull);
    expect(etag, isNotEmpty);

    final legacyPersistence = PersistenceController(
      storageService: _LegacySummaryPathStorage(storage),
    );
    addTearDown(legacyPersistence.dispose);
    final legacyApp = Router().plus;
    ShotsHandler(controller: legacyPersistence).addRoutes(legacyApp);
    final legacyResponse = await legacyApp.call(
      Request('GET', Uri.parse('http://localhost/api/v1/shots?limit=20')),
    );
    expect(legacyResponse.statusCode, 200);
    expect(await legacyResponse.readAsString(), body);
    expect(legacyResponse.headers['etag'], etag);

    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final items = (decoded['items'] as List).cast<Map<String, dynamic>>();
    expect(
      [for (final item in items) item['id']],
      ['shot-new', 'tie-b', 'tie-a', 'shot-old'],
    );
    for (final item in items) {
      expect(item.containsKey('measurements'), isFalse);
    }
    expect(items[3]['annotations'], isNull);
    expect(items[3]['stopReason'], isNull);
    expect(items[3]['shotNotes'], isNull);
    expect(items[3]['metadata'], isNull);
    final importedProfile =
        (items[3]['workflow'] as Map<String, dynamic>)['profile']
            as Map<String, dynamic>;
    expect(importedProfile['steps'], isEmpty);
    expect(importedProfile['title'], Profile.unknownTitle);
    expect(items[0]['timestamp'], isNotNull);
    expect(items[0]['createdAt'], '2026-08-18T10:00:00.500Z');
    expect(items[0]['updatedAt'], '2026-08-18T10:02:00.000Z');
    expect(items[1]['updatedAt'], '2026-08-18T10:00:03.000Z');
    expect(items[2]['createdAt'], '2026-08-18T10:00:05.000Z');
    expect(items[2]['updatedAt'], '2026-08-18T10:05:00.000Z');
    expect(items[2]['shotNotes'], 'bright and sweet');
    expect(items[2]['metadata'], {
      'favorite': true,
      'priority': 2,
      'tags': ['fixture', 'searchable'],
    });
  });

  test(
    'summary route preserves filters, search, ordering and paging',
    () async {
      await _seedRepresentativeHistory(db, storage);

      final cases = <({String path, List<String> ids, int total})>[
        (
          path: shotsPath(const {'limit': '2', 'offset': '1'}),
          ids: ['tie-b', 'tie-a'],
          total: 4,
        ),
        (
          path: shotsPath(const {'limit': '2', 'offset': '0', 'order': 'asc'}),
          ids: ['shot-old', 'tie-a'],
          total: 4,
        ),
        (path: shotsPath(const {'search': 'Kenya'}), ids: ['tie-a'], total: 1),
        (
          path: shotsPath(const {'search': 'modern'}),
          ids: ['shot-new'],
          total: 1,
        ),
        (
          path: shotsPath(const {'grinderId': 'grinder-a'}),
          ids: ['shot-new', 'tie-a'],
          total: 2,
        ),
        (
          path: shotsPath(const {'grinderModel': 'Niche'}),
          ids: ['shot-new', 'tie-a'],
          total: 2,
        ),
        (
          path: shotsPath(const {'beanBatchId': 'batch-b'}),
          ids: ['shot-new', 'tie-b'],
          total: 2,
        ),
        (
          path: shotsPath(const {'coffeeName': 'Decaf'}),
          ids: ['tie-b'],
          total: 1,
        ),
        (
          path: shotsPath(const {'profileTitle': 'Decaf Profile'}),
          ids: ['tie-b'],
          total: 1,
        ),
        (
          path: shotsPath(const {'minEnjoyment': '7'}),
          ids: ['shot-new', 'tie-a'],
          total: 2,
        ),
      ];

      for (final testCase in cases) {
        final response = await sendGet(testCase.path);
        expect(response.statusCode, 200, reason: testCase.path);
        final body = await decode(response);
        final ids = [
          for (final item in body['items'] as List)
            (item as Map<String, dynamic>)['id'],
        ];
        expect(ids, testCase.ids, reason: testCase.path);
        expect(body['total'], testCase.total, reason: testCase.path);
        for (final item in body['items'] as List) {
          expect(
            (item as Map<String, dynamic>).containsKey('measurements'),
            isFalse,
            reason: testCase.path,
          );
        }
      }
    },
  );

  test('summary route handles empty pages, validation and 304', () async {
    await _seedRepresentativeHistory(db, storage);

    final empty = await decode(
      await sendGet(shotsPath(const {'search': 'no-such-coffee'})),
    );
    expect(empty['items'], isEmpty);
    expect(empty['total'], 0);
    expect(empty['limit'], 20);
    expect(empty['offset'], 0);

    final beyond = await decode(
      await sendGet(shotsPath(const {'offset': '99'})),
    );
    expect(beyond['items'], isEmpty);
    expect(beyond['total'], 4);

    for (final invalid in ['great', '-1', '11', 'NaN', 'Infinity']) {
      final response = await sendGet(shotsPath({'minEnjoyment': invalid}));
      expect(response.statusCode, 400, reason: 'minEnjoyment=$invalid');
    }
    final idsAndFilter = await sendGet(
      '/api/v1/shots?ids=shot-new&minEnjoyment=7',
    );
    expect(idsAndFilter.statusCode, 400);

    final page = await sendGet('/api/v1/shots?limit=20');
    expect(page.statusCode, 200);
    final etag = page.headers['etag'];
    expect(etag, isNotNull);
    final pageBody = await page.readAsString();

    final notModified = await sendGet(
      '/api/v1/shots?limit=20',
      ifNoneMatch: etag,
    );
    expect(notModified.statusCode, 304);
    expect(await notModified.readAsString(), isEmpty);
    expect(notModified.headers['etag'], etag);

    final stale = await sendGet(
      '/api/v1/shots?limit=20',
      ifNoneMatch: '"stale"',
    );
    expect(stale.statusCode, 200);
    expect(await stale.readAsString(), pageBody);
  });

  test(
    'full detail, ids, latest and full storage reads keep measurements',
    () async {
      await _seedRepresentativeHistory(db, storage);

      final detail = await sendGet('/api/v1/shots/tie-a');
      expect(detail.statusCode, 200);
      final detailJson = await decode(detail);
      expect(detailJson['measurements'], hasLength(2));
      expect(detailJson['annotations']['espressoNotes'], 'bright and sweet');

      final idsResponse = await sendGet('/api/v1/shots/ids');
      expect(idsResponse.statusCode, 200);
      final ids = (jsonDecode(await idsResponse.readAsString()) as List)
          .cast<String>();
      expect(ids, containsAll(['shot-old', 'tie-a', 'tie-b', 'shot-new']));

      final byIds = await sendGet('/api/v1/shots?ids=shot-new,tie-a');
      expect(byIds.statusCode, 200);
      final byIdsJson = jsonDecode(await byIds.readAsString()) as List<dynamic>;
      expect(
        [for (final item in byIdsJson) (item as Map<String, dynamic>)['id']],
        ['shot-new', 'tie-a'],
      );
      expect(byIdsJson[0]['measurements'], hasLength(3));
      expect(byIdsJson[1]['measurements'], hasLength(2));

      final latest = await sendGet('/api/v1/shots/latest');
      expect(latest.statusCode, 200);
      final latestJson = await decode(latest);
      expect(latestJson['id'], 'shot-new');
      expect(latestJson.containsKey('measurements'), isFalse);

      final fullPage = await storage.getShotsPaginated(limit: 20);
      expect(fullPage.map((shot) => shot.measurements.length).toList(), [
        3,
        2,
        2,
        1,
      ]);
      final all = await storage.getAllShots();
      expect(all.map((shot) => shot.measurements.length).toList(), [
        3,
        2,
        2,
        1,
      ]);
      final exportRows = await db.shotDao.getShotsForExport(limit: 10);
      expect(exportRows, hasLength(4));
      expect(
        ShotMapper.fromRows(exportRows)
            .map((shot) => shot.measurements.length)
            .toList(),
        [3, 2, 2, 1],
      );
    },
  );

  test(
    'projected summary rows do not select or transfer measurements_json',
    () async {
      final t0 = DateTime.utc(2026, 8, 18, 10);
      await _insertReadableMetadataRow(
        db,
        id: 'projected',
        timestamp: t0,
        annotations: const {'espressoNotes': 'readable metadata'},
        measurementsJson: '[{"machine":',
      );

      final rows = await db.shotDao.getShotSummariesPaginated(
        limit: 20,
        ascending: true,
      );
      expect(rows, hasLength(1));
      expect(
        rows.single.data.keys,
        containsAll([
          'id',
          'timestamp',
          'target_dose_weight',
          'target_yield',
          'enjoyment',
          'created_at',
          'updated_at',
          'workflow_json',
          'annotations_json',
          'stop_reason',
        ]),
      );
      expect(rows.single.data.keys, isNot(contains('measurements_json')));
    },
  );

  test('summary includes readable rows with unreadable measurements while detail fails', () async {
    await storage.storeShot(
      ShotRecord(
        id: 'good',
        timestamp: DateTime.utc(2026, 8, 18, 10),
        measurements: [
          _snapshot(DateTime.utc(2026, 8, 18, 10, 0, 1), 20),
          _snapshot(DateTime.utc(2026, 8, 18, 10, 0, 2), 36),
        ],
        workflow: _workflow(id: 'wf-good'),
        annotations: const ShotAnnotations(espressoNotes: 'readable good row'),
      ),
    );
    await _insertReadableMetadataRow(
      db,
      id: 'bad-json',
      timestamp: DateTime.utc(2026, 8, 18, 10, 1),
      annotations: const {'espressoNotes': 'readable metadata'},
      measurementsJson: '[{"machine":',
    );
    await _insertReadableMetadataRow(
      db,
      id: 'bad-shape',
      timestamp: DateTime.utc(2026, 8, 18, 10, 2),
      annotations: const {'espressoNotes': 'also readable metadata'},
      measurementsJson: '{"not":"a list"}',
    );

    final response = await sendGet(
      shotsPath(const {'limit': '20', 'order': 'asc'}),
    );
    expect(response.statusCode, 200);
    final body = await decode(response);
    final ids = [
      for (final item in body['items'] as List)
        (item as Map<String, dynamic>)['id'],
    ];
    expect(
      ids,
      ['good', 'bad-json', 'bad-shape'],
      reason:
          '$_counterexampleMarker: summary must not decode unreadable '
          'measurement blobs; readable metadata rows must stay visible',
    );
    expect(body['total'], 3);
    for (final item in body['items'] as List) {
      final map = item as Map<String, dynamic>;
      expect(map.containsKey('measurements'), isFalse);
      expect(map.containsKey('measurementValidity'), isFalse);
    }
    expect(
      body['items'][1]['annotations']['espressoNotes'],
      'readable metadata',
    );
    expect(
      body['items'][2]['annotations']['espressoNotes'],
      'also readable metadata',
    );

    final goodDetail = await sendGet('/api/v1/shots/good');
    expect(goodDetail.statusCode, 200);
    final goodJson = await decode(goodDetail);
    expect(goodJson['measurements'], hasLength(2));

    final malformedDetail = await sendGet('/api/v1/shots/bad-json');
    expect(malformedDetail.statusCode, 500);
    final malformedBody = await decode(malformedDetail);
    expect(malformedBody['error'], isNotNull);

    final badShapeDetail = await sendGet('/api/v1/shots/bad-shape');
    expect(badShapeDetail.statusCode, 500);
    expect((await decode(badShapeDetail))['error'], isNotNull);
  });

  for (final column in ['timestamp', 'created_at', 'updated_at']) {
    test(
      'raw invalid $column date fails the summary page like the full-row path',
      () async {
        final t0 = DateTime.utc(2026, 8, 18, 10);
        await storage.storeShot(
          ShotRecord(
            id: 'good-date',
            timestamp: t0,
            measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
            workflow: _workflow(id: 'wf-good-date'),
          ),
        );
        final badId = 'bad-date-${column.replaceAll('_', '-')}';
        await _insertReadableMetadataRow(
          db,
          id: badId,
          timestamp: t0.add(const Duration(minutes: 1)),
          annotations: const {'espressoNotes': 'readable metadata'},
          measurementsJson: '[]',
        );
        await db.customStatement(
          'UPDATE shot_records SET $column = ? WHERE id = ?',
          ['not-a-date', badId],
        );

        await expectRawMetadataFailure();
      },
    );
  }

  for (final column in ['target_dose_weight', 'target_yield', 'enjoyment']) {
    test(
      'raw invalid $column numeric value fails the summary page like the full-row path',
      () async {
        final t0 = DateTime.utc(2026, 8, 18, 10);
        await storage.storeShot(
          ShotRecord(
            id: 'good-number',
            timestamp: t0,
            measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
            workflow: _workflow(id: 'wf-good-number'),
          ),
        );
        final badId = 'bad-number-${column.replaceAll('_', '-')}';
        await _insertReadableMetadataRow(
          db,
          id: badId,
          timestamp: t0.add(const Duration(minutes: 1)),
          annotations: const {'espressoNotes': 'readable metadata'},
          measurementsJson: '[]',
        );
        await db.customStatement(
          'UPDATE shot_records SET $column = ? WHERE id = ?',
          ['not-a-number', badId],
        );

        await expectRawMetadataFailure();
      },
    );
  }

  for (final other in [
    'timestamp',
    'created_at',
    'updated_at',
    'workflow_json',
    'annotations_json',
  ]) {
    test(
      'combined raw invalid enjoyment and $other keeps full-row conversion error',
      () async {
        final t0 = DateTime.utc(2026, 8, 18, 10);
        await storage.storeShot(
          ShotRecord(
            id: 'good-combined',
            timestamp: t0,
            measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
            workflow: _workflow(id: 'wf-good-combined'),
          ),
        );
        final badId = 'bad-combined-${other.replaceAll('_', '-')}';
        await _insertReadableMetadataRow(
          db,
          id: badId,
          timestamp: t0.add(const Duration(minutes: 1)),
          annotations: const {'espressoNotes': 'readable metadata'},
          measurementsJson: '[]',
        );
        final otherCorruption = other.endsWith('_json')
            ? '{not-json'
            : 'not-a-date';
        await db.customStatement(
          'UPDATE shot_records SET enjoyment = ?, $other = ? WHERE id = ?',
          ['not-a-number', otherCorruption, badId],
        );

        await expectRawMetadataFailure();
      },
    );
  }

  test(
    'legacy-path adjacent control keeps writes, detail and a valid page green',
    () async {
      final timestamp = DateTime.utc(2026, 8, 18, 10);
      await persistence.storageService.storeShot(
        ShotRecord(
          id: 'control',
          timestamp: timestamp,
          measurements: [
            _snapshot(timestamp.add(const Duration(seconds: 1)), 20),
            _snapshot(timestamp.add(const Duration(seconds: 2)), 36),
          ],
          workflow: _workflow(id: 'wf-control'),
          annotations: const ShotAnnotations(espressoNotes: 'before'),
        ),
      );

      final page = await sendGet(shotsPath(const {'limit': '20'}));
      expect(page.statusCode, 200);
      final pageJson = await decode(page);
      expect(pageJson['total'], 1);
      expect((pageJson['items'] as List).single['id'], 'control');
      expect(
        (pageJson['items'] as List).single.containsKey('measurements'),
        isFalse,
      );

      final detail = await sendGet('/api/v1/shots/control');
      expect(detail.statusCode, 200);
      expect((await decode(detail))['measurements'], hasLength(2));

      final put = await sendPut('control', {
        'annotations': {'espressoNotes': 'after', 'enjoyment': 8},
      });
      expect(put.statusCode, 200);
      final putJson = await decode(put);
      expect(putJson['annotations']['espressoNotes'], 'after');
      expect(putJson['measurements'], hasLength(2));

      final afterDetail = await decode(await sendGet('/api/v1/shots/control'));
      expect(afterDetail['annotations']['espressoNotes'], 'after');
      expect(afterDetail['measurements'], hasLength(2));
      final afterPage = await decode(
        await sendGet(shotsPath(const {'limit': '20'})),
      );
      expect(afterPage['total'], 1);
      expect(afterPage['items'][0]['annotations']['espressoNotes'], 'after');
      expect(afterPage['items'][0].containsKey('measurements'), isFalse);
    },
  );

  test('semantic unreadable summary metadata rows are skipped and logged on both routes', () async {
    final t0 = DateTime.utc(2026, 8, 18, 10);
    await storage.storeShot(
      ShotRecord(
        id: 'good-meta',
        timestamp: t0,
        measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
        workflow: _workflow(id: 'wf-good-meta'),
      ),
    );
    await db
        .into(db.shotRecords)
        .insert(
          ShotRecordsCompanion.insert(
            id: 'bad-workflow-shape',
            timestamp: t0.add(const Duration(minutes: 1)),
            workflowJson: const {'name': 'no profile at all'},
            measurementsJson: '[]',
          ),
        );
    await db
        .into(db.shotRecords)
        .insert(
          ShotRecordsCompanion.insert(
            id: 'bad-annotations-shape',
            timestamp: t0.add(const Duration(minutes: 2)),
            workflowJson: _validWorkflowJson(),
            annotationsJson: const Value({
              'espressoNotes': ['not', 'a string'],
            }),
            measurementsJson: '[]',
          ),
        );

    final path = shotsPath(const {'limit': '20'});
    for (final target in [
      handlerFor(storage),
      handlerFor(_LegacySummaryPathStorage(storage)),
    ]) {
      final result = await callWithWarnings(target, path);
      expect(result.statusCode, 200);
      final body = jsonDecode(result.body) as Map<String, dynamic>;
      expect(
        [
          for (final item in body['items'] as List)
            (item as Map<String, dynamic>)['id'],
        ],
        ['good-meta'],
      );
      expect(body['total'], 3);
      for (final id in ['bad-workflow-shape', 'bad-annotations-shape']) {
        expect(
          result.warnings,
          contains('Skipping unreadable shot $id'),
          reason: 'missing warning for $id; warnings=${result.warnings}',
        );
      }
    }
  });

  test(
    'raw malformed workflow JSON fails the summary page on both routes',
    () async {
      final t0 = DateTime.utc(2026, 8, 18, 10);
      await storage.storeShot(
        ShotRecord(
          id: 'good-workflow-raw',
          timestamp: t0,
          measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
          workflow: _workflow(id: 'wf-good-workflow-raw'),
        ),
      );
      await _insertReadableMetadataRow(
        db,
        id: 'bad-workflow-raw',
        timestamp: t0.add(const Duration(minutes: 1)),
        annotations: const {'espressoNotes': 'readable metadata'},
        measurementsJson: '[]',
      );
      await db.customStatement(
        'UPDATE shot_records SET workflow_json = ? WHERE id = ?',
        ['{not-json', 'bad-workflow-raw'],
      );

      await expectRawMetadataFailure();
    },
  );

  test(
    'raw malformed annotations JSON fails the summary page on both routes',
    () async {
      final t0 = DateTime.utc(2026, 8, 18, 10);
      await storage.storeShot(
        ShotRecord(
          id: 'good-annotations-raw',
          timestamp: t0,
          measurements: [_snapshot(t0.add(const Duration(seconds: 1)), 30)],
          workflow: _workflow(id: 'wf-good-annotations-raw'),
        ),
      );
      await _insertReadableMetadataRow(
        db,
        id: 'bad-annotations-raw',
        timestamp: t0.add(const Duration(minutes: 1)),
        annotations: const {'espressoNotes': 'readable metadata'},
        measurementsJson: '[]',
      );
      await db.customStatement(
        'UPDATE shot_records SET annotations_json = ? WHERE id = ?',
        ['{not-json', 'bad-annotations-raw'],
      );

      await expectRawMetadataFailure();
    },
  );
}
