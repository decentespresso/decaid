import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_device_sync.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_hash.dart';
import 'package:reaprime/src/models/data/profile_record.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/services/database/database.dart'
    hide ProfileRecord, ShotRecord;
import 'package:reaprime/src/services/storage/drift_bean_storage.dart';
import 'package:reaprime/src/services/storage/drift_profile_storage.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/webserver/shots_handler.dart';
import 'package:reaprime/src/services/webserver/workflow_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/profile_upload_transport.dart';
import '../helpers/test_scale.dart';
import '../helpers/test_scale_controller.dart';

const _knownAssets = {
  'Default1.json': (
    sha: '3337c0c8ef8cd770465dae1c1b0af9abcc2dd3122c2c55c9203b2169409c10b8',
    title: 'Default',
  ),
  'best_practice.json': (
    sha: '4127b75ba184c8c40c064762603aa96bcac78058d4d6db09ce56037997da6b87',
    title: 'Adaptive v2',
  ),
};

class _Rig {
  _Rig._({
    required this.de1Controller,
    required this.workflowController,
    required this.sync,
    required this.handler,
    required this.device,
    required this.ble,
    required this.serial,
  });

  final De1Controller de1Controller;
  final WorkflowController workflowController;
  final WorkflowDeviceSync sync;
  final Handler handler;
  final UnifiedDe1 device;
  final ProfileUploadBleTransport? ble;
  final ProfileUploadSerialTransport? serial;

  List<ProfilePayload> get payloads {
    final bleTransport = ble;
    if (bleTransport != null) return bleProfilePayloads(bleTransport);
    return serialProfilePayloads(serial!);
  }

  Stream<ProfilePayload> get payloadStream =>
      ble?.profilePayloads ?? serial!.profilePayloads;

  int get profileWriteCount =>
      ble?.profileWriteCount ?? serial!.profileWriteCount;

  Future<List<ProfilePayload>> pushViaWorkflow(Profile profile) async {
    final before = payloads.length;
    final uploaded = awaitProfileEnd(payloadStream, profile.steps.length);
    workflowController.updateWorkflow(profile: profile);
    await uploaded;
    return payloads.sublist(before);
  }

  Future<(Response, List<ProfilePayload>)> pushViaRest(Profile profile) async {
    final before = payloads.length;
    final uploaded = awaitProfileEnd(payloadStream, profile.steps.length);
    final response = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/api/v1/machine/profile'),
        body: jsonEncode(profile.toJson()),
        headers: {'content-type': 'application/json'},
      ),
    );
    await uploaded;
    return (response, payloads.sublist(before));
  }

  void dropLink() {
    final bleTransport = ble;
    if (bleTransport != null) {
      bleTransport.emitConnectionState(ConnectionState.disconnected);
    } else {
      serial!.emitConnectionState(ConnectionState.disconnected);
    }
  }

  void restoreLink() {
    final bleTransport = ble;
    if (bleTransport != null) {
      bleTransport.emitConnectionState(ConnectionState.connected);
    } else {
      serial!.emitConnectionState(ConnectionState.connected);
    }
  }

  Future<void> reconnect() async {
    de1Controller.adoptDevice(device);
    await de1Controller.initSettled.firstWhere(
      (generation) => generation != null,
    );
  }

  Future<void> dispose() async {
    sync.dispose();
    await de1Controller.dispose();
    await ble?.dispose();
    await serial?.dispose();
  }
}

Future<_Rig> _rig({
  required String machine,
  required String transport,
  WorkflowController? workflowController,
  void Function(RouterPlus app, De1Controller de1Controller)? extend,
}) async {
  final deviceController = DeviceController([MockDeviceDiscoveryService()]);
  await deviceController.initialize();
  final de1Controller = De1Controller(controller: deviceController);

  ProfileUploadBleTransport? ble;
  ProfileUploadSerialTransport? serial;
  final UnifiedDe1 device;
  if (transport == 'serial') {
    serial = ProfileUploadSerialTransport();
    if (machine == 'bengle') {
      serial.mmrValues[MMRItem.v13Model.address] = 129;
    }
    device = machine == 'bengle'
        ? Bengle(transport: serial)
        : UnifiedDe1(transport: serial);
  } else {
    ble = ProfileUploadBleTransport()
      ..queueDeviceInitResponses(v13Model: machine == 'bengle' ? 129 : 1);
    device = machine == 'bengle'
        ? Bengle(transport: ble)
        : UnifiedDe1(transport: ble);
  }
  de1Controller.adoptDevice(device);
  await device.onConnect();
  await de1Controller.initSettled.firstWhere(
    (generation) => generation != null,
  );

  final settingsController = SettingsController(MockSettingsService());
  await settingsController.loadSettings();
  final workflow = workflowController ?? WorkflowController();
  final app = Router().plus;
  De1Handler(
    controller: de1Controller,
    settingsController: settingsController,
    scaleController: TestScaleController(TestScale()),
    workflowController: workflow,
  ).addRoutes(app);
  extend?.call(app, de1Controller);

  final payloads = ble?.profilePayloads ?? serial!.profilePayloads;
  final onConnectUpload = awaitProfileEnd(
    payloads,
    workflow.currentWorkflow.profile.steps.length,
  );
  final sync = WorkflowDeviceSync(
    workflowController: workflow,
    de1Controller: de1Controller,
    retryDelays: const [Duration.zero],
  );
  await onConnectUpload;

  return _Rig._(
    de1Controller: de1Controller,
    workflowController: workflow,
    sync: sync,
    handler: app.call,
    device: device,
    ble: ble,
    serial: serial,
  );
}

Future<Profile> _bundledProfile(String filename) async {
  final json = jsonDecode(
    await rootBundle.loadString('assets/defaultProfiles/$filename'),
  ) as Map<String, dynamic>;
  return Profile.fromJson(json);
}

double _scale(String machine) => machine == 'bengle' ? 10 : 16;

Map<int, List<int>> _defaults(
  String machine,
  Iterable<int> steps, {
  Map<int, double> authoredRanges = const {},
}) => {
  for (final step in steps)
    step: limiterFrame(
      encodeLimiterByte(uploadDefaultFlowLimit, _scale(machine)),
      encodeLimiterByte(
        authoredRanges[step] ?? uploadDefaultFlowRange,
        _scale(machine),
      ),
    ),
};

Map<int, List<int>> _expectedDefaultMap(String machine) =>
    profileLimiterBaselineEncoding ? {} : _defaults(machine, [2, 3, 4, 5]);

Map<int, List<int>> _expectedAdaptiveMap(String machine) {
  final scale = _scale(machine);
  return {
    if (!profileLimiterBaselineEncoding)
      ..._defaults(machine, [2, 3], authoredRanges: {2: 0.6, 3: 0.6}),
    4: limiterFrame(
      encodeLimiterByte(3.5, scale),
      encodeLimiterByte(0.6, scale),
    ),
    5: limiterFrame(
      encodeLimiterByte(9.5, scale),
      encodeLimiterByte(0.6, scale),
    ),
    6: limiterFrame(
      encodeLimiterByte(9.5, scale),
      encodeLimiterByte(0.6, scale),
    ),
  };
}

Future<String> _getJson(Handler handler, String path) async {
  final response = await handler(
    Request('GET', Uri.parse('http://localhost$path')),
  );
  expect(response.statusCode, 200, reason: 'GET $path');
  return response.readAsString().then((body) => jsonEncode(jsonDecode(body)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final machine in ['de1', 'bengle']) {
    for (final transport in ['ble', 'serial']) {
      test('workflow selection and direct REST encode identical frames for '
          'Default and Adaptive v2 on $machine over $transport', () async {
        final rigs = await Future.wait([
          _rig(machine: machine, transport: transport),
          _rig(machine: machine, transport: transport),
        ]);
        final workflowRig = rigs[0];
        final restRig = rigs[1];
        addTearDown(workflowRig.dispose);
        addTearDown(restRig.dispose);

        final defaults = await _bundledProfile('Default1.json');
        final adaptive = await _bundledProfile('best_practice.json');
        final jsonBefore = {
          defaults.title: jsonEncode(defaults.toJson()),
          adaptive.title: jsonEncode(adaptive.toJson()),
        };

        for (final entry in [
          (defaults, _expectedDefaultMap(machine)),
          (adaptive, _expectedAdaptiveMap(machine)),
        ]) {
          final (profile, expected) = entry;
          final frames = await Future.wait([
            workflowRig.pushViaWorkflow(profile),
            restRig.pushViaRest(profile).then((result) {
              expect(result.$1.statusCode, 200, reason: 'POST machine profile');
              return result.$2;
            }),
          ]);
          final workflowFrames = extensionFramesOf(frames[0]);
          final restFrames = extensionFramesOf(frames[1]);
          expect(
            workflowFrames,
            expected,
            reason: '${profile.title} via workflow on $machine/$transport',
          );
          expect(
            restFrames,
            expected,
            reason: '${profile.title} via REST on $machine/$transport',
          );
          expect(
            restFrames,
            workflowFrames,
            reason: 'both upload paths share one encoder',
          );
          expect(
            jsonEncode(profile.toJson()),
            jsonBefore[profile.title],
            reason: '${profile.title} is not mutated by either upload path',
          );
        }
      });
    }
  }

  test('retry after an upload failure resends the complete defaulted '
      'sequence', () async {
    final rig = await _rig(machine: 'de1', transport: 'ble');
    addTearDown(rig.dispose);
    final defaults = await _bundledProfile('Default1.json');
    final adaptive = await _bundledProfile('best_practice.json');

    final reference = await _rig(machine: 'de1', transport: 'ble');
    addTearDown(reference.dispose);
    final fullSequence = [
      for (final payload in await reference.pushViaWorkflow(defaults))
        '${payload.kind.name}:${payload.bytes.join(",")}',
    ];

    await rig.pushViaWorkflow(adaptive);
    final before = rig.payloads.length;
    rig.ble!.failProfileWriteAt = rig.profileWriteCount + 3;
    final uploaded = awaitProfileEnd(rig.payloadStream, defaults.steps.length);
    rig.workflowController.updateWorkflow(profile: defaults);
    await uploaded;

    expect(
      [
        for (final payload in rig.payloads.sublist(before))
          '${payload.kind.name}:${payload.bytes.join(",")}',
      ],
      [...fullSequence.take(3), ...fullSequence],
      reason: 'the failed attempt leaves only its prefix on the wire',
    );
    expect(
      extensionFramesOf(rig.payloads.sublist(before)),
      _expectedDefaultMap('de1'),
    );
  });

  test(
    'link loss skips the push and the reconnect re-encodes the default',
    () async {
      final rig = await _rig(machine: 'de1', transport: 'ble');
      addTearDown(rig.dispose);
      final defaults = await _bundledProfile('Default1.json');
      final adaptive = await _bundledProfile('best_practice.json');

      expect(
        extensionFramesOf(await rig.pushViaWorkflow(defaults)),
        _expectedDefaultMap('de1'),
      );
      final pushesBeforeDrop = rig.profileWriteCount;

      rig.dropLink();
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
      rig.workflowController.updateWorkflow(profile: adaptive);
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
      expect(
        rig.profileWriteCount,
        pushesBeforeDrop,
        reason: 'no write while the link is down',
      );

      rig.restoreLink();
      final before = rig.payloads.length;
      final uploaded = awaitProfileEnd(
        rig.payloadStream,
        adaptive.steps.length,
      );
      await rig.reconnect();
      await uploaded;
      expect(
        extensionFramesOf(rig.payloads.sublist(before)),
        _expectedAdaptiveMap('de1'),
        reason: 'the reconnect upload applies the default',
      );
    },
  );

  test('serial link loss behaves like BLE for the workflow path', () async {
    final rig = await _rig(machine: 'bengle', transport: 'serial');
    addTearDown(rig.dispose);
    final defaults = await _bundledProfile('Default1.json');
    final writesBeforeDrop = rig.profileWriteCount;

    rig.dropLink();
    for (var i = 0; i < 20; i++) {
      await pumpEventQueue();
    }
    rig.workflowController.updateWorkflow(profile: defaults);
    for (var i = 0; i < 20; i++) {
      await pumpEventQueue();
    }
    expect(
      rig.profileWriteCount,
      writesBeforeDrop,
      reason: 'no write while the link is down',
    );

    rig.restoreLink();
    final before = rig.payloads.length;
    final uploaded = awaitProfileEnd(rig.payloadStream, defaults.steps.length);
    await rig.reconnect();
    await uploaded;
    expect(
      extensionFramesOf(rig.payloads.sublist(before)),
      _expectedDefaultMap('bengle'),
    );
  });

  test('uploading does not rewrite assets, stored profiles, workflows, '
      'hashes or historical shots', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final profileStorage = DriftProfileStorageService(database);
    final profileController = ProfileController(storage: profileStorage);
    final storage = DriftStorageService(database);
    final persistence = PersistenceController(storageService: storage);
    addTearDown(persistence.dispose);

    final workflows = WorkflowController();
    var pendingWorkflowSave = Future<void>.value();
    workflows.addListener(() {
      pendingWorkflowSave = persistence.saveWorkflow(workflows.currentWorkflow);
    });

    void extend(RouterPlus app, De1Controller de1Controller) {
      ProfileHandler(controller: profileController).addRoutes(app);
      WorkflowHandler(
        controller: workflows,
        de1controller: de1Controller,
      ).addRoutes(app);
      ShotsHandler(
        controller: persistence,
        beanStorage: DriftBeanStorageService(database),
      ).addRoutes(app);
    }

    final workflowRig = await _rig(
      machine: 'de1',
      transport: 'ble',
      workflowController: workflows,
      extend: extend,
    );
    final restRig = await _rig(
      machine: 'de1',
      transport: 'ble',
      workflowController: workflows,
      extend: extend,
    );
    addTearDown(workflowRig.dispose);
    addTearDown(restRig.dispose);

    final assetsBefore = {
      for (final filename in _knownAssets.keys)
        filename: await File('assets/defaultProfiles/$filename').readAsBytes(),
    };
    for (final entry in _knownAssets.entries) {
      expect(
        sha256.convert(assetsBefore[entry.key]!).toString(),
        entry.value.sha,
        reason: '${entry.value.title} asset still matches the recorded base',
      );
    }

    final defaults = await _bundledProfile('Default1.json');
    final adaptive = await _bundledProfile('best_practice.json');

    final defaultRecord = ProfileRecord.create(
      profile: defaults,
      isDefault: true,
    );
    final adaptiveRecord = ProfileRecord.create(
      profile: adaptive,
      isDefault: true,
    );
    await profileStorage.store(defaultRecord);
    await profileStorage.store(adaptiveRecord);

    final shot = ShotRecord(
      id: 'authored-shot',
      timestamp: DateTime.utc(2024),
      measurements: const [],
      workflow: workflows.currentWorkflow.copyWith(profile: defaults),
      annotations: const ShotAnnotations(espressoNotes: 'authored'),
    );
    await persistence.persistShot(shot);

    final before = {
      'defaultProfile': await _getJson(
        restRig.handler,
        '/api/v1/profiles/${defaultRecord.id}',
      ),
      'adaptiveProfile': await _getJson(
        restRig.handler,
        '/api/v1/profiles/${adaptiveRecord.id}',
      ),
      'workflow': await _getJson(restRig.handler, '/api/v1/workflow'),
      'shot': await _getJson(restRig.handler, '/api/v1/shots/${shot.id}'),
    };
    await persistence.saveWorkflow(workflows.currentWorkflow);
    final jsonBefore = {
      'default': jsonEncode(defaults.toJson()),
      'adaptive': jsonEncode(adaptive.toJson()),
    };
    final hashesBefore = {
      'default': ProfileHash.calculateAll(defaults).compoundHash,
      'adaptive': ProfileHash.calculateAll(adaptive).compoundHash,
    };
    final limitersBefore = {
      'default': [for (final step in defaults.steps) step.limiter],
      'adaptive': [for (final step in adaptive.steps) step.limiter],
    };

    expect(
      limitersBefore['default'],
      everyElement(isNull),
      reason: 'Default is authored with no limiter on any step',
    );
    expect(
      limitersBefore['adaptive']![2],
      const StepLimiter(value: 0, range: 0.6),
    );
    expect(
      limitersBefore['adaptive']![6],
      const StepLimiter(value: 9.5, range: 0.6),
    );

    final (response, restPayloads) = await restRig.pushViaRest(defaults);
    expect(response.statusCode, 200);
    expect(extensionFramesOf(restPayloads), _expectedDefaultMap('de1'));
    expect(
      await _getJson(restRig.handler, '/api/v1/workflow'),
      before['workflow'],
      reason: 'a direct REST upload does not rewrite the workflow',
    );

    expect(
      extensionFramesOf(await workflowRig.pushViaWorkflow(defaults)),
      _expectedDefaultMap('de1'),
      reason: 'workflow selection applies the same default',
    );
    expect(
      extensionFramesOf(await workflowRig.pushViaWorkflow(adaptive)),
      _expectedAdaptiveMap('de1'),
      reason: 'Adaptive keeps its authored ranges',
    );

    for (final filename in _knownAssets.keys) {
      expect(
        await File('assets/defaultProfiles/$filename').readAsBytes(),
        assetsBefore[filename],
        reason: '${_knownAssets[filename]!.title} asset bytes are unchanged',
      );
    }
    expect(jsonEncode(defaults.toJson()), jsonBefore['default']);
    expect(jsonEncode(adaptive.toJson()), jsonBefore['adaptive']);
    expect(
      ProfileHash.calculateAll(defaults).compoundHash,
      hashesBefore['default'],
    );
    expect(
      ProfileHash.calculateAll(adaptive).compoundHash,
      hashesBefore['adaptive'],
    );
    expect([
      for (final step in defaults.steps) step.limiter,
    ], limitersBefore['default']);
    expect([
      for (final step in adaptive.steps) step.limiter,
    ], limitersBefore['adaptive']);

    expect(
      await _getJson(restRig.handler, '/api/v1/profiles/${defaultRecord.id}'),
      before['defaultProfile'],
      reason: 'GET /api/v1/profiles keeps the authored Default limiters',
    );
    expect(
      await _getJson(restRig.handler, '/api/v1/profiles/${adaptiveRecord.id}'),
      before['adaptiveProfile'],
      reason: 'GET /api/v1/profiles keeps the authored Adaptive limiters',
    );
    expect(
      await _getJson(workflowRig.handler, '/api/v1/workflow'),
      isNot(before['workflow']),
      reason: 'selecting a profile does change the current workflow',
    );
    final workflowAfter = jsonDecode(
      await _getJson(workflowRig.handler, '/api/v1/workflow'),
    ) as Map<String, dynamic>;
    expect(
      (workflowAfter['profile'] as Map<String, dynamic>)['steps'],
      (jsonDecode(jsonBefore['adaptive']!) as Map<String, dynamic>)['steps'],
      reason: 'GET /api/v1/workflow returns the authored Adaptive steps',
    );
    await pendingWorkflowSave;
    final storedWorkflow = (await persistence.loadWorkflow())!;
    expect(storedWorkflow.profile.title, adaptive.title);
    expect(
      [for (final step in storedWorkflow.profile.steps) step.limiter],
      limitersBefore['adaptive'],
      reason: 'the stored workflow keeps the authored limiters',
    );
    expect(
      await _getJson(restRig.handler, '/api/v1/shots/${shot.id}'),
      before['shot'],
      reason: 'the historical shot keeps the authored profile',
    );
    expect(
      identical(workflows.currentWorkflow.profile, adaptive),
      isTrue,
      reason: 'the workflow keeps the authored Profile instance',
    );
  });
}
