import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/services/database/database.dart' show AppDatabase;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/webserver/json_response.dart';
import 'package:reaprime/src/services/webserver/shots_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:web_socket_channel/io.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_scale.dart';

const String _benchmarkMode = String.fromEnvironment(
  'SHOT_LIST_POLLING_BENCHMARK',
  defaultValue: 'off',
);
const bool _benchmarkEnabled =
    _benchmarkMode == '1' || _benchmarkMode == 'true' || _benchmarkMode == 'on';
const String _benchmarkFault = String.fromEnvironment(
  'SHOT_LIST_POLLING_BENCHMARK_FAULT',
  defaultValue: 'none',
);
const String _dropWsFault = 'drop_ws_observation';
const String _faultMarker = 'SHOT_LIST_POLLING_BENCHMARK_FAULT';
const String _controlMarker = 'SHOT_LIST_POLLING_BENCHMARK_CONTROL';
const int _seedShotCount = int.fromEnvironment(
  'SHOT_LIST_POLLING_SEED_SHOTS',
  defaultValue: 240,
);
const int _measurementsPerShot = int.fromEnvironment(
  'SHOT_LIST_POLLING_MEASUREMENTS',
  defaultValue: 120,
);
const int _stageSamples = int.fromEnvironment(
  'SHOT_LIST_POLLING_STAGE_SAMPLES',
  defaultValue: 9,
);
const int _interplayRuns = int.fromEnvironment(
  'SHOT_LIST_POLLING_INTERPLAY_RUNS',
  defaultValue: 3,
);
const int _streamDurationMs = int.fromEnvironment(
  'SHOT_LIST_POLLING_STREAM_MS',
  defaultValue: 1500,
);
const int _producerIntervalMs = int.fromEnvironment(
  'SHOT_LIST_POLLING_PRODUCER_INTERVAL_MS',
  defaultValue: 25,
);
const int _pollIntervalMs = int.fromEnvironment(
  'SHOT_LIST_POLLING_POLL_INTERVAL_MS',
  defaultValue: 150,
);
const int _stallDurationMs = int.fromEnvironment(
  'SHOT_LIST_POLLING_STALL_MS',
  defaultValue: 250,
);
const Duration _httpTimeout = Duration(seconds: 8);
const Duration _runCompletionTimeout = Duration(seconds: 12);
const Duration _closeTimeout = Duration(seconds: 2);
final int _streamEventCount = _streamDurationMs ~/ _producerIntervalMs;

int _nowMicros() => DateTime.now().toUtc().microsecondsSinceEpoch;

double _msFromMicros(int micros) =>
    double.parse((micros / 1000).toStringAsFixed(3));

List<double> _msList(Iterable<int> micros) => [
  for (final value in micros) _msFromMicros(value),
];

String _shotId(int index) =>
    'synthetic-shot-${index.toString().padLeft(4, '0')}';

List<String> _expectedShotIds(int count, int limit) {
  final ids = List.generate(count, _shotId).reversed.toList();
  final take = limit.clamp(0, ids.length);
  return ids.sublist(0, take);
}

List<ShotRecord> _syntheticShots({
  required int count,
  required int measurementsPerShot,
}) {
  final baseWorkflow = WorkflowController().currentWorkflow;
  final baseTime = DateTime.utc(2026, 1, 1, 10);
  return List.generate(count, (index) {
    final shotTime = baseTime.add(Duration(minutes: index));
    final measurements = List.generate(measurementsPerShot, (sample) {
      final sampleTime = shotTime.add(Duration(milliseconds: 500 * sample));
      return ShotSnapshot(
        machine: MachineSnapshot(
          timestamp: sampleTime,
          state: const MachineStateSnapshot(
            state: MachineState.espresso,
            substate: MachineSubstate.pouring,
          ),
          flow: 1.2 + (sample % 7) * 0.05,
          pressure: 8.5 + (sample % 5) * 0.1,
          targetFlow: 1.2,
          targetPressure: 8.5,
          mixTemperature: 88.0,
          groupTemperature: 92.0,
          targetMixTemperature: 88.0,
          targetGroupTemperature: 92.0,
          profileFrame: sample < 20 ? 0 : 1,
          steamTemperature: 0,
        ),
        scale: WeightSnapshot(
          timestamp: sampleTime,
          weight: 50.0 + sample * 0.25 + (index % 10) * 0.01,
          weightFlow: 1.2,
          controlWeightFlow: 1.15,
          battery: 80,
          timerValue: Duration(milliseconds: 500 * sample),
          connectionGeneration: 1,
        ),
        volume: sample * 0.1,
      );
    });
    final context = WorkflowContext(
      beanBatchId: 'synthetic-batch-${index % 12}',
      coffeeName: 'Synthetic coffee ${index % 12}',
      coffeeRoaster: 'Synthetic roaster ${index % 6}',
      grinderId: 'synthetic-grinder-${index % 3}',
      grinderModel: 'Synthetic grinder',
      grinderSetting: '${10 + (index % 7)}.${index % 10}',
      grinderBurrs: 'Synthetic burrs',
      grinderRpm: 1200,
      targetDoseWeight: 18.0,
      targetYield: 36.0 + (index % 5),
      extras: {'fixture': 'synthetic', 'row': index},
    );
    final workflow = baseWorkflow.copyWith(
      id: 'synthetic-workflow-$index',
      name: 'Synthetic workflow $index',
      description: 'Synthetic polling benchmark fixture',
      context: context,
    );
    return ShotRecord(
      id: _shotId(index),
      timestamp: shotTime,
      createdAt: shotTime.add(const Duration(seconds: 1)),
      updatedAt: shotTime.add(const Duration(seconds: 2)),
      measurements: measurements,
      workflow: workflow,
      annotations: ShotAnnotations(
        actualDoseWeight: 18.0,
        actualYield: 36.0 + (index % 5),
        drinkTds: 8.5 + (index % 5) * 0.1,
        drinkEy: 20.0 + (index % 5) * 0.5,
        enjoyment: 6.0 + (index % 5) * 0.5,
        espressoNotes:
            'Synthetic benchmark shot $index with deterministic notes',
        extras: {
          'fixture': 'synthetic',
          'index': index,
          'tags': ['bench', 'synthetic', 'polling'],
        },
      ),
      stopReason: 'targetWeight',
    );
  });
}

class _Stack {
  final Directory scratch;
  final File dbFile;
  final AppDatabase db;
  final DriftStorageService storage;
  final PersistenceController persistence;
  final DeviceController devices;
  final De1Controller de1;
  final SettingsController settings;
  final AuxiliaryScaleRegistry registry;
  final TestScale scale;
  final ScaleController scaleController;
  final HttpServer server;
  final HttpClient client;

  _Stack({
    required this.scratch,
    required this.dbFile,
    required this.db,
    required this.storage,
    required this.persistence,
    required this.devices,
    required this.de1,
    required this.settings,
    required this.registry,
    required this.scale,
    required this.scaleController,
    required this.server,
    required this.client,
  });

  static Future<_Stack> start({
    required Directory scratch,
    required String name,
  }) async {
    final dbFile = File('${scratch.path}/shots_$name.sqlite');
    final db = AppDatabase(NativeDatabase.createInBackground(dbFile));
    await db.initialize();
    final storage = DriftStorageService(db);
    final persistence = PersistenceController(storageService: storage);
    final devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    final de1 = De1Controller(controller: devices);
    final mockSettings = MockSettingsService();
    await mockSettings.setBlockTareDuringShot(true);
    final settings = SettingsController(mockSettings);
    await settings.loadSettings();
    final registry = AuxiliaryScaleRegistry();
    final scale = TestScale(deviceId: 'synthetic-benchmark-scale');
    final scaleController = ScaleController();
    await scaleController.connectToScale(scale);
    await scaleController.connectionState
        .firstWhere((state) => state == ConnectionState.connected)
        .timeout(const Duration(seconds: 5));
    final app = Router().plus;
    ShotsHandler(controller: persistence).addRoutes(app);
    ScaleHandler(
      controller: scaleController,
      de1Controller: de1,
      settingsController: settings,
      auxiliaryScaleRegistry: registry,
    ).addRoutes(app);
    final handler = app.call;
    final server = await shelf_io.serve(
      handler,
      InternetAddress.loopbackIPv4,
      0,
    );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 15);
    return _Stack(
      scratch: scratch,
      dbFile: dbFile,
      db: db,
      storage: storage,
      persistence: persistence,
      devices: devices,
      de1: de1,
      settings: settings,
      registry: registry,
      scale: scale,
      scaleController: scaleController,
      server: server,
      client: client,
    );
  }

  Future<void> close() async {
    client.close(force: true);
    await server.close(force: true);
    await registry.dispose();
    scaleController.dispose();
    scale.dispose();
    persistence.dispose();
    de1.dispose();
    devices.dispose();
    await db.close();
  }
}

class _HttpSample {
  final String path;
  final int startMicros;
  final int endMicros;
  final int statusCode;
  final Uint8List bodyBytes;
  final String? etag;

  const _HttpSample({
    required this.path,
    required this.startMicros,
    required this.endMicros,
    required this.statusCode,
    required this.bodyBytes,
    required this.etag,
  });

  int get elapsedMicros => endMicros - startMicros;
  String get body => utf8.decode(bodyBytes);
}

Future<_HttpSample> _httpGet(
  HttpClient client,
  int port,
  String path, {
  String? ifNoneMatch,
}) async {
  final startMicros = _nowMicros();
  final request = await client
      .getUrl(Uri.parse('http://127.0.0.1:$port$path'))
      .timeout(_httpTimeout);
  request.headers.set(HttpHeaders.acceptHeader, 'application/json');
  if (ifNoneMatch != null) {
    request.headers.set(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
  }
  final response = await request.close().timeout(_httpTimeout);
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response.timeout(_httpTimeout)) {
    builder.add(chunk);
  }
  final endMicros = _nowMicros();
  return _HttpSample(
    path: path,
    startMicros: startMicros,
    endMicros: endMicros,
    statusCode: response.statusCode,
    bodyBytes: builder.takeBytes(),
    etag: response.headers.value(HttpHeaders.etagHeader),
  );
}

Future<void> _seedShots(_Stack stack, List<ShotRecord> shots) async {
  await stack.db.transaction(() async {
    for (final shot in shots) {
      await stack.storage.storeShot(shot);
    }
  });
}

class _StageSample {
  final int queryMicros;
  final int mapMicros;
  final int countMicros;
  final int projectionMicros;
  final int jsonEncodeMicros;
  final int jsonOkConditionalMicros;
  final int decodedMeasurements;
  final int payloadBytes;
  final int conditionalStatus;
  final int conditionalBytes;

  const _StageSample({
    required this.queryMicros,
    required this.mapMicros,
    required this.countMicros,
    required this.projectionMicros,
    required this.jsonEncodeMicros,
    required this.jsonOkConditionalMicros,
    required this.decodedMeasurements,
    required this.payloadBytes,
    required this.conditionalStatus,
    required this.conditionalBytes,
  });
}

Future<_StageSample> _runStageSample(
  _Stack stack,
  int limit,
  int expectedSeedCount,
) async {
  var watch = Stopwatch()..start();
  final rows = await stack.db.shotDao.getShotsPaginated(limit: limit);
  final queryMicros = watch.elapsedMicroseconds;
  final expectedRows = limit < expectedSeedCount ? limit : expectedSeedCount;
  if (rows.length != expectedRows) {
    throw StateError(
      'row count ${rows.length} != $expectedRows for limit $limit',
    );
  }

  watch = Stopwatch()..start();
  final shots = ShotMapper.fromRows(rows);
  final mapMicros = watch.elapsedMicroseconds;
  if (shots.length != rows.length) {
    throw StateError('mapped shot count ${shots.length} != ${rows.length}');
  }
  final decodedMeasurements = shots.fold<int>(
    0,
    (sum, shot) => sum + shot.measurements.length,
  );

  watch = Stopwatch()..start();
  final total = await stack.storage.countShots();
  final countMicros = watch.elapsedMicroseconds;
  if (total != expectedSeedCount) {
    throw StateError('count $total != $expectedSeedCount');
  }

  watch = Stopwatch()..start();
  final items = shots.map((shot) => shot.toJsonWithoutMeasurements()).toList();
  final projectionMicros = watch.elapsedMicroseconds;

  final payload = <String, Object?>{
    'items': items,
    'total': total,
    'limit': limit,
    'offset': 0,
  };

  watch = Stopwatch()..start();
  final encoded = jsonEncode(payload);
  final jsonEncodeMicros = watch.elapsedMicroseconds;
  final payloadBytes = utf8.encode(encoded).length;

  watch = Stopwatch()..start();
  final response = jsonOkConditional(
    Request('GET', Uri.parse('http://localhost/api/v1/shots?limit=$limit')),
    payload,
  );
  final body = await response.readAsString();
  final jsonOkConditionalMicros = watch.elapsedMicroseconds;
  final conditionalBytes = utf8.encode(body).length;

  return _StageSample(
    queryMicros: queryMicros,
    mapMicros: mapMicros,
    countMicros: countMicros,
    projectionMicros: projectionMicros,
    jsonEncodeMicros: jsonEncodeMicros,
    jsonOkConditionalMicros: jsonOkConditionalMicros,
    decodedMeasurements: decodedMeasurements,
    payloadBytes: payloadBytes,
    conditionalStatus: response.statusCode,
    conditionalBytes: conditionalBytes,
  );
}

Map<String, Object?> _summarizeMicros(Iterable<int> values) {
  final sorted = values.toList()..sort();
  if (sorted.isEmpty) {
    return {'n': 0};
  }
  double pct(double fraction) {
    final index = ((sorted.length * fraction).ceil() - 1).clamp(
      0,
      sorted.length - 1,
    );
    return _msFromMicros(sorted[index]);
  }

  return {
    'n': sorted.length,
    'minMs': _msFromMicros(sorted.first),
    'medianMs': _msFromMicros(sorted[sorted.length ~/ 2]),
    'p90Ms': pct(0.9),
    'p95Ms': pct(0.95),
    'maxMs': _msFromMicros(sorted.last),
  };
}

Map<String, Object?> _summarizeMs(Iterable<double> values) {
  final sorted = values.map((value) => (value * 1000).round()).toList()..sort();
  return _summarizeMicros(sorted);
}

Future<Map<String, Object?>> _measureIsolatedStages(
  _Stack stack,
  int limit,
  int expectedSeedCount,
  int samples,
) async {
  await _runStageSample(stack, limit, expectedSeedCount);
  final rawSamples = <Map<String, Object?>>[];
  final queryMicros = <int>[];
  final mapMicros = <int>[];
  final countMicros = <int>[];
  final projectionMicros = <int>[];
  final jsonEncodeMicros = <int>[];
  final jsonOkConditionalMicros = <int>[];
  var decodedMeasurements = 0;
  var payloadBytes = 0;
  var conditionalStatus = 0;
  var conditionalBytes = 0;
  for (var i = 0; i < samples; i++) {
    final sample = await _runStageSample(stack, limit, expectedSeedCount);
    queryMicros.add(sample.queryMicros);
    mapMicros.add(sample.mapMicros);
    countMicros.add(sample.countMicros);
    projectionMicros.add(sample.projectionMicros);
    jsonEncodeMicros.add(sample.jsonEncodeMicros);
    jsonOkConditionalMicros.add(sample.jsonOkConditionalMicros);
    decodedMeasurements = sample.decodedMeasurements;
    payloadBytes = sample.payloadBytes;
    conditionalStatus = sample.conditionalStatus;
    conditionalBytes = sample.conditionalBytes;
    rawSamples.add({
      'queryMs': _msFromMicros(sample.queryMicros),
      'mapMs': _msFromMicros(sample.mapMicros),
      'countMs': _msFromMicros(sample.countMicros),
      'projectionMs': _msFromMicros(sample.projectionMicros),
      'jsonEncodeMs': _msFromMicros(sample.jsonEncodeMicros),
      'jsonOkConditionalMs': _msFromMicros(sample.jsonOkConditionalMicros),
    });
  }
  return {
    'limit': limit,
    'samples': rawSamples,
    'summary': {
      'query': _summarizeMicros(queryMicros),
      'map': _summarizeMicros(mapMicros),
      'count': _summarizeMicros(countMicros),
      'projection': _summarizeMicros(projectionMicros),
      'jsonEncode': _summarizeMicros(jsonEncodeMicros),
      'jsonOkConditional': _summarizeMicros(jsonOkConditionalMicros),
    },
    'checks': {
      'decodedMeasurementsPerSample': decodedMeasurements,
      'payloadBytes': payloadBytes,
      'conditionalStatus': conditionalStatus,
      'conditionalBytes': conditionalBytes,
    },
  };
}

Future<Map<String, Object?>> _measureHttpRoutes(
  _Stack stack,
  String etag100,
  int samples,
) async {
  final cases =
      <({String name, String path, String? ifNoneMatch, int expectedStatus})>[
        (
          name: 'cheap_latest',
          path: '/api/v1/shots/latest',
          ifNoneMatch: null,
          expectedStatus: 200,
        ),
        (
          name: 'limit20',
          path: '/api/v1/shots?limit=20',
          ifNoneMatch: null,
          expectedStatus: 200,
        ),
        (
          name: 'limit100',
          path: '/api/v1/shots?limit=100',
          ifNoneMatch: null,
          expectedStatus: 200,
        ),
        (
          name: 'limit100_if_none_match',
          path: '/api/v1/shots?limit=100',
          ifNoneMatch: etag100,
          expectedStatus: 304,
        ),
      ];
  final report = <String, Object?>{};
  for (final routeCase in cases) {
    await _httpGet(
      stack.client,
      stack.server.port,
      routeCase.path,
      ifNoneMatch: routeCase.ifNoneMatch,
    );
    final samplesMicros = <int>[];
    final rawSamples = <Map<String, Object?>>[];
    for (var i = 0; i < samples; i++) {
      final sample = await _httpGet(
        stack.client,
        stack.server.port,
        routeCase.path,
        ifNoneMatch: routeCase.ifNoneMatch,
      );
      if (sample.statusCode != routeCase.expectedStatus) {
        throw StateError(
          '${routeCase.name} status ${sample.statusCode} != '
          '${routeCase.expectedStatus}',
        );
      }
      if (routeCase.expectedStatus == 304 && sample.bodyBytes.isNotEmpty) {
        throw StateError('304 response had ${sample.bodyBytes.length} bytes');
      }
      samplesMicros.add(sample.elapsedMicros);
      rawSamples.add({
        'ms': _msFromMicros(sample.elapsedMicros),
        'status': sample.statusCode,
        'bytes': sample.bodyBytes.length,
        'etagPresent': sample.etag != null,
      });
    }
    report[routeCase.name] = {
      'path': routeCase.path,
      'conditional': routeCase.ifNoneMatch != null,
      'samples': rawSamples,
      'summary': _summarizeMicros(samplesMicros),
    };
  }
  return report;
}

Future<String> _validateBenchmarkRoutes(_Stack stack) async {
  final latest = await _httpGet(
    stack.client,
    stack.server.port,
    '/api/v1/shots/latest',
  );
  if (latest.statusCode != 200) {
    throw StateError('latest route status ${latest.statusCode}');
  }
  final latestJson = jsonDecode(latest.body) as Map<String, dynamic>;
  if (latestJson['id'] != _shotId(_seedShotCount - 1)) {
    throw StateError('latest id ${latestJson['id']}');
  }
  if (latestJson.containsKey('measurements')) {
    throw StateError('latest route included measurements');
  }

  String? etag100;
  for (final limit in [20, 100]) {
    final response = await _httpGet(
      stack.client,
      stack.server.port,
      '/api/v1/shots?limit=$limit',
    );
    if (response.statusCode != 200) {
      throw StateError('limit $limit status ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['total'] != _seedShotCount ||
        body['limit'] != limit ||
        body['offset'] != 0) {
      throw StateError(
        'limit $limit envelope total=${body['total']} '
        'limit=${body['limit']} offset=${body['offset']}',
      );
    }
    final items = body['items'] as List<dynamic>;
    final expected = _expectedShotIds(_seedShotCount, limit);
    if (items.length != expected.length) {
      throw StateError(
        'limit $limit item count ${items.length} != ${expected.length}',
      );
    }
    for (var i = 0; i < items.length; i++) {
      final item = items[i] as Map<String, dynamic>;
      if (item['id'] != expected[i]) {
        throw StateError(
          'limit $limit order mismatch at $i: ${item['id']} != ${expected[i]}',
        );
      }
      if (item.containsKey('measurements')) {
        throw StateError(
          'limit $limit item ${item['id']} included measurements',
        );
      }
    }
    if (limit == 100) etag100 = response.etag;
  }
  if (etag100 == null || etag100.isEmpty) {
    throw StateError('limit 100 response lacked ETag');
  }
  return etag100;
}

class _EventLoopProbe {
  static const int intervalMicros = 5000;
  final List<int> intervalsMicros = [];
  final List<int> lagsMicros = [];
  final Stopwatch _watch = Stopwatch();
  Timer? _timer;
  int _lastMicros = 0;

  void start() {
    _watch.start();
    _lastMicros = 0;
    _timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
      final now = _watch.elapsedMicroseconds;
      final interval = now - _lastMicros;
      _lastMicros = now;
      intervalsMicros.add(interval);
      lagsMicros.add(interval - intervalMicros);
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  int get maxIntervalMicros => intervalsMicros.isEmpty
      ? 0
      : intervalsMicros.reduce((a, b) => a > b ? a : b);

  int get maxLagMicros =>
      lagsMicros.isEmpty ? 0 : lagsMicros.reduce((a, b) => a > b ? a : b);

  Map<String, Object?> report() => {
    'heartbeatIntervalMs': _msFromMicros(intervalMicros),
    'sampleCount': intervalsMicros.length,
    'maxIntervalMs': _msFromMicros(maxIntervalMicros),
    'maxIntervalMicros': maxIntervalMicros,
    'maxLagMs': _msFromMicros(maxLagMicros),
    'intervalsOver16Ms': [
      for (final interval in intervalsMicros)
        if (interval > 16000) _msFromMicros(interval),
    ],
    'positiveLagsOver16Ms': [
      for (final lag in lagsMicros)
        if (lag > 16000) _msFromMicros(lag),
    ],
  };
}

class _InterplayCase {
  final String name;
  final String? pollPath;
  final bool stall;

  const _InterplayCase({
    required this.name,
    required this.pollPath,
    required this.stall,
  });
}

const List<_InterplayCase> _interplayCases = [
  _InterplayCase(name: 'no_request', pollPath: null, stall: false),
  _InterplayCase(
    name: 'cheap_latest',
    pollPath: '/api/v1/shots/latest',
    stall: false,
  ),
  _InterplayCase(
    name: 'limit20',
    pollPath: '/api/v1/shots?limit=20',
    stall: false,
  ),
  _InterplayCase(
    name: 'limit100',
    pollPath: '/api/v1/shots?limit=100',
    stall: false,
  ),
  _InterplayCase(name: 'stall_no_request', pollPath: null, stall: true),
  _InterplayCase(
    name: 'stall_limit100',
    pollPath: '/api/v1/shots?limit=100',
    stall: true,
  ),
];

void _producerEntry(Map<String, Object?> args) {
  final sendPort = args['sendPort'] as SendPort;
  final intervalMs = args['intervalMs'] as int;
  final count = args['count'] as int;
  if (count <= 0) {
    sendPort.send(<String, Object?>{
      'type': 'done',
      'count': count,
      'endedMicros': _nowMicros(),
    });
    return;
  }
  final originMicros = _nowMicros();
  var index = 0;
  Timer.periodic(Duration(milliseconds: intervalMs), (timer) {
    final sourceMicros = _nowMicros();
    final expectedMicros = originMicros + (index + 1) * intervalMs * 1000;
    sendPort.send(<String, Object?>{
      'type': 'sample',
      'seq': index,
      'sourceMicros': sourceMicros,
      'expectedMicros': expectedMicros,
      'weight': 50.0 + index * 0.03,
    });
    index++;
    if (index >= count) {
      timer.cancel();
      sendPort.send(<String, Object?>{
        'type': 'done',
        'count': count,
        'endedMicros': _nowMicros(),
      });
    }
  });
}

IOWebSocketChannel _openScaleSocket(HttpServer server) =>
    IOWebSocketChannel.connect(
      Uri.parse('ws://127.0.0.1:${server.port}/ws/v1/scale/snapshot'),
    );

Future<Map<String, Object?>> _runInterplayCase(
  _Stack stack, {
  required _InterplayCase scenario,
  required int runIndex,
  required int orderIndex,
}) async {
  final expectedCount = _streamEventCount;
  final seqBySourceMicros = <int, int>{};
  final sourceBySeq = <int, int>{};
  final inputBySeq = <int, int>{};
  final controllerBySeq = <int, int>{};
  final controllerFlowBySeq = <int, Map<String, Object?>>{};
  final wsBySeq = <int, int>{};
  final wsPayloadBySeq = <int, Map<String, dynamic>>{};
  final producerLagMicros = <int>[];
  final unexpectedWs = <int>[];
  final droppedFaultSeqs = <int>[];
  final pollSamples = <_HttpSample>[];
  final pollErrors = <String>[];
  final faultDropSeq = _benchmarkFault == _dropWsFault ? 1 : null;
  var faultDropApplied = false;
  var runFinished = false;
  var pollInFlight = false;
  var firstInputMicros = 0;
  var lastInputMicros = 0;
  Timer? pollTimer;
  Timer? stallTimer;
  Map<String, Object?>? deliberateStall;
  final wsDrained = Completer<void>();
  final controllerDrained = Completer<void>();
  final producerDone = Completer<void>();
  final probe = _EventLoopProbe();
  final pollFutures = <Future<void>>[];
  IOWebSocketChannel? channel;
  StreamSubscription<dynamic>? wsSub;
  StreamSubscription<WeightSnapshot>? controllerSub;
  ReceivePort? receivePort;
  Isolate? isolate;

  void maybeCompleteWs() {
    if (wsBySeq.length + droppedFaultSeqs.length >= expectedCount &&
        !wsDrained.isCompleted) {
      wsDrained.complete();
    }
  }

  try {
    channel = _openScaleSocket(stack.server);
    final wsConnected = Completer<void>();
    wsSub = channel.stream.listen((raw) {
      final nowMicros = _nowMicros();
      final decoded = jsonDecode(raw.toString()) as Map<String, dynamic>;
      final status = decoded['status'];
      if (status == 'connected') {
        if (!wsConnected.isCompleted) wsConnected.complete();
        return;
      }
      if (status != null) return;
      final timestampValue = decoded['timestamp'];
      if (timestampValue is! String) return;
      final tsMicros = DateTime.parse(timestampValue).microsecondsSinceEpoch;
      final seq = seqBySourceMicros[tsMicros];
      if (seq == null) {
        unexpectedWs.add(tsMicros);
        return;
      }
      if (faultDropSeq == seq && !faultDropApplied) {
        faultDropApplied = true;
        droppedFaultSeqs.add(seq);
        maybeCompleteWs();
        return;
      }
      wsBySeq[seq] = nowMicros;
      wsPayloadBySeq[seq] = decoded;
      maybeCompleteWs();
    });
    await wsConnected.future.timeout(const Duration(seconds: 5));

    controllerSub = stack.scaleController.weightSnapshot.listen((snapshot) {
      final seq = seqBySourceMicros[snapshot.timestamp.microsecondsSinceEpoch];
      if (seq == null) return;
      final nowMicros = _nowMicros();
      controllerBySeq[seq] = nowMicros;
      controllerFlowBySeq[seq] = {
        'weightFlow': snapshot.weightFlow,
        'controlWeightFlow': snapshot.controlWeightFlow,
        'weight': snapshot.weight,
      };
      if (controllerBySeq.length >= expectedCount &&
          !controllerDrained.isCompleted) {
        controllerDrained.complete();
      }
    });

    void startPolling() {
      final path = scenario.pollPath;
      if (path == null) return;
      pollTimer = Timer.periodic(Duration(milliseconds: _pollIntervalMs), (_) {
        if (runFinished || pollInFlight) return;
        pollInFlight = true;
        final future = () async {
          try {
            final sample = await _httpGet(
              stack.client,
              stack.server.port,
              path,
            );
            pollSamples.add(sample);
          } catch (error) {
            pollErrors.add(error.toString());
          } finally {
            pollInFlight = false;
          }
        }();
        pollFutures.add(future);
      });
    }

    void startStall() {
      if (!scenario.stall) return;
      final afterMs = _streamDurationMs ~/ 2;
      stallTimer = Timer(Duration(milliseconds: afterMs), () {
        final startMicros = _nowMicros();
        final watch = Stopwatch()..start();
        final targetMicros = _stallDurationMs * 1000;
        var spin = 0;
        while (watch.elapsedMicroseconds < targetMicros) {
          spin++;
        }
        final endMicros = _nowMicros();
        if (spin < 0) {
          throw StateError('unreachable spin');
        }
        deliberateStall = {
          'label': 'deliberate_stall_positive_control',
          'scheduledAfterMs': afterMs,
          'startMicros': startMicros,
          'endMicros': endMicros,
          'busyMicros': endMicros - startMicros,
          'busyMs': _msFromMicros(endMicros - startMicros),
          'requestedMs': _stallDurationMs,
        };
      });
    }

    probe.start();
    final port = ReceivePort();
    receivePort = port;
    port.listen((message) {
      final map = message as Map<Object?, Object?>;
      final type = map['type'];
      if (type == 'done') {
        if (!producerDone.isCompleted) producerDone.complete();
        return;
      }
      if (type != 'sample') return;
      final seq = map['seq'] as int;
      final sourceMicros = map['sourceMicros'] as int;
      final expectedMicros = map['expectedMicros'] as int;
      final weight = (map['weight'] as num).toDouble();
      final inputMicros = _nowMicros();
      sourceBySeq[seq] = sourceMicros;
      inputBySeq[seq] = inputMicros;
      seqBySourceMicros[sourceMicros] = seq;
      producerLagMicros.add(sourceMicros - expectedMicros);
      if (firstInputMicros == 0) {
        firstInputMicros = inputMicros;
        startPolling();
        startStall();
      }
      lastInputMicros = inputMicros;
      stack.scale.emitSnapshot(
        ScaleSnapshot(
          timestamp: DateTime.fromMicrosecondsSinceEpoch(
            sourceMicros,
            isUtc: true,
          ),
          weight: weight,
          batteryLevel: 80,
          flow: null,
        ),
      );
    });
    isolate = await Isolate.spawn(_producerEntry, <String, Object?>{
      'sendPort': port.sendPort,
      'intervalMs': _producerIntervalMs,
      'count': expectedCount,
    });

    await producerDone.future.timeout(_runCompletionTimeout);
    runFinished = true;
    pollTimer?.cancel();
    stallTimer?.cancel();
    await Future.wait([
      wsDrained.future,
      controllerDrained.future,
    ], eagerError: true).timeout(_runCompletionTimeout);
    if (pollFutures.isNotEmpty) {
      await Future.wait(
        pollFutures,
        eagerError: true,
      ).timeout(_runCompletionTimeout);
    }
    probe.stop();
    final completedMicros = _nowMicros();

    if (scenario.pollPath != null) {
      final non200 = [
        for (final sample in pollSamples)
          if (sample.statusCode != 200) sample.statusCode,
      ];
      if (pollSamples.isEmpty || non200.isNotEmpty || pollErrors.isNotEmpty) {
        final firstError = pollErrors.isEmpty ? 'none' : pollErrors.first;
        fail(
          '$_controlMarker: poll case ${scenario.name} run=$runIndex '
          'requests=${pollSamples.length} non200=$non200 '
          'errors=${pollErrors.length} firstError=$firstError',
        );
      }
    }

    final missingInput = <int>[];
    final missingController = <int>[];
    final missingWs = <int>[];
    final dispatchMicros = <int>[];
    final controllerNotifyMicros = <int>[];
    final wsObserveMicros = <int>[];
    final wsAfterControllerMicros = <int>[];
    final endToEndMicros = <int>[];
    final endToEndDuringPollMicros = <int>[];
    final endToEndNoPollMicros = <int>[];
    final rawEvents = <Map<String, Object?>>[];
    for (var seq = 0; seq < expectedCount; seq++) {
      final source = sourceBySeq[seq];
      final input = inputBySeq[seq];
      final controller = controllerBySeq[seq];
      final ws = wsBySeq[seq];
      if (input == null) missingInput.add(seq);
      if (controller == null) missingController.add(seq);
      if (ws == null) missingWs.add(seq);
      if (source == null || input == null || controller == null || ws == null) {
        continue;
      }
      dispatchMicros.add(input - source);
      controllerNotifyMicros.add(controller - input);
      wsObserveMicros.add(ws - input);
      wsAfterControllerMicros.add(ws - controller);
      endToEndMicros.add(ws - source);
      final overlapsPoll = pollSamples.any(
        (sample) => sample.startMicros <= ws && sample.endMicros >= source,
      );
      if (overlapsPoll) {
        endToEndDuringPollMicros.add(ws - source);
      } else {
        endToEndNoPollMicros.add(ws - source);
      }
      rawEvents.add({
        'seq': seq,
        'sourceMicros': source,
        'inputMicros': input,
        'controllerMicros': controller,
        'wsMicros': ws,
        'overlapsPoll': overlapsPoll,
      });
    }
    final stall = deliberateStall;
    if (stall != null) {
      final start = stall['startMicros'] as int;
      final end = stall['endMicros'] as int;
      var sourceSamplesDuringStall = 0;
      var queuedDeliveredAfterStall = 0;
      for (final event in rawEvents) {
        final source = event['sourceMicros'] as int;
        final input = event['inputMicros'] as int;
        if (source >= start && source < end) sourceSamplesDuringStall++;
        if (source < end && input > end) queuedDeliveredAfterStall++;
      }
      stall['sourceSamplesDuringStall'] = sourceSamplesDuringStall;
      stall['queuedSamplesDeliveredAfterStall'] = queuedDeliveredAfterStall;
    }

    final flowSeq = expectedCount - 1;
    final flowSample = controllerFlowBySeq[flowSeq];
    final wsFirstPayload = wsPayloadBySeq[flowSeq];
    final pollRaw = <Map<String, Object?>>[
      for (final sample in pollSamples)
        {
          'path': sample.path,
          'startMicros': sample.startMicros,
          'endMicros': sample.endMicros,
          'ms': _msFromMicros(sample.elapsedMicros),
          'status': sample.statusCode,
          'bytes': sample.bodyBytes.length,
          'overlapsProducerWindow':
              sample.startMicros <= lastInputMicros &&
              sample.endMicros >= firstInputMicros,
        },
    ];
    final eventLoop = probe.report();
    if (scenario.stall) {
      if (stall == null) {
        fail(
          '$_controlMarker: deliberate stall did not run case=${scenario.name} '
          'run=$runIndex',
        );
      }
      if ((stall['busyMicros'] as int) < _stallDurationMs * 1000) {
        fail(
          '$_controlMarker: deliberate stall busy ${stall['busyMs']} ms < '
          '$_stallDurationMs ms case=${scenario.name} run=$runIndex',
        );
      }
      if (probe.maxIntervalMicros < _stallDurationMs * 1000) {
        fail(
          '$_controlMarker: event loop probe max interval '
          '${_msFromMicros(probe.maxIntervalMicros)} ms did not observe '
          '$_stallDurationMs ms stall case=${scenario.name} run=$runIndex',
        );
      }
    }

    final pairing = <String, Object?>{
      'expected': expectedCount,
      'inputDelivered': inputBySeq.length,
      'controllerNotified': controllerBySeq.length,
      'wsObserved': wsBySeq.length,
      'faultDroppedWs': droppedFaultSeqs,
      'missingInput': missingInput,
      'missingController': missingController,
      'missingWs': missingWs,
      'unexpectedWsCount': unexpectedWs.length,
    };
    if (_benchmarkFault == _dropWsFault) {
      final detected =
          droppedFaultSeqs.contains(faultDropSeq) &&
          missingWs.contains(faultDropSeq) &&
          missingInput.isEmpty &&
          missingController.isEmpty;
      if (!detected) {
        fail(
          '$_faultMarker: drop_ws_observation was not isolated '
          'case=${scenario.name} run=$runIndex pairing=$pairing',
        );
      }
      fail(
        '$_faultMarker: drop_ws_observation detected missing ws observation '
        'seq=$faultDropSeq case=${scenario.name} run=$runIndex pairing=$pairing',
      );
    }
    if (_benchmarkFault != 'none') {
      fail('$_faultMarker: unknown fault $_benchmarkFault');
    }
    if (missingInput.isNotEmpty ||
        missingController.isNotEmpty ||
        missingWs.isNotEmpty ||
        unexpectedWs.isNotEmpty) {
      fail(
        '$_controlMarker: unpaired scale observations '
        'case=${scenario.name} run=$runIndex pairing=$pairing',
      );
    }

    return {
      'case': scenario.name,
      'run': runIndex,
      'order': orderIndex,
      'pollPath': scenario.pollPath,
      'deliberateStall': stall,
      'runWindow': {
        'firstInputMicros': firstInputMicros,
        'lastInputMicros': lastInputMicros,
        'completedMicros': completedMicros,
      },
      'raw': {
        'producerLagMs': _msList(producerLagMicros),
        'dispatchMs': _msList(dispatchMicros),
        'controllerNotifyMs': _msList(controllerNotifyMicros),
        'wsObserveMs': _msList(wsObserveMicros),
        'wsAfterControllerMs': _msList(wsAfterControllerMicros),
        'endToEndMs': _msList(endToEndMicros),
        'endToEndMsOverlappingPoll': _msList(endToEndDuringPollMicros),
        'endToEndMsNoPollOverlap': _msList(endToEndNoPollMicros),
      },
      'events': rawEvents,
      'eventLoop': eventLoop,
      'pairing': pairing,
      'pollSamples': pollRaw,
      'pollErrors': pollErrors,
      'flowSample': {
        'displayWeightFlow': flowSample?['weightFlow'],
        'controlWeightFlow': flowSample?['controlWeightFlow'],
        'wsPayloadHasControlWeightFlow': wsFirstPayload?.containsKey(
          'controlWeightFlow',
        ),
        'wsPayloadDisplayWeightFlow': wsFirstPayload?['weightFlow'],
      },
    };
  } finally {
    runFinished = true;
    pollTimer?.cancel();
    stallTimer?.cancel();
    probe.stop();
    isolate?.kill(priority: Isolate.immediate);
    receivePort?.close();
    final controllerSubscription = controllerSub;
    if (controllerSubscription != null) {
      try {
        await controllerSubscription.cancel();
      } catch (_) {}
    }
    final wsSubscription = wsSub;
    if (wsSubscription != null) {
      try {
        await wsSubscription.cancel();
      } catch (_) {}
    }
    final socket = channel;
    if (socket != null) {
      try {
        await socket.sink.close().timeout(_closeTimeout);
      } catch (_) {}
    }
  }
}

Map<String, Object?> _summarizeInterplay(List<Map<String, Object?>> runs) {
  final byCase = <String, List<Map<String, Object?>>>{};
  for (final run in runs) {
    final name = run['case'] as String;
    byCase.putIfAbsent(name, () => []).add(run);
  }
  List<double> rawMs(Map<String, Object?> run, String key) => [
    for (final value in (run['raw'] as Map<String, Object?>)[key] as List)
      (value as num).toDouble(),
  ];
  final report = <String, Object?>{};
  for (final entry in byCase.entries) {
    final caseRuns = entry.value;
    final producerLag = <double>[];
    final dispatch = <double>[];
    final controllerNotify = <double>[];
    final wsObserve = <double>[];
    final wsAfterController = <double>[];
    final endToEnd = <double>[];
    final duringPoll = <double>[];
    final noPoll = <double>[];
    final maxIntervals = <double>[];
    final maxLags = <double>[];
    final pollMs = <double>[];
    final pollStatuses = <Object?>[];
    var pollErrors = 0;
    for (final run in caseRuns) {
      producerLag.addAll(rawMs(run, 'producerLagMs'));
      dispatch.addAll(rawMs(run, 'dispatchMs'));
      controllerNotify.addAll(rawMs(run, 'controllerNotifyMs'));
      wsObserve.addAll(rawMs(run, 'wsObserveMs'));
      wsAfterController.addAll(rawMs(run, 'wsAfterControllerMs'));
      endToEnd.addAll(rawMs(run, 'endToEndMs'));
      duringPoll.addAll(rawMs(run, 'endToEndMsOverlappingPoll'));
      noPoll.addAll(rawMs(run, 'endToEndMsNoPollOverlap'));
      final eventLoop = run['eventLoop'] as Map<String, Object?>;
      maxIntervals.add((eventLoop['maxIntervalMs'] as num).toDouble());
      maxLags.add((eventLoop['maxLagMs'] as num).toDouble());
      for (final poll in run['pollSamples'] as List) {
        final sample = poll as Map<String, Object?>;
        pollMs.add((sample['ms'] as num).toDouble());
        pollStatuses.add(sample['status']);
      }
      pollErrors += (run['pollErrors'] as List).length;
    }
    report[entry.key] = {
      'runs': caseRuns.length,
      'producerLagMs': _summarizeMs(producerLag),
      'dispatchMs': _summarizeMs(dispatch),
      'controllerNotifyMs': _summarizeMs(controllerNotify),
      'wsObserveMs': _summarizeMs(wsObserve),
      'wsAfterControllerMs': _summarizeMs(wsAfterController),
      'endToEndMs': _summarizeMs(endToEnd),
      'endToEndMsOverlappingPoll': _summarizeMs(duringPoll),
      'endToEndMsNoPollOverlap': _summarizeMs(noPoll),
      'runEventLoopMaxIntervalMs': _summarizeMs(maxIntervals),
      'runEventLoopMaxLagMs': _summarizeMs(maxLags),
      'pollRequests': pollMs.length,
      'pollMs': _summarizeMs(pollMs),
      'pollStatuses': pollStatuses,
      'pollErrors': pollErrors,
    };
  }
  return report;
}

Future<Map<String, Object?>> _runBenchmark(Directory scratch) async {
  final stack = await _Stack.start(scratch: scratch, name: 'benchmark');
  try {
    final shots = _syntheticShots(
      count: _seedShotCount,
      measurementsPerShot: _measurementsPerShot,
    );
    await _seedShots(stack, shots);
    final seededCount = await stack.storage.countShots();
    if (seededCount != _seedShotCount) {
      throw StateError('seeded $seededCount != $_seedShotCount');
    }
    final etag100 = await _validateBenchmarkRoutes(stack);
    final dataset = {
      'shots': _seedShotCount,
      'measurementsPerShot': _measurementsPerShot,
      'dbBytes': await stack.dbFile.length(),
      'synthetic': true,
    };
    final isolatedStages = <Map<String, Object?>>[];
    for (final limit in [20, 100]) {
      isolatedStages.add(
        await _measureIsolatedStages(
          stack,
          limit,
          _seedShotCount,
          _stageSamples,
        ),
      );
    }
    final httpDelivery = await _measureHttpRoutes(
      stack,
      etag100,
      _stageSamples,
    );

    final interplayRuns = <Map<String, Object?>>[];
    var orderIndex = 0;
    for (var repetition = 0; repetition < _interplayRuns; repetition++) {
      for (var offset = 0; offset < _interplayCases.length; offset++) {
        final scenario =
            _interplayCases[(offset + repetition) % _interplayCases.length];
        interplayRuns.add(
          await _runInterplayCase(
            stack,
            scenario: scenario,
            runIndex: repetition,
            orderIndex: orderIndex,
          ),
        );
        orderIndex++;
      }
    }

    return {
      'benchmark': 'shot_list_polling',
      'synthetic': true,
      'fault': _benchmarkFault,
      'settings': {
        'seedShots': _seedShotCount,
        'measurementsPerShot': _measurementsPerShot,
        'stageSamples': _stageSamples,
        'interplayRuns': _interplayRuns,
        'streamDurationMs': _streamDurationMs,
        'producerIntervalMs': _producerIntervalMs,
        'streamEventCount': _streamEventCount,
        'pollIntervalMs': _pollIntervalMs,
        'pollPolicy': 'single in-flight request per case',
        'interplayOrder': 'rotated across cases each repetition',
        'stallDurationMs': _stallDurationMs,
        'probeIntervalMs': 5,
      },
      'timestampOrigins': {
        'producerSource': 'producer isolate DateTime.now().toUtc() micros',
        'mainInput':
            'main isolate DateTime.now().toUtc() micros on port receive',
        'controllerNotify':
            'main isolate scaleController.weightSnapshot listener micros',
        'wsObservation': 'main isolate WebSocket client stream listener micros',
        'eventLoopProbe': 'main isolate Timer.periodic 5 ms Stopwatch',
        'edge': 'ordered synthetic ScaleSnapshot injected at TestScale stream',
      },
      'dataset': dataset,
      'isolatedStages': isolatedStages,
      'httpDelivery': httpDelivery,
      'interplayRuns': interplayRuns,
      'interplaySummary': _summarizeInterplay(interplayRuns),
    };
  } finally {
    await stack.close();
  }
}

void main() {
  test(
    'shot list routes serve deterministic seeded history over loopback',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'shot_list_polling_route_',
      );
      _Stack? stack;
      try {
        stack = await _Stack.start(scratch: scratch, name: 'route');
        final shots = _syntheticShots(count: 8, measurementsPerShot: 3);
        await _seedShots(stack, shots);

        final latest = await _httpGet(
          stack.client,
          stack.server.port,
          '/api/v1/shots/latest',
        );
        expect(latest.statusCode, 200);
        final latestJson = jsonDecode(latest.body) as Map<String, dynamic>;
        expect(latestJson['id'], _shotId(7));
        expect(latestJson.containsKey('measurements'), isFalse);

        final all = await _httpGet(
          stack.client,
          stack.server.port,
          '/api/v1/shots?limit=20',
        );
        expect(all.statusCode, 200);
        expect(all.etag, isNotNull);
        final allJson = jsonDecode(all.body) as Map<String, dynamic>;
        expect(allJson['total'], 8);
        expect(allJson['limit'], 20);
        expect(allJson['offset'], 0);
        final items = allJson['items'] as List<dynamic>;
        expect([
          for (final item in items) (item as Map<String, dynamic>)['id'],
        ], _expectedShotIds(8, 20));
        for (final item in items) {
          final map = item as Map<String, dynamic>;
          expect(map.containsKey('measurements'), isFalse);
          expect(
            (map['workflow'] as Map<String, dynamic>)['context'],
            isNotNull,
          );
        }

        final limited = await _httpGet(
          stack.client,
          stack.server.port,
          '/api/v1/shots?limit=3',
        );
        expect(limited.statusCode, 200);
        final limitedJson = jsonDecode(limited.body) as Map<String, dynamic>;
        expect(limitedJson['total'], 8);
        expect(limitedJson['limit'], 3);
        expect([
          for (final item in limitedJson['items'] as List<dynamic>)
            (item as Map<String, dynamic>)['id'],
        ], _expectedShotIds(8, 3));

        final conditional = await _httpGet(
          stack.client,
          stack.server.port,
          '/api/v1/shots?limit=20',
          ifNoneMatch: all.etag,
        );
        expect(conditional.statusCode, 304);
        expect(conditional.bodyBytes, isEmpty);
      } finally {
        await stack?.close();
        if (await scratch.exists()) await scratch.delete(recursive: true);
      }
    },
  );

  test('scale websocket forwards display flow and source timestamp', () async {
    final scratch = await Directory.systemTemp.createTemp(
      'shot_list_polling_ws_',
    );
    _Stack? stack;
    IOWebSocketChannel? channel;
    try {
      stack = await _Stack.start(scratch: scratch, name: 'ws');
      channel = _openScaleSocket(stack.server);
      final connected = Completer<void>();
      final observed = Completer<Map<String, dynamic>>();
      final subscription = channel.stream.listen((raw) {
        final decoded = jsonDecode(raw.toString()) as Map<String, dynamic>;
        if (decoded['status'] == 'connected') {
          if (!connected.isCompleted) connected.complete();
          return;
        }
        if (decoded['timestamp'] != null && !observed.isCompleted) {
          observed.complete(decoded);
        }
      });
      try {
        await connected.future.timeout(const Duration(seconds: 5));
        final sourceTime = DateTime.utc(2026, 1, 15, 8, 0, 0, 123, 456);
        stack.scale.emitSnapshot(
          ScaleSnapshot(
            timestamp: sourceTime,
            weight: 50.2,
            batteryLevel: 80,
            timerValue: const Duration(milliseconds: 2500),
            flow: 0.15,
          ),
        );
        final frame = await observed.future.timeout(const Duration(seconds: 5));
        expect(frame['timestamp'], sourceTime.toIso8601String());
        expect(frame['weight'], 50.2);
        expect(frame['weightFlow'], 0.15);
        expect(frame['battery'], 80);
        expect(frame['timerValue'], 2500);
        expect(frame.containsKey('controlWeightFlow'), isFalse);
      } finally {
        await subscription.cancel();
      }
    } finally {
      final socket = channel;
      if (socket != null) {
        await socket.sink.close().timeout(_closeTimeout);
      }
      await stack?.close();
      if (await scratch.exists()) await scratch.delete(recursive: true);
    }
  });

  test(
    'opt-in shot list polling benchmark records stage and delivery distributions',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'shot_list_polling_bench_',
      );
      try {
        final report = await _runBenchmark(scratch);
        final text = const JsonEncoder.withIndent('  ').convert(report);
        // ignore: avoid_print
        print('=== shot list polling benchmark ===\n$text');
      } finally {
        if (await scratch.exists()) await scratch.delete(recursive: true);
      }
    },
    skip: _benchmarkEnabled
        ? null
        : 'opt-in wall-clock benchmark; pass '
              '--dart-define=SHOT_LIST_POLLING_BENCHMARK=1',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
