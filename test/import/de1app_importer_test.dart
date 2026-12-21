import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/import/de1app_importer.dart';
import 'package:reaprime/src/import/import_result.dart';
import 'package:reaprime/src/import/parsers/shot_v2_json_parser.dart';
import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_record.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/steam_record.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/shot_event_storage.dart';
import '../helpers/workflow_import_mock_de1.dart';
import 'helpers/synthetic_de1app_history.dart';

var _onCallerIsolate = false;

ParsedShot _parseOnlyOffCallerIsolate(Map<String, dynamic> json) {
  if (_onCallerIsolate) throw StateError('parsed on the calling isolate');
  return ShotV2JsonParser.parse(json);
}

class FakeStorageService implements StorageService {
  final shots = <String, ShotRecord>{};
  final failedIds = <String>{};
  final List<String> _existingIds;
  Workflow? _currentWorkflow;

  FakeStorageService({List<String>? existingIds, this._currentWorkflow})
    : _existingIds = existingIds ?? [];

  @override
  Future<void> storeShot(ShotRecord record) async {
    if (failedIds.contains(record.id)) throw StateError('write failed');
    shots[record.id] = record;
  }

  @override
  Future<List<String>> getShotIds() async =>
      List.unmodifiable({..._existingIds, ...shots.keys});

  @override
  Future<void> updateShot(ShotRecord record) => throw UnimplementedError();
  @override
  Future<void> deleteShot(String id) => throw UnimplementedError();
  @override
  Future<List<ShotRecord>> getAllShots() => throw UnimplementedError();
  @override
  Future<ShotRecord?> getShot(String id) => throw UnimplementedError();
  @override
  Future<void> storeCurrentWorkflow(Workflow workflow) async =>
      _currentWorkflow = workflow;
  @override
  Future<Workflow?> loadCurrentWorkflow() async => _currentWorkflow;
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
  }) => throw UnimplementedError();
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
    bool ascending = false,
  }) => throw UnimplementedError();
  @override
  Future<ShotRecord?> getLatestShot() => throw UnimplementedError();
  @override
  Future<ShotRecord?> getLatestShotMeta() => throw UnimplementedError();

  @override
  Future<void> storeSteam(SteamRecord record) async {}
  @override
  Future<void> updateSteam(SteamRecord record) async {}
  @override
  Future<void> deleteSteam(String id) async {}
  @override
  Future<List<String>> getSteamIds() async => [];
  @override
  Future<List<SteamRecord>> getAllSteams() async => [];
  @override
  Future<SteamRecord?> getSteam(String id) async => null;
  @override
  Future<SteamRecord?> getLatestSteam() async => null;
  @override
  Future<SteamRecord?> getLatestSteamMeta() async => null;
}

class FakeProfileStorageService implements ProfileStorageService {
  final profiles = <String, ProfileRecord>{};

  @override
  Future<void> store(ProfileRecord record) async =>
      profiles[record.id] = record;

  @override
  Future<ProfileRecord?> get(String id) async => profiles[id];

  @override
  Future<void> initialize() async {}

  @override
  Future<List<ProfileRecord>> getAll({Visibility? visibility}) async =>
      profiles.values.toList();

  @override
  Future<void> update(ProfileRecord record) async =>
      profiles[record.id] = record;

  @override
  Future<void> replace(String oldId, ProfileRecord replacement) async {
    profiles[replacement.id] = replacement;
    profiles.remove(oldId);
  }

  @override
  Future<void> delete(String id) async => profiles.remove(id);

  @override
  Future<bool> exists(String id) async => profiles.containsKey(id);

  @override
  Future<List<String>> getAllIds() async => profiles.keys.toList();

  @override
  Future<List<ProfileRecord>> getByParentId(String parentId) async => [];

  @override
  Future<void> storeAll(List<ProfileRecord> records) async {
    for (final r in records) {
      profiles[r.id] = r;
    }
  }

  @override
  Future<void> clear() async => profiles.clear();

  @override
  Future<int> count({Visibility? visibility}) async => profiles.length;
}

class FakeBeanStorageService implements BeanStorageService {
  final beans = <String, Bean>{};
  final batches = <String, BeanBatch>{};
  final failedBeanNames = <String>{};
  final failedBatchBeanNames = <String>{};

  @override
  Future<void> insertBean(Bean bean) async {
    if (failedBeanNames.contains(bean.name)) {
      throw StateError('bean write failed');
    }
    beans[bean.id] = bean;
  }

  @override
  Future<void> insertBatch(BeanBatch batch) async {
    final bean = beans[batch.beanId];
    if (failedBatchBeanNames.contains(bean?.name)) {
      throw StateError('batch write failed');
    }
    batches[batch.id] = batch;
  }

  @override
  Future<List<Bean>> getAllBeans({bool includeArchived = false}) async =>
      beans.values.toList();

  @override
  Stream<List<Bean>> watchAllBeans({bool includeArchived = false}) =>
      throw UnimplementedError();

  @override
  Future<Bean?> getBeanById(String id) async => beans[id];

  @override
  Future<void> updateBean(Bean bean) async => beans[bean.id] = bean;

  @override
  Future<void> deleteBean(String id) async => beans.remove(id);

  @override
  Future<List<BeanBatch>> getAllBatches({bool includeArchived = false}) async =>
      includeArchived
      ? batches.values.toList()
      : batches.values.where((batch) => !batch.archived).toList();

  @override
  Future<List<BeanBatch>> getBatchesForBean(
    String beanId, {
    bool includeArchived = false,
  }) async => batches.values.where((b) => b.beanId == beanId).toList();

  @override
  Stream<List<BeanBatch>> watchBatchesForBean(
    String beanId, {
    bool includeArchived = false,
  }) => throw UnimplementedError();

  @override
  Future<BeanBatch?> getBatchById(String id) async => batches[id];

  @override
  Future<void> updateBatch(BeanBatch batch) async => batches[batch.id] = batch;

  @override
  Future<void> deleteBatch(String id) async => batches.remove(id);

  @override
  Future<void> decrementBatchWeight(String batchId, double amount) =>
      throw UnimplementedError();
}

class FakeGrinderStorageService implements GrinderStorageService {
  final grinders = <String, Grinder>{};
  final failedModels = <String>{};

  @override
  Future<void> insertGrinder(Grinder grinder) async {
    if (failedModels.contains(grinder.model)) {
      throw StateError('grinder write failed');
    }
    grinders[grinder.id] = grinder;
  }

  @override
  Future<List<Grinder>> getAllGrinders({bool includeArchived = false}) async =>
      grinders.values.toList();

  @override
  Stream<List<Grinder>> watchAllGrinders({bool includeArchived = false}) =>
      throw UnimplementedError();

  @override
  Future<Grinder?> getGrinderById(String id) async => grinders[id];

  @override
  Future<void> updateGrinder(Grinder grinder) async =>
      grinders[grinder.id] = grinder;

  @override
  Future<void> deleteGrinder(String id) async => grinders.remove(id);
}

class _GatedStorage extends FakeStorageService {
  final blocked = Completer<void>();
  final gate = Completer<void>();
  var _blocked = false;

  @override
  Future<void> storeShot(ShotRecord record) async {
    if (!_blocked && record.id.startsWith('de1app-')) {
      _blocked = true;
      blocked.complete();
      await gate.future;
    }
    await super.storeShot(record);
  }
}

class _GatedWorkflowStorage extends FakeStorageService {
  _GatedWorkflowStorage({super.currentWorkflow});

  final entered = Completer<void>();
  final release = Completer<void>();
  var _gated = false;

  @override
  Future<void> storeCurrentWorkflow(Workflow workflow) async {
    if (!_gated) {
      _gated = true;
      entered.complete();
      await release.future;
    }
    await super.storeCurrentWorkflow(workflow);
  }
}

class _FailingWorkflowStorage extends FakeStorageService {
  _FailingWorkflowStorage({super.currentWorkflow});

  @override
  Future<void> storeCurrentWorkflow(Workflow workflow) async {
    throw StateError('workflow storage failed');
  }
}

class _ConnectedImport {
  _ConnectedImport({
    required this.storage,
    required this.workflowController,
    required this.de1Controller,
    required this.machine,
    required this.deviceController,
  });

  final FakeStorageService storage;
  final WorkflowController workflowController;
  final De1Controller de1Controller;
  final WorkflowImportMockDe1 machine;
  final DeviceController deviceController;

  Future<void> dispose() async {
    await de1Controller.dispose();
    await machine.dispose();
    deviceController.dispose();
  }
}

De1appImporter makeImporter({
  FakeStorageService? storage,
  PersistenceController? controller,
  FakeProfileStorageService? profileStorage,
  FakeBeanStorageService? beanStorage,
  FakeGrinderStorageService? grinderStorage,
  SettingsController? settingsController,
  WorkflowController? workflowController,
  ParsedShot Function(Map<String, dynamic>) parseV2Shot =
      ShotV2JsonParser.parse,
}) {
  return De1appImporter(
    controller:
        controller ??
        PersistenceController(storageService: storage ?? FakeStorageService()),
    profileStorageService: profileStorage ?? FakeProfileStorageService(),
    beanStorageService: beanStorage ?? FakeBeanStorageService(),
    grinderStorageService: grinderStorage ?? FakeGrinderStorageService(),
    settingsController: settingsController,
    workflowController: workflowController,
    parseV2Shot: parseV2Shot,
  );
}

const _fixturesPath = 'test/fixtures/de1app';

String get _legacyFixture =>
    File('$_fixturesPath/history/20231108T091544.shot').readAsStringSync();

String get _v2Fixture =>
    File('$_fixturesPath/history_v2/20240315T143022.json').readAsStringSync();

String _v2FixtureWithoutMetadata({int? clock}) {
  final json = jsonDecode(_v2Fixture) as Map<String, dynamic>;
  json.remove('meta');
  ((json['app'] as Map<String, dynamic>)['data'] as Map<String, dynamic>)
      .remove('settings');
  if (clock != null) {
    json['clock'] = clock;
    json['timestamp'] = clock;
  }
  return jsonEncode(json);
}

const _legacyClock = 1699432544;

String _v2FixtureWithClock(int clock) {
  final json = jsonDecode(_v2Fixture) as Map<String, dynamic>;
  json['clock'] = clock;
  json['timestamp'] = clock;
  return jsonEncode(json);
}

Future<FakeStorageService> _importLegacyFiles(Map<String, String> files) async {
  final tempDir = await Directory.systemTemp.createTemp('de1app_dupe_');
  try {
    final directory = Directory('${tempDir.path}/history');
    await directory.create();
    for (final entry in files.entries) {
      await File('${directory.path}/${entry.key}').writeAsString(entry.value);
    }

    final storage = FakeStorageService();
    await makeImporter(storage: storage).import(
      ScanResult(
        shotCount: files.length,
        profileCount: 0,
        hasDyeGrinders: false,
        hasSettings: false,
        sourcePath: tempDir.path,
        shotSource: 'legacy',
      ),
    );
    return storage;
  } finally {
    await tempDir.delete(recursive: true);
  }
}

String _legacyWithGrinder(String model) => _legacyFixture.replaceAll(
  'grinder_model {Eureka Mignon}',
  'grinder_model {$model}',
);

Future<FakeStorageService> _importShots({
  String? legacy,
  String? v2,
  String legacyBasename = 'same-basename',
  String v2Basename = 'same-basename',
  DateTime? legacyModified,
  DateTime? v2Modified,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('de1app_merge_');
  try {
    if (legacy != null) {
      final directory = Directory('${tempDir.path}/history');
      await directory.create();
      final file = File('${directory.path}/$legacyBasename.shot');
      await file.writeAsString(legacy);
      if (legacyModified != null) await file.setLastModified(legacyModified);
    }
    if (v2 != null) {
      final directory = Directory('${tempDir.path}/history_v2');
      await directory.create();
      final file = File('${directory.path}/$v2Basename.json');
      await file.writeAsString(v2);
      if (v2Modified != null) await file.setLastModified(v2Modified);
    }

    final storage = FakeStorageService();
    await makeImporter(storage: storage).import(
      ScanResult(
        shotCount: 1,
        profileCount: 0,
        hasDyeGrinders: false,
        hasSettings: false,
        sourcePath: tempDir.path,
        shotSource: 'both',
      ),
    );
    return storage;
  } finally {
    await tempDir.delete(recursive: true);
  }
}

Future<ImportResult> importEntityShots({
  required FakeStorageService storage,
  required FakeBeanStorageService beans,
  required FakeGrinderStorageService grinders,
  List<Map<String, dynamic>> identities = const [{}],
  String? dye,
  WorkflowContext? inputContext,
}) async {
  final directory = await Directory.systemTemp.createTemp('de1app_entities_');
  try {
    await Directory('${directory.path}/history_v2').create();
    final fixture = jsonDecode(
      await File('$_fixturesPath/history_v2/20240315T143022.json')
          .readAsString(),
    ) as Map<String, dynamic>;
    for (var i = 0; i < identities.length; i++) {
      final identity = identities[i];
      final meta = fixture['meta'] as Map<String, dynamic>;
      final shot = {
        ...fixture,
        'clock': 1710510622 + i,
        'app': <String, dynamic>{},
        'meta': {
          ...meta,
          'bean': {...meta['bean'] as Map<String, dynamic>, ...identity},
          'grinder': {
            ...meta['grinder'] as Map<String, dynamic>,
            'model': identity['model'] ?? 'Niche Zero',
          },
        },
      };
      await File('${directory.path}/history_v2/$i.json')
          .writeAsString(jsonEncode(shot));
    }
    if (dye != null) {
      await Directory('${directory.path}/plugins/DYE').create(recursive: true);
      await File('${directory.path}/plugins/DYE/grinders.tdb')
          .writeAsString(dye);
    }
    return await makeImporter(
      storage: storage,
      beanStorage: beans,
      grinderStorage: grinders,
      parseV2Shot: (json) {
        final parsed = ShotV2JsonParser.parse(json);
        if (inputContext == null) return parsed;
        return ParsedShot(
          shot: parsed.shot.copyWith(
            workflow: parsed.shot.workflow.copyWith(context: inputContext),
          ),
          beanBrand: parsed.beanBrand,
          beanType: parsed.beanType,
          beanNotes: parsed.beanNotes,
          roastDate: parsed.roastDate,
          roastLevel: parsed.roastLevel,
          grinderModel: parsed.grinderModel,
          grinderSetting: parsed.grinderSetting,
        );
      },
    ).import(
      ScanResult(
        shotCount: identities.length,
        profileCount: 0,
        hasDyeGrinders: dye != null,
        hasSettings: false,
        sourcePath: directory.path,
        shotSource: 'history_v2',
      ),
    );
  } finally {
    await directory.delete(recursive: true);
  }
}

Future<void> expectResolvedReferences(
  FakeStorageService storage,
  FakeBeanStorageService beans,
  FakeGrinderStorageService grinders,
) async {
  expect(storage.shots, isNotEmpty);
  for (final shot in storage.shots.values) {
    final context = shot.workflow.context!;
    if (context.beanBatchId != null) {
      final batch = await beans.getBatchById(context.beanBatchId!);
      expect(batch, isNotNull, reason: 'unresolved batch on ${shot.id}');
      expect(await beans.getBeanById(batch!.beanId), isNotNull);
    }
    if (context.grinderId != null) {
      expect(
        await grinders.getGrinderById(context.grinderId!),
        isNotNull,
        reason: 'unresolved grinder on ${shot.id}',
      );
    }
  }
}

void main() {
  group('De1appImporter', () {
    group('reconciles stored entity references', () {
      for (final resolved in ['neither', 'batch', 'grinder']) {
        test('replaces stale IDs when $resolved resolves', () async {
          final storage = FakeStorageService();
          final beans = FakeBeanStorageService();
          final grinders = FakeGrinderStorageService();
          const inputContext = WorkflowContext(
            beanBatchId: 'stale-batch',
            grinderId: 'stale-grinder',
            targetDoseWeight: 18,
            targetYield: 36,
            targetWaterVolume: 55,
            grinderModel: 'Original grinder',
            grinderBurrs: 'Original burrs',
            grinderSetting: '12',
            coffeeName: 'Original coffee',
            coffeeRoaster: 'Original roaster',
            finalBeverageType: 'espresso',
            baristaName: 'Barista',
            drinkerName: 'Drinker',
            extras: {'source': 'original'},
          );
          final bean = Bean.create(
            roaster: 'Banibeans',
            name: 'Ethiopia Yirgacheffe',
          );
          final batch = BeanBatch.create(
            beanId: bean.id,
            roastDate: DateTime(2024, 3, 1),
          );
          final grinder = Grinder.create(model: 'Niche Zero');
          if (resolved == 'batch') {
            await beans.insertBean(bean);
            await beans.insertBatch(batch);
          } else {
            beans.failedBatchBeanNames.add(bean.name);
          }
          if (resolved == 'grinder') {
            await grinders.insertGrinder(grinder);
          } else {
            grinders.failedModels.add(grinder.model);
          }
          final result = await importEntityShots(
            storage: storage,
            beans: beans,
            grinders: grinders,
            inputContext: inputContext,
          );
          expect(result.shotsImported, 1);
          expect(result.errors, hasLength(resolved == 'neither' ? 2 : 1));
          final context = storage.shots.values.single.workflow.context!;
          expect(context.beanBatchId, resolved == 'batch' ? batch.id : isNull);
          expect(
            context.grinderId,
            resolved == 'grinder' ? grinder.id : isNull,
          );
          final expected = inputContext.toJson()
            ..remove('beanBatchId')
            ..remove('grinderId');
          if (resolved == 'batch') expected['beanBatchId'] = batch.id;
          if (resolved == 'grinder') expected['grinderId'] = grinder.id;
          expect(context.toJson(), expected);
          await expectResolvedReferences(storage, beans, grinders);
        });
      }

      for (final variant in [
        'exact',
        'incoming whitespace',
        'stored whitespace',
        'case',
      ]) {
        test('reuses persisted IDs for $variant identities', () async {
          final storage = FakeStorageService();
          final beans = FakeBeanStorageService();
          final grinders = FakeGrinderStorageService();
          String value(String text, bool incoming) {
            if (variant == 'case' && incoming) return text.toUpperCase();
            if (variant ==
                (incoming ? 'incoming whitespace' : 'stored whitespace')) {
              return '  $text  ';
            }
            return text;
          }

          final bean = Bean.create(
            roaster: value('Banibeans', false),
            name: value('Ethiopia Yirgacheffe', false),
          );
          final batch = BeanBatch.create(
            beanId: bean.id,
            roastDate: DateTime(2024, 3, 1),
          );
          final grinder = Grinder.create(model: value('Niche Zero', false));
          await beans.insertBean(bean);
          await beans.insertBatch(batch);
          await grinders.insertGrinder(grinder);
          final result = await importEntityShots(
            storage: storage,
            beans: beans,
            grinders: grinders,
            identities: [
              {
                'brand': value('Banibeans', true),
                'type': value('Ethiopia Yirgacheffe', true),
                'model': value('Niche Zero', true),
              },
            ],
          );
          expect(result.errors, isEmpty);
          expect(result.beansCreated, 0);
          expect(result.beansSkipped, 1);
          expect(result.grindersCreated, 0);
          expect(result.grindersSkipped, 1);
          expect(beans.beans, hasLength(1));
          expect(beans.batches, hasLength(1));
          expect(grinders.grinders, hasLength(1));
          final context = storage.shots.values.single.workflow.context!;
          expect(context.beanBatchId, batch.id);
          expect(context.grinderId, grinder.id);
          await expectResolvedReferences(storage, beans, grinders);
        });
      }

      for (final entity in ['Bean', 'BeanBatch', 'Grinder']) {
        test(
          '$entity insert failure is reported without dangling references',
          () async {
            final storage = FakeStorageService();
            final beans = FakeBeanStorageService();
            final grinders = FakeGrinderStorageService();
            if (entity == 'Bean') {
              beans.failedBeanNames.add('Ethiopia Yirgacheffe');
            }
            if (entity == 'BeanBatch') {
              beans.failedBatchBeanNames.add('Ethiopia Yirgacheffe');
            }
            if (entity == 'Grinder') grinders.failedModels.add('Niche Zero');
            final result = await importEntityShots(
              storage: storage,
              beans: beans,
              grinders: grinders,
              identities: [
                {},
                {
                  'brand': 'Other Roaster',
                  'type': 'Other Bean',
                  'model': 'Other Grinder',
                },
              ],
            );
            expect(result.shotsImported, 2);
            final failedContext =
                storage.shots['de1app-1710510622']!.workflow.context!;
            if (entity == 'Grinder') {
              expect(failedContext.grinderId, isNull);
              expect(failedContext.beanBatchId, isNotNull);
            } else {
              expect(failedContext.beanBatchId, isNull);
              expect(failedContext.grinderId, isNotNull);
            }
            final otherContext =
                storage.shots['de1app-1710510623']!.workflow.context!;
            expect(otherContext.beanBatchId, isNotNull);
            expect(otherContext.grinderId, isNotNull);
            await expectResolvedReferences(storage, beans, grinders);
            expect(result.hasErrors, isTrue);
            expect(result.errors, hasLength(1));
            expect(result.errors.single.reason, contains(entity));
            expect(
              result.errors.single.filename,
              contains(
                entity == 'Grinder' ? 'Niche Zero' : 'Ethiopia Yirgacheffe',
              ),
            );
            expect(result.errors.single.details, contains('write failed'));
            if (entity == 'Bean') expect(beans.batches, hasLength(1));
          },
        );
      }

      test(
        'DYE enriches linked grinders and imports DYE-only presets',
        () async {
          final storage = FakeStorageService();
          final beans = FakeBeanStorageService();
          final grinders = FakeGrinderStorageService();
          final result = await importEntityShots(
            storage: storage,
            beans: beans,
            grinders: grinders,
            dye: await File('$_fixturesPath/plugins/DYE/grinders.tdb')
                .readAsString(),
          );
          expect(result.errors, isEmpty);
          final linked = await grinders.getGrinderById(
            storage.shots.values.single.workflow.context!.grinderId!,
          );
          expect(linked!.model, 'Niche Zero');
          expect(linked.settingType, GrinderSettingType.numeric);
          expect(linked.settingSmallStep, 1);
          expect(linked.settingBigStep, 10);
          final preset = grinders.grinders.values.singleWhere(
            (g) => g.model == 'Baratza Encore',
          );
          expect(preset.settingType, GrinderSettingType.preset);
          expect(preset.settingValues, ['Coarse', 'Fine', 'Medium']);
          expect(preset.settingBigStep, 5);
          expect(
            grinders.grinders.values.any((g) => g.model == 'EK43'),
            isTrue,
          );
          await expectResolvedReferences(storage, beans, grinders);
        },
      );
    });

    test('DYE preset merge matches case variants and keeps unmatched shot grinders', () async {
      final storage = FakeStorageService();
      final beans = FakeBeanStorageService();
      final grinders = FakeGrinderStorageService();
      final result = await importEntityShots(
        storage: storage,
        beans: beans,
        grinders: grinders,
        identities: [
          {'model': 'baratza encore'},
          {'model': 'Unknown Grinder'},
        ],
        dye: 'Baratza\\ Encore {is_numeric 0 default Medium big_step 5 values {Coarse Fine Medium}}',
      );
      expect(result.errors, isEmpty);
      expect(grinders.grinders, hasLength(2));
      final context = storage.shots['de1app-1710510622']!.workflow.context!;
      final preset = await grinders.getGrinderById(context.grinderId!);
      expect(preset!.model, 'baratza encore');
      expect(preset.settingType, GrinderSettingType.preset);
      expect(preset.settingValues, ['Coarse', 'Fine', 'Medium']);
      expect(preset.settingBigStep, 5);
      expect(
        grinders.grinders.values.any((g) => g.model == 'Unknown Grinder'),
        isTrue,
      );
      await expectResolvedReferences(storage, beans, grinders);
    });

    group('merges shots that exist in both legacy and v2 form', () {
      final older = DateTime.utc(2024, 1, 1);
      final newer = DateTime.utc(2024, 2, 1);

      test(
        'serial follows shot ID, not filename or metadata precedence',
        () async {
          final legacy = '$_legacyFixture\nmachine {\n\tsn 6262\n}\n';
          for (final basename in ['same-basename', 'renamed']) {
            final storage = await _importShots(
              legacy: legacy,
              v2: _v2FixtureWithClock(_legacyClock),
              v2Basename: basename,
            );
            final shot = storage.shots.values.single;
            expect(shot.workflow.machine?.toJson(), {
              'provenanceStatus': 'captured',
              'serialNumber': '6262',
            });
            expect(shot.workflow.profile.title, 'Best Practice');
            expect(shot.measurements, isNotEmpty);
          }
          final separate = await _importShots(legacy: legacy, v2: _v2Fixture);
          expect(
            separate
                .shots['de1app-$_legacyClock']!
                .workflow
                .machine
                ?.serialNumber,
            '6262',
          );
          expect(
            separate.shots['de1app-1710510622']!.workflow.machine?.toJson(),
            {'provenanceStatus': 'unavailable'},
          );
        },
      );

      test(
        'duplicate legacy clocks cannot credit the matching v2 shot',
        () async {
          final storage = await _importShots(
            legacy: '$_legacyFixture\nmachine {sn 6262}\nclock 1710510622\n',
            v2: _v2Fixture,
          );
          final shot = storage.shots.values.single;
          expect(shot.id, 'de1app-1710510622');
          expect(shot.workflow.profile.title, 'Best Practice');
          expect(shot.workflow.machine?.toJson(), {
            'provenanceStatus': 'unavailable',
          });
        },
      );

      for (final (reason, clock, timestamp) in [
        ('fractional clock', _legacyClock + 0.5, null),
        ('conflicting timestamp', _legacyClock, _legacyClock + 1),
        ('fractional timestamp', _legacyClock, _legacyClock + 0.5),
      ]) {
        test('v2 $reason cannot inherit a legacy serial', () async {
          final json = jsonDecode(_v2Fixture) as Map<String, dynamic>;
          json['clock'] = clock;
          if (timestamp != null) json['timestamp'] = timestamp;
          final storage = await _importShots(
            legacy: '$_legacyFixture\nmachine {sn 6262}\n',
            v2: jsonEncode(json),
          );
          final shot = storage.shots.values.single;
          expect(shot.id, 'de1app-$_legacyClock');
          expect(shot.workflow.profile.title, 'Best Practice');
          expect(shot.workflow.machine?.toJson(), {
            'provenanceStatus': 'unavailable',
          });
        });
      }

      test('the v2 shot supplies the profile', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2FixtureWithClock(_legacyClock),
        );
        final profile = storage.shots.values.single.workflow.profile;
        expect(profile.title, equals('Best Practice'));
        expect(profile.steps.length, equals(2));
      });

      test('a newer legacy file no longer wins', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2FixtureWithClock(_legacyClock),
          legacyModified: newer,
          v2Modified: older,
        );
        expect(
          storage.shots.values.single.workflow.profile.title,
          equals('Best Practice'),
        );
      });

      test('legacy fills metadata the v2 shot lacks', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2FixtureWithoutMetadata(clock: _legacyClock),
        );
        final shot = storage.shots.values.single;
        expect(shot.workflow.context?.grinderModel, equals('Eureka Mignon'));
        expect(shot.workflow.context?.coffeeName, equals('Colombia Huila'));
        expect(shot.workflow.context?.coffeeRoaster, equals('Banibeans'));
        expect(shot.annotations?.actualDoseWeight, equals(18.5));
        expect(shot.annotations?.actualYield, equals(38.0));
        expect(shot.annotations?.enjoyment, equals(8.0));
        expect(
          shot.annotations?.espressoNotes,
          equals('Balanced, good sweetness'),
        );
      });

      test('a gap-filled shot keeps the v2 profile and id', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2FixtureWithoutMetadata(clock: _legacyClock),
        );
        final shot = storage.shots.values.single;
        expect(shot.id, equals('de1app-$_legacyClock'));
        expect(shot.workflow.profile.title, equals('Best Practice'));
        expect(shot.workflow.profile.steps.length, equals(2));
      });

      test('legacy never overwrites metadata the v2 shot has', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2FixtureWithClock(_legacyClock),
          legacyModified: newer,
        );
        final shot = storage.shots.values.single;
        expect(shot.workflow.context?.grinderModel, equals('Niche Zero'));
        expect(
          shot.workflow.context?.coffeeName,
          equals('Ethiopia Yirgacheffe'),
        );
        expect(shot.annotations?.enjoyment, equals(7.5));
      });

      test('an unreadable v2 file falls back to its legacy sibling', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: '{ not json',
        );
        final shot = storage.shots.values.single;
        expect(shot.id, equals('de1app-1699432544'));
        expect(shot.workflow.context?.grinderModel, equals('Eureka Mignon'));
      });

      test(
        'one shot in two formats under different names stores once',
        () async {
          final storage = await _importShots(
            legacy: _legacyFixture,
            legacyBasename: '20231108T091544',
            v2: _v2FixtureWithClock(_legacyClock),
            v2Basename: '20231108T091544-v2',
          );
          expect(storage.shots.keys, equals(['de1app-1699432544']));
          expect(
            storage.shots.values.single.workflow.profile.title,
            equals('Best Practice'),
          );
        },
      );

      test(
        'two legacy files for one shot merge instead of dropping one',
        () async {
          final tempDir = await Directory.systemTemp.createTemp('de1app_dupe_');
          try {
            final directory = Directory('${tempDir.path}/history');
            await directory.create();
            await File('${directory.path}/20231108T091544.shot').writeAsString(
              _legacyFixture.replaceAll(
                'espresso_notes {Balanced, good sweetness}',
                'espresso_notes {}',
              ),
            );
            await File('${directory.path}/renamed-copy.shot').writeAsString(
              _legacyFixture.replaceAll(
                'grinder_model {Eureka Mignon}',
                'grinder_model {}',
              ),
            );

            final storage = FakeStorageService();
            await makeImporter(storage: storage).import(
              ScanResult(
                shotCount: 2,
                profileCount: 0,
                hasDyeGrinders: false,
                hasSettings: false,
                sourcePath: tempDir.path,
                shotSource: 'legacy',
              ),
            );

            expect(storage.shots.keys, equals(['de1app-1699432544']));
            final shot = storage.shots.values.single;
            expect(
              shot.workflow.context?.grinderModel,
              equals('Eureka Mignon'),
            );
            expect(
              shot.annotations?.espressoNotes,
              equals('Balanced, good sweetness'),
            );
          } finally {
            await tempDir.delete(recursive: true);
          }
        },
      );

      test('files sharing a basename but not a clock stay separate', () async {
        final storage = await _importShots(
          legacy: _legacyFixture,
          v2: _v2Fixture,
        );

        expect(
          storage.shots.keys.toSet(),
          equals({'de1app-1699432544', 'de1app-1710510622'}),
        );
        final legacyShot = storage.shots['de1app-1699432544']!;
        final v2Shot = storage.shots['de1app-1710510622']!;
        expect(
          legacyShot.workflow.context?.grinderModel,
          equals('Eureka Mignon'),
        );
        expect(legacyShot.workflow.profile.title, equals('Default'));
        expect(v2Shot.workflow.context?.grinderModel, equals('Niche Zero'));
        expect(v2Shot.workflow.profile.title, equals('Best Practice'));
      });

      test(
        'a basename collision does not leak metadata between shots',
        () async {
          final storage = await _importShots(
            legacy: _legacyFixture,
            v2: _v2FixtureWithoutMetadata(),
          );

          final v2Shot = storage.shots['de1app-1710510622']!;
          expect(v2Shot.workflow.context?.grinderModel, isNull);
          expect(v2Shot.annotations?.espressoNotes, isNull);
        },
      );

      test('conflicting duplicates resolve by filename', () async {
        final first = await _importLegacyFiles({
          'aaa.shot': _legacyWithGrinder('Alpha'),
          'bbb.shot': _legacyWithGrinder('Beta'),
        });
        expect(
          first.shots.values.single.workflow.context?.grinderModel,
          equals('Alpha'),
        );

        final second = await _importLegacyFiles({
          'aaa.shot': _legacyWithGrinder('Beta'),
          'bbb.shot': _legacyWithGrinder('Alpha'),
        });
        expect(
          second.shots.values.single.workflow.context?.grinderModel,
          equals('Beta'),
        );
      });

      test('legacy-only and v2-only shots still import', () async {
        final legacyOnly = await _importShots(legacy: _legacyFixture);
        expect(
          legacyOnly.shots.values.single.workflow.context?.grinderModel,
          equals('Eureka Mignon'),
        );
        final v2Only = await _importShots(v2: _v2Fixture);
        expect(
          v2Only.shots.values.single.workflow.context?.grinderModel,
          equals('Niche Zero'),
        );
      });
    });

    test('profiles keep preferring v2 when legacy profile is newer', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'de1app_profile_merge_',
      );
      try {
        final legacyDirectory = Directory('${tempDir.path}/profiles');
        final v2Directory = Directory('${tempDir.path}/profiles_v2');
        await legacyDirectory.create();
        await v2Directory.create();
        final legacy = await File('$_fixturesPath/profiles/legacy_lever.tcl')
            .copy('${legacyDirectory.path}/same-basename.tcl');
        final v2 = await File('$_fixturesPath/profiles_v2/best_practice.json')
            .copy('${v2Directory.path}/same-basename.json');
        await legacy.setLastModified(DateTime.utc(2024, 2, 1));
        await v2.setLastModified(DateTime.utc(2024, 1, 1));

        final profileStorage = FakeProfileStorageService();
        await makeImporter(profileStorage: profileStorage).import(
          ScanResult(
            shotCount: 0,
            profileCount: 1,
            hasDyeGrinders: false,
            hasSettings: false,
            sourcePath: tempDir.path,
            shotSource: null,
          ),
        );

        expect(
          profileStorage.profiles.values.single.profile.title,
          'Londinium',
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    group('imports shots merged from history and history_v2', () {
      late FakeStorageService storage;
      late ImportResult result;

      setUpAll(() async {
        storage = FakeStorageService();
        final scanResult = ScanResult(
          shotCount: 2,
          profileCount: 2,
          hasDyeGrinders: true,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'both',
        );
        result = await makeImporter(storage: storage).import(scanResult);
      });

      test('imports both the legacy and v2 shot', () {
        expect(result.shotsImported, equals(2));
      });

      test('both shots are stored in storage service', () {
        expect(storage.shots, hasLength(2));
      });

      test('no shots skipped', () {
        expect(result.shotsSkipped, equals(0));
      });
    });

    group('imports profiles merged from profiles and profiles_v2', () {
      late FakeProfileStorageService profileStorage;
      late ImportResult result;

      setUpAll(() async {
        profileStorage = FakeProfileStorageService();
        final scanResult = ScanResult(
          shotCount: 0,
          profileCount: 2,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: null,
        );
        result = await makeImporter(profileStorage: profileStorage)
            .import(scanResult);
      });

      test('imports both the legacy and v2 profile', () {
        expect(result.profilesImported, equals(2));
      });

      test('both profiles are stored in profile storage service', () {
        expect(profileStorage.profiles, hasLength(2));
      });

      test('the legacy .tcl-only profile was parsed and stored', () {
        expect(
          profileStorage.profiles.values.any(
            (record) => record.profile.title == 'Legacy Lever',
          ),
          isTrue,
        );
      });

      test('no profiles skipped', () {
        expect(result.profilesSkipped, equals(0));
      });
    });

    group('creates bean and grinder entities', () {
      late FakeBeanStorageService beanStorage;
      late FakeGrinderStorageService grinderStorage;
      late ImportResult result;

      setUpAll(() async {
        beanStorage = FakeBeanStorageService();
        grinderStorage = FakeGrinderStorageService();
        final scanResult = ScanResult(
          shotCount: 1,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'history_v2',
        );
        result = await makeImporter(
          beanStorage: beanStorage,
          grinderStorage: grinderStorage,
        ).import(scanResult);
      });

      test('creates at least one bean', () {
        expect(result.beansCreated, greaterThan(0));
        expect(beanStorage.beans, isNotEmpty);
      });

      test('creates at least one bean batch', () {
        expect(beanStorage.batches, isNotEmpty);
      });

      test('creates at least one grinder', () {
        expect(result.grindersCreated, greaterThan(0));
        expect(grinderStorage.grinders, isNotEmpty);
      });
    });

    group('skips duplicate shots', () {
      late FakeStorageService storage;
      late ImportResult result;

      setUpAll(() async {
        storage = FakeStorageService(existingIds: ['de1app-1710510622']);
        final scanResult = ScanResult(
          shotCount: 2,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'both',
        );
        result = await makeImporter(storage: storage).import(scanResult);
      });

      test('skips the duplicate shot', () {
        expect(result.shotsSkipped, equals(1));
      });

      test('imports the shot that was not already present', () {
        expect(result.shotsImported, equals(1));
      });

      test('only the new shot is written to storage', () {
        expect(storage.shots, hasLength(1));
        expect(storage.shots.containsKey('de1app-1699432544'), isTrue);
      });
    });

    group('continues on parse errors', () {
      late Directory tempDir;
      late ImportResult result;

      setUpAll(() async {
        tempDir = await Directory.systemTemp.createTemp('de1app_importer_err_');

        final validFile = File(
          '$_fixturesPath/history_v2/20240315T143022.json',
        );
        final historyV2 = Directory('${tempDir.path}/history_v2');
        await historyV2.create();
        await validFile.copy('${tempDir.path}/history_v2/valid.json');

        await File('${tempDir.path}/history_v2/bad.json')
            .writeAsString('THIS IS NOT JSON {{{');

        final scanResult = ScanResult(
          shotCount: 2,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: tempDir.path,
          shotSource: 'history_v2',
        );

        result = await makeImporter().import(scanResult);
      });

      tearDownAll(() async {
        await tempDir.delete(recursive: true);
      });

      test('records an error for the bad file', () {
        expect(result.errors, hasLength(1));
        expect(result.errors.first.filename, equals('bad.json'));
      });

      test('still imports the valid shot', () {
        expect(result.shotsImported, equals(1));
      });
    });

    group('fires progress callbacks', () {
      test('fires shot progress callbacks', () async {
        final progressEvents = <ImportProgress>[];
        final scanResult = ScanResult(
          shotCount: 2,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'both',
        );

        await makeImporter().import(scanResult, onProgress: progressEvents.add);

        final shotEvents = progressEvents.where((e) => e.phase == 'shots');
        expect(shotEvents, isNotEmpty);
        expect(shotEvents.last.current, equals(2));
        expect(shotEvents.last.total, equals(2));
      });

      test('fires profile progress callbacks', () async {
        final progressEvents = <ImportProgress>[];
        final scanResult = ScanResult(
          shotCount: 0,
          profileCount: 2,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: null,
        );

        await makeImporter().import(scanResult, onProgress: progressEvents.add);

        final profileEvents = progressEvents.where(
          (e) => e.phase == 'profiles',
        );
        expect(profileEvents, isNotEmpty);
        expect(profileEvents.last.current, equals(2));
        expect(profileEvents.last.total, equals(2));
      });
    });

    group('parses shot files off the calling isolate', () {
      test('runs the v2 parser on a worker isolate', () async {
        _onCallerIsolate = true;
        addTearDown(() => _onCallerIsolate = false);
        final storage = FakeStorageService();

        final result =
            await makeImporter(
              storage: storage,
              parseV2Shot: _parseOnlyOffCallerIsolate,
            ).import(
              const ScanResult(
                shotCount: 2,
                profileCount: 0,
                hasDyeGrinders: false,
                hasSettings: false,
                sourcePath: _fixturesPath,
                shotSource: 'both',
              ),
            );

        expect(result.errors, isEmpty);
        expect(result.shotsImported, 2);
        expect(storage.shots.keys, contains('de1app-1710510622'));
      });

      test('reports a worker parse failure per file', () async {
        final directory = await Directory.systemTemp.createTemp('de1app_bad');
        addTearDown(() => directory.delete(recursive: true));
        await Directory('${directory.path}/history_v2').create();
        await File('${directory.path}/history_v2/20240101T000000.json')
            .writeAsString('{not json');

        final result = await makeImporter().import(
          ScanResult(
            shotCount: 1,
            profileCount: 0,
            hasDyeGrinders: false,
            hasSettings: false,
            sourcePath: directory.path,
            shotSource: 'history_v2',
          ),
        );

        expect(result.shotsImported, 0);
        expect(result.errors, hasLength(1));
        expect(result.errors.single.filename, '20240101T000000.json');
        expect(result.errors.single.reason, 'Parse error');
      });

      test('reports monotonic progress across many shots', () async {
        final directory = await Directory.systemTemp.createTemp('de1app_many');
        addTearDown(() => directory.delete(recursive: true));
        await writeSyntheticHistory(directory, shotCount: 120, sampleCount: 10);
        final storage = FakeStorageService();
        final progress = <ImportProgress>[];

        final result = await makeImporter(storage: storage).import(
          ScanResult(
            shotCount: 120,
            profileCount: 0,
            hasDyeGrinders: false,
            hasSettings: false,
            sourcePath: directory.path,
            shotSource: 'both',
          ),
          onProgress: progress.add,
        );

        expect(result.errors, isEmpty);
        expect(result.shotsImported, 120);
        expect(storage.shots, hasLength(120));
        for (final phase in ['shots', 'storing shots']) {
          final events = progress.where((e) => e.phase == phase).toList();
          expect(events, isNotEmpty, reason: phase);
          final currents = events.map((e) => e.current).toList();
          expect(currents, orderedEquals([...currents]..sort()), reason: phase);
          expect(events.last.current, 120, reason: phase);
          expect(events.every((e) => e.total == 120), isTrue, reason: phase);
        }
      });

      test(
        'keeps order, merges, links and skips across parse chunks',
        () async {
          final directory = await Directory.systemTemp.createTemp(
            'de1app_chunks',
          );
          addTearDown(() => directory.delete(recursive: true));
          const shotCount = 130;
          const firstClock = 1699432544;
          await writeSyntheticHistory(
            directory,
            shotCount: shotCount,
            sampleCount: 10,
            firstClock: firstClock,
          );
          int clockAt(int index) => firstClock + index * 3600;
          String idAt(int index) => 'de1app-${clockAt(index)}';
          String basenameAt(int clock) {
            final t = DateTime.fromMillisecondsSinceEpoch(
              clock * 1000,
              isUtc: true,
            );
            String two(int v) => v.toString().padLeft(2, '0');
            return '${t.year}${two(t.month)}${two(t.day)}T'
                '${two(t.hour)}${two(t.minute)}${two(t.second)}';
          }

          const mergedIndex = 10;
          final mergedBasename = basenameAt(clockAt(mergedIndex));
          await File('${directory.path}/history/$mergedBasename.shot').delete();
          final mergedV2 = File(
            '${directory.path}/history_v2/$mergedBasename.json',
          );
          final v2Json =
              jsonDecode(await mergedV2.readAsString()) as Map<String, dynamic>;
          ((v2Json['meta'] as Map<String, dynamic>)['shot']
                  as Map<String, dynamic>)
              .remove('tds');
          (((v2Json['app'] as Map<String, dynamic>)['data']
                      as Map<String, dynamic>)['settings']
                  as Map<String, dynamic>)
              .remove('drink_tds');
          await mergedV2.writeAsString(jsonEncode(v2Json));
          await File('${directory.path}/history/20991231T000000.shot')
              .writeAsString(
                syntheticLegacyShot(
                  clockAt(mergedIndex),
                  sampleCount: 10,
                  meta: SyntheticShotMeta.forIndex(mergedIndex),
                ).replaceFirst(
                  '\tdrink_weight {36.0}',
                  '\tdrink_weight {36.0}\n\tdrink_tds {9.5}',
                ),
              );

          final corruptName = '${basenameAt(clockAt(49) + 1)}.shot';
          await File('${directory.path}/history/$corruptName')
              .writeAsString('clock {not a shot');

          const skippedIndexes = {0, 60, 125};
          final storage = FakeStorageService(
            existingIds: [for (final i in skippedIndexes) idAt(i)],
          );
          final beans = FakeBeanStorageService();
          final grinders = FakeGrinderStorageService();

          final result =
              await makeImporter(
                storage: storage,
                beanStorage: beans,
                grinderStorage: grinders,
              ).import(
                ScanResult(
                  shotCount: shotCount + 2,
                  profileCount: 0,
                  hasDyeGrinders: false,
                  hasSettings: false,
                  sourcePath: directory.path,
                  shotSource: 'both',
                ),
              );

          expect(result.errors, hasLength(1));
          expect(result.errors.single.filename, corruptName);
          expect(result.errors.single.reason, 'Parse error');
          expect(result.shotsSkipped, skippedIndexes.length);
          expect(result.shotsImported, shotCount - skippedIndexes.length);
          expect(storage.shots.keys, [
            for (var i = 0; i < shotCount; i++)
              if (!skippedIndexes.contains(i)) idAt(i),
          ]);
          expect(storage.shots.keys, containsAll([idAt(49), idAt(50)]));

          final merged = storage.shots[idAt(mergedIndex)]!;
          expect(merged.annotations?.drinkTds, 9.5);
          expect(merged.annotations?.enjoyment, isNotNull);

          expect(grinders.grinders, hasLength(3));
          expect(beans.beans, hasLength(12));
          for (var i = 0; i < shotCount; i++) {
            if (skippedIndexes.contains(i)) continue;
            final meta = SyntheticShotMeta.forIndex(i);
            final context = storage.shots[idAt(i)]!.workflow.context!;
            expect(context.coffeeRoaster, meta.beanBrand, reason: idAt(i));
            expect(context.coffeeName, meta.beanType, reason: idAt(i));
            expect(
              grinders.grinders[context.grinderId]?.model,
              meta.grinderModel,
              reason: idAt(i),
            );
            final batch = beans.batches[context.beanBatchId]!;
            final bean = beans.beans[batch.beanId]!;
            expect(
              (bean.roaster, bean.name),
              (meta.beanBrand, meta.beanType),
              reason: idAt(i),
            );
          }
        },
      );
    });

    group('merges DYE grinder specs when available', () {
      late FakeGrinderStorageService grinderStorage;
      late ImportResult result;

      setUpAll(() async {
        grinderStorage = FakeGrinderStorageService();
        final scanResult = ScanResult(
          shotCount: 1,
          profileCount: 0,
          hasDyeGrinders: true,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'history_v2',
        );
        result = await makeImporter(grinderStorage: grinderStorage)
            .import(scanResult);
      });

      test('stores grinders after DYE merge', () {
        expect(grinderStorage.grinders, isNotEmpty);
        expect(result.grindersCreated, greaterThan(0));
      });
    });

    group('imports settings from settings.tdb', () {
      late Directory tempDir;
      late FakeStorageService storage;
      late MockSettingsService mockSettingsService;
      late SettingsController settingsController;
      late ImportResult result;

      setUpAll(() async {
        tempDir = await Directory.systemTemp.createTemp(
          'de1app_importer_settings_',
        );

        await File('${tempDir.path}/settings.tdb').writeAsString(
          'scheduler_enable 1\n'
          'scheduler_wake 25200\n'
          'scheduler_sleep 28800\n'
          'keep_scale_on 1\n'
          'screen_saver_delay 30\n'
          'grinder_dose_weight 18.5\n'
          'final_desired_shot_weight_advanced 36.0\n'
          'grinder_model {Niche Zero}\n'
          'grinder_setting 22\n'
          'steam_temperature 155\n'
          'steam_timeout 42\n'
          'steam_max_time 120\n'
          'steam_flow 200\n'
          'water_temperature 80\n'
          'water_volume 200\n'
          'flush_flow 4.5\n'
          'flush_seconds 8\n'
          'smart_battery_charging 2\n',
        );

        final initialWorkflow = Workflow(
          id: 'test-workflow',
          name: 'Default',
          profile: const Profile(
            version: '2',
            title: 'Test Profile',
            notes: '',
            author: 'test',
            beverageType: BeverageType.espresso,
            steps: [],
            targetVolumeCountStart: 0,
            tankTemperature: 0,
          ),
          steamSettings: SteamSettings.defaults().copyWith(
            stopAtTemperature: 62.0,
          ),
          hotWaterData: HotWaterData.defaults(),
          rinseData: RinseData.defaults(),
        );

        storage = FakeStorageService(currentWorkflow: initialWorkflow);
        mockSettingsService = MockSettingsService();
        settingsController = SettingsController(mockSettingsService);
        await settingsController.loadSettings();

        final scanResult = ScanResult(
          shotCount: 0,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: true,
          sourcePath: tempDir.path,
          shotSource: null,
        );

        result = await makeImporter(
          storage: storage,
          settingsController: settingsController,
        ).import(scanResult);
      });

      tearDownAll(() async {
        await tempDir.delete(recursive: true);
      });

      test('returns settingsApplied = true', () {
        expect(result.settingsApplied, isTrue);
      });

      test('sets wake schedule', () {
        final schedules = WakeSchedule.deserializeList(
          settingsController.wakeSchedules,
        );
        expect(schedules, hasLength(1));
        expect(schedules.first.hour, equals(7));
        expect(schedules.first.minute, equals(0));
        expect(schedules.first.enabled, isTrue);
        expect(schedules.first.keepAwakeFor, equals(60));
      });

      test('sets scale power mode to disabled (keep on)', () {
        expect(
          settingsController.scalePowerMode,
          equals(ScalePowerMode.disabled),
        );
      });

      test('sets sleep timeout minutes', () {
        expect(settingsController.sleepTimeoutMinutes, equals(30));
      });

      test('updates workflow context with dose and grinder', () {
        final workflow = storage._currentWorkflow!;
        final ctx = workflow.context!;
        expect(ctx.targetDoseWeight, equals(18.5));
        expect(ctx.targetYield, equals(36.0));
        expect(ctx.grinderModel, equals('Niche Zero'));
        expect(ctx.grinderSetting, equals('22'));
      });

      test('updates workflow steam settings', () {
        final steam = storage._currentWorkflow!.steamSettings;
        expect(steam.targetTemperature, equals(155));
        expect(steam.duration, equals(42));
        expect(steam.flow, equals(2.0));
        expect(steam.stopAtTemperature, equals(62.0));
      });

      test('updates workflow hot water settings', () {
        final water = storage._currentWorkflow!.hotWaterData;
        expect(water.targetTemperature, equals(80));
        expect(water.volume, equals(200));
      });

      test('updates workflow rinse settings', () {
        final rinse = storage._currentWorkflow!.rinseData;
        expect(rinse.flow, equals(4.5));
        expect(rinse.duration, equals(8));
      });

      test('maps smart_battery_charging 2 → highAvailability', () {
        expect(
          settingsController.chargingMode,
          equals(ChargingMode.highAvailability),
        );
      });

      test('has no errors', () {
        expect(result.hasErrors, isFalse);
      });
    });

    group('imports steam settings field by field', () {
      final existingSteam = SteamSettings(
        targetTemperature: 148,
        duration: 33,
        flow: 1.1,
        stopAtTemperature: 62.0,
      );

      Future<(ImportResult, SteamSettings)> importSteam(
        String settingsTdb,
      ) async {
        final tempDir = await Directory.systemTemp.createTemp(
          'de1app_importer_steam_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        await File('${tempDir.path}/settings.tdb').writeAsString(settingsTdb);

        final storage = FakeStorageService(
          currentWorkflow: Workflow(
            id: 'test-workflow',
            name: 'Default',
            profile: const Profile(
              version: '2',
              title: 'Test Profile',
              notes: '',
              author: 'test',
              beverageType: BeverageType.espresso,
              steps: [],
              targetVolumeCountStart: 0,
              tankTemperature: 0,
            ),
            steamSettings: existingSteam.copyWith(),
            hotWaterData: HotWaterData.defaults(),
            rinseData: RinseData.defaults(),
          ),
        );
        final settingsController = SettingsController(MockSettingsService());
        await settingsController.loadSettings();

        final result =
            await makeImporter(
              storage: storage,
              settingsController: settingsController,
            ).import(
              ScanResult(
                shotCount: 0,
                profileCount: 0,
                hasDyeGrinders: false,
                hasSettings: true,
                sourcePath: tempDir.path,
                shotSource: null,
              ),
            );
        return (result, storage._currentWorkflow!.steamSettings);
      }

      test('a backup with only steam_flow imports the flow', () async {
        final (result, steam) = await importSteam('steam_flow 200\n');
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);
        expect(steam.flow, equals(2.0));
        expect(steam.duration, equals(33));
        expect(steam.targetTemperature, equals(148));
        expect(steam.stopAtTemperature, equals(62.0));
      });

      test('steam_timeout 0 imports as 255 seconds', () async {
        final (_, steam) = await importSteam('steam_timeout 0\n');
        expect(steam.duration, equals(255));
        expect(steam.flow, equals(1.1));
      });

      test('steam_max_time alone leaves duration unchanged', () async {
        final (result, steam) = await importSteam('steam_max_time 120\n');
        expect(result.settingsApplied, isFalse);
        expect(steam, equals(existingSteam));
      });

      test('a valid flow is applied when duration is invalid', () async {
        final (_, steam) = await importSteam(
          'steam_timeout abc\nsteam_flow 150\n',
        );
        expect(steam.duration, equals(33));
        expect(steam.flow, equals(1.5));
      });

      test('a valid duration is applied when flow is out of range', () async {
        final (_, steam) = await importSteam(
          'steam_timeout 30\nsteam_flow 300\n',
        );
        expect(steam.duration, equals(30));
        expect(steam.flow, equals(1.1));
      });

      test('out-of-range values preserve existing steam settings', () async {
        final (result, steam) = await importSteam(
          'steam_timeout 256\nsteam_flow 39\nsteam_max_time 120\n',
        );
        expect(result.settingsApplied, isFalse);
        expect(steam, equals(existingSteam));
      });
    });

    group('synchronizes settings.tdb imports with a connected DE1', () {
      late Directory tempDir;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp(
          'de1app_importer_connected_',
        );
      });

      tearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      Future<void> writeSettings(String content) =>
          File('${tempDir.path}/settings.tdb').writeAsString(content);

      ScanResult settingsScan() => ScanResult(
        shotCount: 0,
        profileCount: 0,
        hasDyeGrinders: false,
        hasSettings: true,
        sourcePath: tempDir.path,
        shotSource: null,
      );

      Future<_ConnectedImport> connectedImport({
        FakeStorageService? storage,
        Workflow? initial,
        bool connect = true,
      }) async {
        final baseWorkflow = initial ?? workflowWith();
        final storageService =
            storage ?? FakeStorageService(currentWorkflow: baseWorkflow);
        final workflowController = WorkflowController()
          ..setWorkflow(baseWorkflow);
        final deviceController = DeviceController([
          MockDeviceDiscoveryService(),
        ]);
        await deviceController.initialize();
        final de1Controller = De1Controller(controller: deviceController);
        wireWorkflowImports(workflowController, de1Controller);
        final machine = WorkflowImportMockDe1(initialWorkflow: baseWorkflow);
        if (connect) {
          await connectWorkflowImportDe1(de1Controller, machine);
          machine.clearRecordedWrites();
        }
        final harness = _ConnectedImport(
          storage: storageService,
          workflowController: workflowController,
          de1Controller: de1Controller,
          machine: machine,
          deviceController: deviceController,
        );
        addTearDown(harness.dispose);
        return harness;
      }

      Future<ImportResult> runSettingsImport(_ConnectedImport harness) async {
        final settingsController = SettingsController(MockSettingsService());
        await settingsController.loadSettings();
        return makeImporter(
          storage: harness.storage,
          settingsController: settingsController,
          workflowController: harness.workflowController,
        ).import(settingsScan());
      }

      test('updates an idle connected DE1 for steam, hot water and rinse without reconnect', () async {
        final harness = await connectedImport();
        await writeSettings(
          'steam_temperature 160\n'
          'steam_timeout 42\n'
          'steam_flow 200\n'
          'water_temperature 82\n'
          'water_volume 120\n'
          'flush_flow 4.5\n'
          'flush_seconds 8\n',
        );

        final result = await runSettingsImport(harness);

        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);
        final workflow = harness.workflowController.currentWorkflow;
        expect(workflow.steamSettings.targetTemperature, 160);
        expect(workflow.steamSettings.duration, 42);
        expect(workflow.steamSettings.flow, 2.0);
        expect(workflow.hotWaterData.targetTemperature, 82);
        expect(workflow.hotWaterData.volume, 120);
        expect(workflow.rinseData.duration, 8);
        expect(workflow.rinseData.flow, 4.5);
        expect(harness.storage._currentWorkflow, same(workflow));

        await pumpEventQueue(times: 30);

        final settings = harness.machine.currentShotSettings;
        expect(settings.targetSteamTemp, 160);
        expect(settings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(settings.targetHotWaterTemp, 82);
        expect(settings.targetHotWaterVolume, 120);
        expect(settings.targetHotWaterDuration, 30);
        expect(harness.machine.actualHotWaterFlow, 10.0);
        expect(harness.machine.actualRinseDuration, 8.0);
        expect(harness.machine.actualRinseFlow, 4.5);
        expect(harness.machine.actualRinseTemperature, 90.0);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['hotWaterFlow'], 1);
        expect(harness.machine.writeCounts['flushFlow'], 1);
        expect(harness.machine.writeCounts['flushTimeout'], 1);
        expect(harness.machine.writeCounts['flushTemp'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 2);

        await pumpEventQueue(times: 20);
        expect(harness.machine.writeCounts['steamFlow'], 1);
      });

      test(
        'steam_timeout 0 imports 255 s and writes only the steam group',
        () async {
          final harness = await connectedImport();
          await writeSettings('steam_timeout 0\n');

          final result = await runSettingsImport(harness);
          expect(result.settingsApplied, isTrue);
          expect(result.hasErrors, isFalse);

          await pumpEventQueue(times: 30);

          expect(
            harness.workflowController.currentWorkflow.steamSettings.duration,
            255,
          );
          expect(harness.machine.currentShotSettings.targetSteamDuration, 255);
          expect(harness.machine.currentShotSettings.targetSteamTemp, 150);
          expect(harness.machine.actualSteamFlow, 0.8);
          expect(harness.machine.writeCounts['steamFlow'], 1);
          expect(harness.machine.writeCounts['shotSettings'], 1);
          expect(harness.machine.writeCounts['hotWaterFlow'], isNull);
          expect(harness.machine.writeCounts['flushFlow'], isNull);
          expect(harness.machine.writeCounts['flushTimeout'], isNull);
          expect(harness.machine.writeCounts['flushTemp'], isNull);
        },
      );

      test('writes only the hot-water group for a hot-water change', () async {
        final harness = await connectedImport();
        await writeSettings('water_volume 120\n');

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);

        await pumpEventQueue(times: 30);

        expect(harness.machine.currentShotSettings.targetHotWaterVolume, 120);
        expect(harness.machine.currentShotSettings.targetHotWaterTemp, 75);
        expect(harness.machine.writeCounts['hotWaterFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 1);
        expect(harness.machine.writeCounts['steamFlow'], isNull);
        expect(harness.machine.writeCounts['flushFlow'], isNull);
        expect(harness.machine.writeCounts['flushTimeout'], isNull);
      });

      test('writes only the rinse group for a rinse change', () async {
        final harness = await connectedImport();
        await writeSettings('flush_seconds 8\n');

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);

        await pumpEventQueue(times: 30);

        expect(harness.machine.actualRinseDuration, 8.0);
        expect(harness.machine.actualRinseFlow, 6.0);
        expect(harness.machine.actualRinseTemperature, 90.0);
        expect(harness.machine.writeCounts['flushTimeout'], 1);
        expect(harness.machine.writeCounts['flushFlow'], 1);
        expect(harness.machine.writeCounts['flushTemp'], 1);
        expect(harness.machine.writeCounts['steamFlow'], isNull);
        expect(harness.machine.writeCounts['hotWaterFlow'], isNull);
        expect(harness.machine.writeCounts['shotSettings'], isNull);
      });

      test('unchanged settings import causes no machine writes', () async {
        final harness = await connectedImport();
        await writeSettings(
          'steam_temperature 150\n'
          'steam_timeout 50\n'
          'steam_flow 80\n'
          'water_temperature 75\n'
          'water_volume 50\n'
          'flush_flow 6\n'
          'flush_seconds 10\n',
        );

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);

        await pumpEventQueue(times: 30);

        expect(harness.machine.writes, isEmpty);
      });

      test('context-only settings import causes no machine writes', () async {
        final harness = await connectedImport();
        await writeSettings('grinder_dose_weight 18.5\n');

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);

        await pumpEventQueue(times: 30);

        expect(harness.machine.writes, isEmpty);
        expect(
          harness.workflowController.currentWorkflow.context?.targetDoseWeight,
          18.5,
        );
      });

      test('rejected settings values cause no machine writes', () async {
        final harness = await connectedImport();
        final initialWorkflow = harness.workflowController.currentWorkflow;
        await writeSettings(
          'steam_timeout 256\nsteam_flow 39\nsteam_max_time 120\n',
        );

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isFalse);

        await pumpEventQueue(times: 30);

        expect(harness.machine.writes, isEmpty);
        expect(
          harness.workflowController.currentWorkflow,
          same(initialWorkflow),
        );
      });

      test(
        'storage failure rejects settings and causes no machine writes',
        () async {
          final initial = workflowWith();
          final storage = _FailingWorkflowStorage(currentWorkflow: initial);
          final harness = await connectedImport(
            initial: initial,
            storage: storage,
          );
          await writeSettings('steam_timeout 42\n');

          final result = await runSettingsImport(harness);

          expect(result.settingsApplied, isFalse);
          expect(result.hasErrors, isTrue);
          expect(
            harness.workflowController.currentWorkflow.steamSettings.duration,
            50,
          );

          await pumpEventQueue(times: 30);
          expect(harness.machine.writes, isEmpty);
        },
      );

      test('offline import succeeds and the next connection applies the latest workflow', () async {
        final harness = await connectedImport(connect: false);
        await writeSettings(
          'steam_timeout 42\n'
          'steam_flow 200\n'
          'water_volume 120\n'
          'flush_flow 4.5\n',
        );

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);
        expect(harness.de1Controller.connectedDe1OrNull, isNull);
        expect(harness.machine.writes, isEmpty);

        await connectWorkflowImportDe1(harness.de1Controller, harness.machine);
        await pumpEventQueue(times: 30);

        final settings = harness.machine.currentShotSettings;
        expect(settings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 2.0);
        expect(settings.targetHotWaterVolume, 120);
        expect(harness.machine.actualRinseFlow, 4.5);
      });

      test('machine write failure is logged, import stays successful and reconnect restores latest', () async {
        final records = <LogRecord>[];
        final previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final subscription = Logger.root.onRecord.listen(records.add);
        addTearDown(() {
          subscription.cancel();
          Logger.root.level = previousLevel;
        });

        final initial = workflowWith();
        final harness = await connectedImport(initial: initial);
        harness.machine.failNext('steamFlow');
        await writeSettings('steam_timeout 42\n');

        final result = await runSettingsImport(harness);
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);
        expect(
          harness.workflowController.currentWorkflow.steamSettings.duration,
          42,
        );
        expect(harness.storage._currentWorkflow!.steamSettings.duration, 42);

        await pumpEventQueue(times: 30);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], isNull);
        expect(
          harness.machine.currentShotSettings.targetSteamDuration,
          50,
          reason: 'failed write leaves the machine on its previous value',
        );
        expect(
          records.any(
            (record) =>
                record.loggerName == 'De1Controller' &&
                record.level >= Level.WARNING &&
                (record.error?.toString().contains('Injected') ?? false),
          ),
          isTrue,
          reason: 'the machine write failure must be logged',
        );

        await pumpEventQueue(times: 20);
        expect(
          harness.machine.writeCounts['steamFlow'],
          1,
          reason: 'no unbounded same-link retry after a backend failure',
        );

        harness.machine.setConnectionState(ConnectionState.disconnected);
        await pumpEventQueue(times: 10);
        final replacement = WorkflowImportMockDe1(
          initialWorkflow: initial,
          serialNumber: harness.machine.serialNumber,
          deviceId: harness.machine.deviceId,
        );
        addTearDown(replacement.dispose);
        await connectWorkflowImportDe1(harness.de1Controller, replacement);
        await pumpEventQueue(times: 30);

        expect(replacement.currentShotSettings.targetSteamDuration, 42);
        expect(replacement.actualSteamFlow, 0.8);
      });

      test('partial settings merge onto the live workflow and concurrent edits win over stale import data', () async {
        final initial = workflowWith();
        final storage = _GatedWorkflowStorage(currentWorkflow: initial);
        final harness = await connectedImport(
          initial: initial,
          storage: storage,
        );
        await writeSettings('steam_timeout 42\n');

        final importFuture = runSettingsImport(harness);
        await storage.entered.future.timeout(const Duration(seconds: 2));
        harness.workflowController.updateWorkflow(
          description: 'concurrent edit',
          steamSettings: harness
              .workflowController
              .currentWorkflow
              .steamSettings
              .copyWith(flow: 1.5),
        );
        storage.release.complete();

        final result = await importFuture.timeout(const Duration(seconds: 2));
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);

        await pumpEventQueue(times: 30);

        final latest = harness.workflowController.currentWorkflow;
        expect(latest.description, 'concurrent edit');
        expect(latest.steamSettings.duration, 42);
        expect(latest.steamSettings.flow, 1.5);
        expect(
          harness.storage._currentWorkflow!.description,
          'concurrent edit',
        );
        expect(harness.storage._currentWorkflow!.steamSettings.flow, 1.5);
        expect(harness.machine.currentShotSettings.targetSteamDuration, 42);
        expect(harness.machine.actualSteamFlow, 1.5);
        expect(harness.machine.writeCounts['steamFlow'], 1);
        expect(harness.machine.writeCounts['shotSettings'], 1);
        expect(harness.machine.writeCounts['hotWaterFlow'], isNull);
        expect(harness.machine.writeCounts['flushFlow'], isNull);
      });

      test('same-field concurrent edit during persistence is preserved and not dispatched stale', () async {
        final initial = workflowWith();
        final storage = _GatedWorkflowStorage(currentWorkflow: initial);
        final harness = await connectedImport(
          initial: initial,
          storage: storage,
        );
        await writeSettings('steam_timeout 42\n');

        final importFuture = runSettingsImport(harness);
        await storage.entered.future.timeout(const Duration(seconds: 2));
        harness.workflowController.updateWorkflow(
          description: 'concurrent same-field edit',
          steamSettings: harness
              .workflowController
              .currentWorkflow
              .steamSettings
              .copyWith(duration: 30),
        );
        storage.release.complete();

        final result = await importFuture.timeout(const Duration(seconds: 2));
        expect(result.settingsApplied, isTrue);
        expect(result.hasErrors, isFalse);

        await pumpEventQueue(times: 30);

        final latest = harness.workflowController.currentWorkflow;
        expect(latest.description, 'concurrent same-field edit');
        expect(latest.steamSettings.duration, 30);
        expect(
          harness.storage._currentWorkflow!.description,
          'concurrent same-field edit',
        );
        expect(harness.storage._currentWorkflow!.steamSettings.duration, 30);
        expect(
          harness.machine.currentShotSettings.targetSteamDuration,
          50,
          reason: 'the stale imported duration must not be dispatched',
        );
        expect(
          harness.machine.writtenShotSettings.any(
            (settings) => settings.targetSteamDuration == 42,
          ),
          isFalse,
          reason: 'the stale imported duration must never reach the machine',
        );
        expect(harness.machine.writes, isEmpty);
      });
    });

    group('skips settings when settingsController is null', () {
      late Directory tempDir;
      late ImportResult result;

      setUpAll(() async {
        tempDir = await Directory.systemTemp.createTemp(
          'de1app_importer_nosettings_',
        );
        await File('${tempDir.path}/settings.tdb')
            .writeAsString('keep_scale_on 1\n');

        final scanResult = ScanResult(
          shotCount: 0,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: true,
          sourcePath: tempDir.path,
          shotSource: null,
        );

        result = await makeImporter().import(scanResult);
      });

      tearDownAll(() async {
        await tempDir.delete(recursive: true);
      });

      test('settingsApplied is false', () {
        expect(result.settingsApplied, isFalse);
      });
    });

    group('links shots to bean batch and grinder IDs', () {
      late FakeStorageService storage;
      late FakeBeanStorageService beans;
      late FakeGrinderStorageService grinders;

      setUpAll(() async {
        storage = FakeStorageService();
        beans = FakeBeanStorageService();
        grinders = FakeGrinderStorageService();
        final scanResult = ScanResult(
          shotCount: 2,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: _fixturesPath,
          shotSource: 'both',
        );
        await makeImporter(
          storage: storage,
          beanStorage: beans,
          grinderStorage: grinders,
        ).import(scanResult);
      });

      test(
        'every stored shot has a persisted beanBatchId in workflow context',
        () async {
          expect(storage.shots, hasLength(2));
          for (final shot in storage.shots.values) {
            final context = shot.workflow.context;
            expect(context, isNotNull);
            expect(context!.beanBatchId, isNotNull);
            expect(await beans.getBatchById(context.beanBatchId!), isNotNull);
          }
        },
      );

      test(
        'every stored shot has a persisted grinderId in workflow context',
        () async {
          for (final shot in storage.shots.values) {
            final context = shot.workflow.context;
            expect(context, isNotNull);
            expect(context!.grinderId, isNotNull);
            expect(
              await grinders.getGrinderById(context.grinderId!),
              isNotNull,
            );
          }
        },
      );
    });

    group('notifies imported shots', () {
      late Directory tempDir;
      late ScanResult scanResult;

      setUpAll(() async {
        tempDir = await Directory.systemTemp.createTemp(
          'de1app_importer_events_',
        );
        await Directory('${tempDir.path}/history_v2').create();
        await File('$_fixturesPath/history_v2/20240315T143022.json')
            .copy('${tempDir.path}/history_v2/20240315T143022.json');
        scanResult = ScanResult(
          shotCount: 1,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: tempDir.path,
          shotSource: 'history_v2',
        );
      });

      tearDownAll(() async {
        await tempDir.delete(recursive: true);
      });

      Future<ScanResult> writeShots(int count) async {
        final directory = await Directory.systemTemp.createTemp('de1app_bulk_');
        addTearDown(() => directory.delete(recursive: true));
        await Directory('${directory.path}/history_v2').create();
        final fixture = jsonDecode(
          await File('$_fixturesPath/history_v2/20240315T143022.json')
              .readAsString(),
        ) as Map<String, dynamic>;
        for (var i = 0; i < count; i++) {
          await File('${directory.path}/history_v2/shot-$i.json')
              .writeAsString(jsonEncode({...fixture, 'clock': 1710510622 + i}));
        }
        return ScanResult(
          shotCount: count,
          profileCount: 0,
          hasDyeGrinders: false,
          hasSettings: false,
          sourcePath: directory.path,
          shotSource: 'history_v2',
        );
      }

      ({
        PersistenceController controller,
        List<String> stored,
        List<List<String>> batches,
        int Function() changes,
      })
      recordEvents(FakeStorageService storage) {
        final stored = <String>[];
        final batches = <List<String>>[];
        final controller = PersistenceController(storageService: storage)
          ..onShotStored = stored.add
          ..onShotsImported = batches.add;
        addTearDown(controller.dispose);
        var changes = 0;
        final subscription = controller.shotsChanged.listen((_) => changes++);
        addTearDown(subscription.cancel);
        return (
          controller: controller,
          stored: stored,
          batches: batches,
          changes: () => changes,
        );
      }

      test(
        'bulk import sends one shotsImported batch and one refresh',
        () async {
          final bulkScan = await writeShots(3);
          final events = recordEvents(FakeStorageService());

          final result = await makeImporter(controller: events.controller)
              .import(bulkScan);
          await Future<void>.delayed(Duration.zero);

          expect(result.shotsImported, 3);
          expect(events.stored, isEmpty);
          expect(events.batches, [
            ['de1app-1710510622', 'de1app-1710510623', 'de1app-1710510624'],
          ]);
          expect(events.changes(), 1);
        },
      );

      test('partial failure sends only successfully stored IDs', () async {
        final bulkScan = await writeShots(3);
        final storage = FakeStorageService()
          ..failedIds.add('de1app-1710510623');
        final events = recordEvents(storage);

        final result = await makeImporter(controller: events.controller)
            .import(bulkScan);
        await Future<void>.delayed(Duration.zero);

        expect(result.shotsImported, 2);
        expect(result.shotsSkipped, 0);
        expect(result.errors, hasLength(1));
        expect(result.errors.single.filename, 'de1app-1710510623');
        expect(result.errors.single.reason, 'Storage error');
        expect(storage.shots.keys, ['de1app-1710510622', 'de1app-1710510624']);
        expect(events.stored, isEmpty);
        expect(events.batches, [
          ['de1app-1710510622', 'de1app-1710510624'],
        ]);
        expect(events.changes(), 1);
      });

      test('duplicate skips stay out of the batch', () async {
        final bulkScan = await writeShots(3);
        final storage = FakeStorageService(existingIds: ['de1app-1710510622']);
        final events = recordEvents(storage);

        final result = await makeImporter(controller: events.controller)
            .import(bulkScan);
        await Future<void>.delayed(Duration.zero);

        expect(result.shotsImported, 2);
        expect(result.shotsSkipped, 1);
        expect(result.errors, isEmpty);
        expect(storage.shots.keys, ['de1app-1710510623', 'de1app-1710510624']);
        expect(events.stored, isEmpty);
        expect(events.batches, [
          ['de1app-1710510623', 'de1app-1710510624'],
        ]);
        expect(events.changes(), 1);
      });

      test('interrupted import still sends one batch and retry skips persisted shots', () async {
        final storage = FakeStorageService();
        final events = recordEvents(storage);
        final importer = makeImporter(controller: events.controller);
        final interrupted = StateError('progress interrupted');

        await expectLater(
          importer.import(
            scanResult,
            onProgress: (progress) {
              if (progress.phase == 'storing shots') throw interrupted;
            },
          ),
          throwsA(same(interrupted)),
        );
        await Future<void>.delayed(Duration.zero);

        expect(storage.shots.keys, ['de1app-1710510622']);
        expect(events.stored, isEmpty);
        expect(events.batches, [
          ['de1app-1710510622'],
        ]);
        expect(events.changes(), 1);

        final retry = await importer.import(scanResult);
        await Future<void>.delayed(Duration.zero);

        expect(retry.shotsImported, 0);
        expect(retry.shotsSkipped, 1);
        expect(retry.errors, isEmpty);
        expect(storage.shots.keys, ['de1app-1710510622']);
        expect(events.stored, isEmpty);
        expect(events.batches, [
          ['de1app-1710510622'],
        ]);
        expect(events.changes(), 1);
      });

      test('empty import sends neither event', () async {
        final emptyScan = await writeShots(0);
        final events = recordEvents(FakeStorageService());

        final result = await makeImporter(controller: events.controller)
            .import(emptyScan);
        await Future<void>.delayed(Duration.zero);

        expect(result.shotsImported, 0);
        expect(result.shotsSkipped, 0);
        expect(result.errors, isEmpty);
        expect(events.stored, isEmpty);
        expect(events.batches, isEmpty);
        expect(events.changes(), 0);
      });

      test(
        'emits nothing when every shot is skipped as already present',
        () async {
          final events = recordEvents(
            FakeStorageService(existingIds: ['de1app-1710510622']),
          );

          final result = await makeImporter(controller: events.controller)
              .import(scanResult);
          await Future<void>.delayed(Duration.zero);

          expect(result.shotsSkipped, 1);
          expect(result.shotsImported, 0);
          expect(result.errors, isEmpty);
          expect(events.stored, isEmpty);
          expect(events.batches, isEmpty);
          expect(events.changes(), 0);
        },
      );

      test('emits nothing when every shot fails to store', () async {
        final events = recordEvents(
          FakeStorageService()..failedIds.add('de1app-1710510622'),
        );

        final result = await makeImporter(controller: events.controller)
            .import(scanResult);
        await Future<void>.delayed(Duration.zero);

        expect(result.shotsImported, 0);
        expect(result.errors, hasLength(1));
        expect(events.stored, isEmpty);
        expect(events.batches, isEmpty);
        expect(events.changes(), 0);
      });

      test(
        'a concurrent live shot emits shotStored and stays out of the batch',
        () async {
          final bulkScan = await writeShots(2);
          final storage = _GatedStorage();
          final events = recordEvents(storage);

          final importFuture = makeImporter(controller: events.controller)
              .import(bulkScan);
          await storage.blocked.future;
          await events.controller.persistShot(eventShot(id: 'live-shot'));
          await Future<void>.delayed(Duration.zero);

          expect(events.stored, ['live-shot']);
          expect(events.batches, isEmpty);
          expect(events.changes(), 1);
          expect(storage.shots.keys, ['live-shot']);

          storage.gate.complete();
          final result = await importFuture;
          await Future<void>.delayed(Duration.zero);

          expect(result.shotsImported, 2);
          expect(result.errors, isEmpty);
          expect(events.stored, ['live-shot']);
          expect(events.batches, [
            ['de1app-1710510622', 'de1app-1710510623'],
          ]);
          expect(events.changes(), 2);
          expect(storage.shots.keys, [
            'live-shot',
            'de1app-1710510622',
            'de1app-1710510623',
          ]);
        },
      );

      test('plugin notification failure does not fail the import', () async {
        final events = recordEvents(FakeStorageService());
        events.controller.onShotsImported = (ids) {
          events.batches.add(ids);
          ids.clear();
        };

        final result = await makeImporter(controller: events.controller)
            .import(scanResult);
        await Future<void>.delayed(Duration.zero);

        expect(result.shotsImported, 1);
        expect(result.errors, isEmpty);
        expect(events.stored, isEmpty);
        expect(events.batches.single, ['de1app-1710510622']);
        expect(events.changes(), 1);
      });
    });
  });
}
