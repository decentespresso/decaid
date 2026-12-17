import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/import/de1app_importer.dart';
import 'package:reaprime/src/import/import_result.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/services/database/database.dart' show AppDatabase;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:reaprime/src/services/storage/drift_bean_storage.dart';
import 'package:reaprime/src/services/storage/drift_grinder_storage.dart';
import 'package:reaprime/src/services/storage/drift_profile_storage.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';

import 'helpers/synthetic_de1app_history.dart';

final _env = Platform.environment;
final _shotCount = int.parse(_env['DE1APP_IMPORT_BENCH_SHOTS'] ?? '40');
final _sampleCount = int.parse(_env['DE1APP_IMPORT_BENCH_SAMPLES'] ?? '200');
final _realSource = _env['DE1APP_IMPORT_BENCH_SOURCE'];
final _reportPath = _env['DE1APP_IMPORT_BENCH_REPORT'];

const _stallThreshold = Duration(milliseconds: 16);
const _probeInterval = Duration(milliseconds: 4);
const _summaryPageSize = 10;

class _Stack {
  final AppDatabase db;
  final DriftStorageService storage;
  final PersistenceController controller;
  final De1appImporter importer;

  _Stack._(this.db, this.storage, this.controller, this.importer);

  static Future<_Stack> open(File file) async {
    final db = AppDatabase(NativeDatabase.createInBackground(file));
    await db.initialize();
    final storage = DriftStorageService(db);
    final controller = PersistenceController(storageService: storage);
    final importer = De1appImporter(
      controller: controller,
      profileStorageService: DriftProfileStorageService(db),
      beanStorageService: DriftBeanStorageService(db),
      grinderStorageService: DriftGrinderStorageService(db),
    );
    return _Stack._(db, storage, controller, importer);
  }
}

class _EventLoopProbe {
  final _gaps = <Duration>[];
  final _watch = Stopwatch();
  Timer? _timer;
  var _last = Duration.zero;

  void start() {
    _watch.start();
    _timer = Timer.periodic(_probeInterval, (_) {
      final now = _watch.elapsed;
      _gaps.add(now - _last - _probeInterval);
      _last = now;
    });
  }

  Map<String, Object> stop() {
    _timer?.cancel();
    final stalls = _gaps.where((g) => g > _stallThreshold).toList();
    final worst = _gaps.fold(Duration.zero, (a, b) => b > a ? b : a);
    final stalled = stalls.fold(Duration.zero, (a, b) => a + b);
    final busy = _gaps
        .where((g) => g > Duration.zero)
        .fold(Duration.zero, (a, b) => a + b);
    return {
      'busyMs': busy.inMicroseconds / 1000,
      'worstStallMs': worst.inMicroseconds / 1000,
      'stallsOver16ms': stalls.length,
      'stalledMs': stalled.inMicroseconds / 1000,
    };
  }
}

class _PhaseClock {
  final _watch = Stopwatch()..start();
  final _ends = <String, Duration>{};
  final _order = <String>[];

  void onProgress(ImportProgress progress) {
    if (!_ends.containsKey(progress.phase)) _order.add(progress.phase);
    _ends[progress.phase] = _watch.elapsed;
  }

  Map<String, double> phasesMs(Duration total) {
    final result = <String, double>{};
    var previous = Duration.zero;
    for (final phase in _order) {
      result[phase] = (_ends[phase]! - previous).inMicroseconds / 1000;
      previous = _ends[phase]!;
    }
    result['after last progress'] = (total - previous).inMicroseconds / 1000;
    return result;
  }
}

Future<Map<String, Object>> _runImport(
  _Stack stack,
  String sourcePath,
  int shotCount, {
  bool refreshSummaries = false,
}) async {
  var shotStoredEvents = 0;
  final batches = <List<String>>[];
  final encodedPages = <String>[];
  Future<void> refresh(List<String> ids) async {
    for (var offset = 0; offset < ids.length; offset += _summaryPageSize) {
      final shots = await stack.storage.getShotsPaginated(
        limit: _summaryPageSize,
        offset: offset,
      );
      encodedPages.add(
        jsonEncode(
          shots.map((shot) => shot.toJsonWithoutMeasurements()).toList(),
        ),
      );
    }
  }

  final pending = <Future<void>>[];
  stack.controller.onShotStored = (_) => shotStoredEvents++;
  stack.controller.onShotsImported = (ids) {
    batches.add(ids);
    if (refreshSummaries) pending.add(refresh(ids));
  };
  final phases = _PhaseClock();
  final probe = _EventLoopProbe()..start();
  final watch = Stopwatch()..start();

  final result = await stack.importer.import(
    ScanResult(
      shotCount: shotCount,
      profileCount: 0,
      hasDyeGrinders: false,
      hasSettings: false,
      sourcePath: sourcePath,
    ),
    onProgress: phases.onProgress,
  );
  final importDone = watch.elapsed;
  await Future.wait(pending);
  final total = watch.elapsed;
  final eventLoop = probe.stop();
  final persistedIds = await stack.storage.getShotIds();
  final summaries = [
    for (final page in encodedPages)
      for (final shot in jsonDecode(page) as List) shot['id'] as String,
  ];
  final pages = encodedPages.length;

  expect(shotStoredEvents, 0);
  expect(batches, hasLength(result.shotsImported == 0 ? 0 : 1));
  expect(persistedIds, hasLength(result.shotsImported));
  if (batches.isNotEmpty) {
    expect(batches.single, hasLength(result.shotsImported));
    expect(batches.single.toSet(), hasLength(result.shotsImported));
    expect(batches.single, unorderedEquals(persistedIds));
  }
  if (refreshSummaries) {
    expect(summaries, hasLength(result.shotsImported));
    expect(pages, (result.shotsImported / _summaryPageSize).ceil());
    if (batches.isNotEmpty) expect(summaries, unorderedEquals(batches.single));
  } else {
    expect(summaries, isEmpty);
    expect(pages, 0);
  }

  return {
    'shotsImported': result.shotsImported,
    'shotsSkipped': result.shotsSkipped,
    'beansCreated': result.beansCreated,
    'grindersCreated': result.grindersCreated,
    'errors': result.errors.length,
    'shotStoredEvents': shotStoredEvents,
    'shotsImportedEvents': batches.length,
    'batchIds': batches.isEmpty ? 0 : batches.single.length,
    'summaryPages': pages,
    'summariesEncoded': summaries.length,
    'importMs': importDone.inMicroseconds / 1000,
    'totalMs': total.inMicroseconds / 1000,
    'phasesMs': phases.phasesMs(importDone),
    'eventLoop': eventLoop,
  };
}

Future<Map<String, Object>> _insertStrategies(
  Directory scratch,
  List<domain.ShotRecord> shots,
) async {
  final mapperWatch = Stopwatch()..start();
  for (final shot in shots) {
    ShotMapper.toCompanion(shot);
  }
  mapperWatch.stop();

  final sequential = await _Stack.open(File('${scratch.path}/sequential.db'));
  final sequentialWatch = Stopwatch()..start();
  for (final shot in shots) {
    await sequential.storage.storeShot(shot);
  }
  sequentialWatch.stop();
  await sequential.db.close();

  final batched = await _Stack.open(File('${scratch.path}/transaction.db'));
  final batchedWatch = Stopwatch()..start();
  await batched.db.transaction(() async {
    for (final shot in shots) {
      await batched.storage.storeShot(shot);
    }
  });
  batchedWatch.stop();
  await batched.db.close();

  double perShot(Stopwatch w) => w.elapsedMicroseconds / 1000 / shots.length;
  return {
    'toCompanionMsPerShot': perShot(mapperWatch),
    'sequentialInsertMsPerShot': perShot(sequentialWatch),
    'singleTransactionInsertMsPerShot': perShot(batchedWatch),
  };
}

String _formatReport(Map<String, Object> report) {
  final buffer = StringBuffer('\n=== de1app import benchmark ===\n');
  void write(Object? value, String indent) {
    if (value is Map) {
      for (final entry in value.entries) {
        if (entry.value is Map) {
          buffer.writeln('$indent${entry.key}:');
          write(entry.value, '$indent  ');
        } else {
          final v = entry.value;
          final text = v is double ? v.toStringAsFixed(2) : '$v';
          buffer.writeln('$indent${entry.key}: $text');
        }
      }
    }
  }

  write(report, '');
  return buffer.toString();
}

Future<void> _requireSourceDirectory(String sourcePath) async {
  if (!await Directory(sourcePath).exists()) {
    throw StateError(
      'de1app import benchmark source is not a directory: $sourcePath',
    );
  }
}

void _requireUsableShots(String sourcePath, Map<String, Object> run) {
  if (run['shotsImported'] == 0) {
    throw StateError(
      'de1app import benchmark source yielded no usable shot: $sourcePath '
      '(${run['errors']} parse errors)',
    );
  }
}

typedef _BenchmarkRun = ({
  Map<String, Object> report,
  Map<String, Object> baseline,
  Map<String, Object> listener,
  int storedShots,
});

Future<_BenchmarkRun> _benchmark(
  Directory scratch,
  String sourcePath,
  Object dataset,
) async {
  await _requireSourceDirectory(sourcePath);

  final baseline = await _Stack.open(File('${scratch.path}/baseline.db'));
  final baselineRun = await _runImport(baseline, sourcePath, _shotCount);
  final imported = await baseline.storage.getAllShots();
  await baseline.db.close();
  _requireUsableShots(sourcePath, baselineRun);

  final withListener = await _Stack.open(File('${scratch.path}/plugin.db'));
  final listenerRun = await _runImport(
    withListener,
    sourcePath,
    _shotCount,
    refreshSummaries: true,
  );
  await withListener.db.close();
  expect(listenerRun['shotsImported'], baselineRun['shotsImported']);
  expect(listenerRun['errors'], baselineRun['errors']);

  return (
    report: <String, Object>{
      'dataset': dataset,
      'importNoListener': baselineRun,
      'importWithBatchSummaryListener': listenerRun,
      'insertStrategies': await _insertStrategies(scratch, imported),
    },
    baseline: baselineRun,
    listener: listenerRun,
    storedShots: imported.length,
  );
}

Future<String> _syntheticSource(Directory scratch, int shotCount) async {
  final source = await Directory('${scratch.path}/de1plus').create();
  await writeSyntheticHistory(
    source,
    shotCount: shotCount,
    sampleCount: _sampleCount,
  );
  return source.path;
}

void main() {
  late Directory scratch;

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('de1app_import_bench');
  });

  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test('records where de1app import time goes', () async {
    final realSource = _realSource;
    final String sourcePath;
    final Object dataset;
    if (realSource != null) {
      sourcePath = realSource;
      dataset = {'source': 'real history folder'};
    } else {
      sourcePath = (await Directory('${scratch.path}/de1plus').create()).path;
      final bytes = await writeSyntheticHistory(
        Directory(sourcePath),
        shotCount: _shotCount,
        sampleCount: _sampleCount,
      );
      dataset = {
        'source': 'synthetic',
        'shots': _shotCount,
        'samplesPerShot': _sampleCount,
        'historyMB': bytes / (1024 * 1024),
      };
    }

    final run = await _benchmark(scratch, sourcePath, dataset);

    // ignore: avoid_print
    print(_formatReport(run.report));
    final reportPath = _reportPath;
    if (reportPath != null) {
      await File(
        reportPath,
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(run.report));
    }

    if (realSource == null) {
      expect(run.baseline['shotsImported'], _shotCount);
      expect(run.baseline['errors'], 0);
      expect(run.baseline['shotStoredEvents'], 0);
      expect(run.baseline['shotsImportedEvents'], 1);
      expect(run.baseline['batchIds'], _shotCount);
      expect(run.baseline['summaryPages'], 0);
      expect(run.listener['shotsImported'], _shotCount);
      expect(run.listener['shotStoredEvents'], 0);
      expect(run.listener['shotsImportedEvents'], 1);
      expect(run.listener['batchIds'], _shotCount);
      expect(
        run.listener['summaryPages'],
        (_shotCount / _summaryPageSize).ceil(),
      );
      expect(run.listener['summariesEncoded'], _shotCount);
    }
    expect(run.storedShots, run.baseline['shotsImported']);
  }, timeout: const Timeout(Duration(minutes: 30)));

  test('a missing source fails before importing', () async {
    final missing = '${scratch.path}/missing';
    await expectLater(
      _benchmark(scratch, missing, const {}),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'de1app import benchmark source is not a directory: $missing',
        ),
      ),
    );
    expect(File('${scratch.path}/baseline.db').existsSync(), isFalse);
  });

  test(
    'a source with no usable shot fails after the baseline import',
    () async {
      final empty = (await Directory('${scratch.path}/empty').create()).path;
      await expectLater(
        _benchmark(scratch, empty, const {}),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'de1app import benchmark source yielded no usable shot: $empty '
                '(0 parse errors)',
          ),
        ),
      );
      expect(File('${scratch.path}/plugin.db').existsSync(), isFalse);
    },
  );

  test('a mixed history runs and reports its parse errors', () async {
    final source = await _syntheticSource(scratch, 3);
    await File('$source/history/20990101T000000.shot')
        .writeAsString('not a de1app shot {');

    final run = await _benchmark(scratch, source, const {});

    expect(run.baseline['shotsImported'], 3);
    expect(run.baseline['errors'], greaterThan(0));
    expect(run.baseline['shotStoredEvents'], 0);
    expect(run.baseline['shotsImportedEvents'], 1);
    expect(run.baseline['batchIds'], 3);
    expect(run.baseline['summaryPages'], 0);
    expect(run.listener['shotsImported'], 3);
    expect(run.listener['shotStoredEvents'], 0);
    expect(run.listener['shotsImportedEvents'], 1);
    expect(run.listener['batchIds'], 3);
    expect(run.listener['summaryPages'], 1);
    expect(run.listener['summariesEncoded'], 3);
    expect(run.storedShots, 3);
  });
}
