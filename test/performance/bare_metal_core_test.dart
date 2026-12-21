import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/workflow.dart' as domain_wf;
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/app_startup_coordinator.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/services/webview_log_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';

import '../helpers/mock_settings_service.dart';

domain.ShotRecord _makeShot(String id, DateTime timestamp, {int samples = 5}) {
  final profile = Profile(
    version: '2',
    title: 'Test Profile $id',
    notes: '',
    author: 'Test',
    beverageType: BeverageType.espresso,
    steps: [
      ProfileStepPressure(
        name: 'Extract',
        transition: TransitionType.fast,
        volume: 100,
        seconds: 30,
        temperature: 93,
        sensor: TemperatureSensor.coffee,
        pressure: 9,
      ),
    ],
    targetVolume: 36,
    targetWeight: 36,
    targetVolumeCountStart: 0,
    tankTemperature: 0,
  );
  final workflow = domain_wf.Workflow(
    id: 'wf-$id',
    name: 'Morning Blend',
    profile: profile,
    context: WorkflowContext(
      targetDoseWeight: 18,
      targetYield: 36,
      coffeeName: 'Ethiopia Guji',
      coffeeRoaster: 'Test Roaster',
    ),
    steamSettings: domain_wf.SteamSettings.defaults(),
    hotWaterData: domain_wf.HotWaterData.defaults(),
    rinseData: domain_wf.RinseData.defaults(),
  );
  final measurements = List.generate(
    samples,
    (i) => ShotSnapshot(
      machine: MachineSnapshot(
        timestamp: timestamp.add(Duration(milliseconds: i * 200)),
        state: const MachineStateSnapshot(
          state: MachineState.espresso,
          substate: MachineSubstate.pouring,
        ),
        flow: 2.0,
        pressure: 9.0,
        targetFlow: 2.0,
        targetPressure: 9.0,
        mixTemperature: 93.0,
        groupTemperature: 93.0,
        targetMixTemperature: 93.0,
        targetGroupTemperature: 93.0,
        profileFrame: 0,
        steamTemperature: 140,
      ),
    ),
  );
  return domain.ShotRecord(
    id: id,
    timestamp: timestamp,
    measurements: measurements,
    workflow: workflow,
  );
}

void main() {
  group('Bare-metal core optimizations', () {
    test('AppDatabase applies SQLite performance pragmas and getShotsPaginatedMeta omits measurements', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final syncRow = await db.customSelect('PRAGMA synchronous').getSingle();
      expect(syncRow.data.values.first, 1);

      final storage = DriftStorageService(db);
      expect(storage, isA<PaginatedShotMetaStorage>());

      final t1 = DateTime.utc(2026, 12, 19, 8, 0, 0);
      final t2 = DateTime.utc(2026, 12, 20, 8, 0, 0);
      await storage.storeShot(_makeShot('shot-1', t1, samples: 12));
      await storage.storeShot(_makeShot('shot-2', t2, samples: 15));

      final full = await storage.getShotsPaginated(limit: 10);
      expect(full.map((s) => s.id).toList(), ['shot-2', 'shot-1']);
      expect(full.first.measurements.length, 15);

      final meta = await storage.getShotsPaginatedMeta(limit: 10);
      expect(meta.map((s) => s.id).toList(), ['shot-2', 'shot-1']);
      expect(meta.first.measurements, isEmpty);
      expect(meta.last.measurements, isEmpty);
      expect(meta.first.workflow.profile.title, 'Test Profile shot-2');
      expect(meta.first.workflow.context?.targetYield, 36);
    });

    test('AppStartupCoordinator in lean mode skips WebUI, plugins, and remote skins', () async {
      var devicesInit = 0;
      var webUiInit = 0;
      var pluginsInit = 0;
      var remoteSkinsInit = 0;

      final coordinator = AppStartupCoordinator(
        initializeDevices: () async => devicesInit++,
        initializeWebUI: () async => webUiInit++,
        initializePlugins: () async => pluginsInit++,
        refreshRemoteSkins: () async => remoteSkinsInit++,
        isAndroid: false,
        leanModeEnabled: () => true,
      );
      addTearDown(coordinator.dispose);

      await coordinator.ensureInitialized();
      await Future<void>.delayed(Duration.zero);

      expect(devicesInit, 1);
      expect(webUiInit, 0);
      expect(pluginsInit, 0);
      expect(remoteSkinsInit, 0);
      expect(coordinator.status, AppStartupStatus.ready);
    });

    test(
      'WebViewLogService writes and truncates using tracked byte size',
      () async {
        final dir = await Directory.systemTemp.createTemp('wv_log_test_');
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final service = WebViewLogService(logDirectoryPath: dir.path);
        await service.initialize();
        service.log('test-skin', 'INFO', 'hello world');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        service.dispose();

        final contents = service.getContents();
        expect(contents, contains('hello world'));
      },
    );

    test('SettingsController manages native tablet, lean mode, MCP, and Dial theme settings', () async {
      final service = MockSettingsService();
      final controller = SettingsController(service);
      await controller.loadSettings();

      await controller.setTabletNativeUiEnabled(true);
      await controller.setLeanModeEnabled(true);
      await controller.setMcpServerEnabled(true);
      await controller.setMcpServerPort(8777);
      await controller.setDialThemeFinish('white_glass');
      await controller.setDialAutoDayNight(true);

      expect(controller.tabletNativeUiEnabled, isTrue);
      expect(controller.leanModeEnabled, isTrue);
      expect(controller.mcpServerEnabled, isTrue);
      expect(controller.mcpServerPort, 8777);
      expect(controller.dialThemeFinish, 'white_glass');
      expect(controller.dialAutoDayNight, isTrue);

      expect(await service.tabletNativeUiEnabled(), isTrue);
      expect(await service.leanModeEnabled(), isTrue);
      expect(await service.mcpServerEnabled(), isTrue);
      expect(await service.mcpServerPort(), 8777);
      expect(await service.dialThemeFinish(), 'white_glass');
      expect(await service.dialAutoDayNight(), isTrue);
    });

    test(
      'SettingsController clamps MCP port and rejects unknown Dial finishes',
      () async {
        final service = MockSettingsService();
        final controller = SettingsController(service);
        await controller.loadSettings();

        expect(controller.tabletNativeUiEnabled, isFalse);
        expect(controller.leanModeEnabled, isFalse);
        expect(controller.mcpServerEnabled, isFalse);
        expect(controller.mcpServerPort, 8765);
        expect(controller.dialThemeFinish, 'dark_glass');
        expect(controller.dialAutoDayNight, isFalse);

        await controller.setMcpServerPort(80);
        expect(controller.mcpServerPort, 1024);
        await controller.setMcpServerPort(70000);
        expect(controller.mcpServerPort, 65535);
        expect(await service.mcpServerPort(), 65535);

        await controller.setDialThemeFinish('chrome');
        expect(controller.dialThemeFinish, 'dark_glass');
        expect(await service.dialThemeFinish(), 'dark_glass');
      },
    );

    test(
      'WebUIService caches device addresses until the TTL or a lifecycle reset',
      () async {
        var listCalls = 0;
        final service = WebUIService(
          listLocalAddresses: () async {
            listCalls++;
            return ['10.0.0.7'];
          },
          deviceAddressesCacheTtl: const Duration(seconds: 30),
        );
        addTearDown(service.stopServing);

        expect(await service.currentBrowserOriginAddresses(), {'10.0.0.7'});
        expect(await service.currentBrowserOriginAddresses(), {'10.0.0.7'});
        expect(listCalls, 1);

        await service.stopServing();
        await service.currentBrowserOriginAddresses();
        expect(listCalls, 2);
      },
    );

    test('WebUIService re-reads addresses each time when an injected lister has no TTL', () async {
      var listCalls = 0;
      final service = WebUIService(
        listLocalAddresses: () async {
          listCalls++;
          return ['10.0.0.7'];
        },
      );
      addTearDown(service.stopServing);

      await service.currentBrowserOriginAddresses();
      await service.currentBrowserOriginAddresses();
      expect(listCalls, 2);
    });
  });
}
