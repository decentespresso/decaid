import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/main.dart' as production;
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/grinder_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';

import '../plugins/plugin_test_helpers.dart';

class _FakeSettingsService extends Fake implements SettingsService {}

void main() {
  test('production wiring function validates real constructed seams', () async {
    final admission = DeviceOperationAdmission();
    final deviceController = DeviceController(const []);
    final de1Controller = De1Controller(
      controller: deviceController,
      admission: admission,
    );
    final scaleController = ScaleController(admission: admission);
    final grinderController = GrinderController(admission: admission);
    final auxiliaryScaleRegistry = AuxiliaryScaleRegistry(admission: admission);
    final settingsController = SettingsController(_FakeSettingsService());
    final connectionManager = ConnectionManager(
      deviceScanner: deviceController,
      de1Controller: de1Controller,
      scaleController: scaleController,
      grinderController: grinderController,
      auxiliaryScaleRegistry: auxiliaryScaleRegistry,
      settingsController: settingsController,
      admission: admission,
    );
    final pluginLoaderService = PluginLoaderService(
      kvStore: FakeKeyValueStoreService(),
      admission: admission,
    );
    addTearDown(() async {
      await pluginLoaderService.dispose();
      await connectionManager.dispose();
    });

    expect(
      () => production.assertProductionDeviceOperationWiring(
        admission: admission,
        de1Controller: de1Controller,
        scaleController: scaleController,
        grinderController: grinderController,
        auxiliaryScaleRegistry: auxiliaryScaleRegistry,
        connectionManager: connectionManager,
        pluginLoaderService: pluginLoaderService,
      ),
      returnsNormally,
    );
  });

  test('production startup passes one admission through every device seam', () {
    final source = File('lib/main.dart').readAsStringSync();

    expect(
      source,
      contains('final deviceOperationAdmission = DeviceOperationAdmission();'),
    );
    for (final constructor in [
      'De1Controller(',
      'ScaleController(',
      'GrinderController(',
      'AuxiliaryScaleRegistry(',
      'ConnectionManager(',
      'PluginLoaderService(',
    ]) {
      final start = source.indexOf(constructor);
      expect(start, isNonNegative, reason: 'missing $constructor');
      final end = start + 2500 < source.length ? start + 2500 : source.length;
      final call = source.substring(start, end);
      expect(
        call,
        contains('deviceOperationAdmission'),
        reason: '$constructor is not wired to the shared admission',
      );
    }

    final webServerStart = source.indexOf(
      'apiListener = await startWebServer(',
    );
    expect(webServerStart, isNonNegative);
    final webServerEnd = source.indexOf('\n          );', webServerStart);
    expect(webServerEnd, isNonNegative);
    expect(
      source.substring(webServerStart, webServerEnd),
      contains('pluginService'),
      reason: 'backup/webserver must use the plugin admission owner',
    );
    expect(source, contains('assertProductionDeviceOperationWiring('));
    for (final seam in [
      'de1Controller: de1Controller',
      'scaleController: scaleController',
      'grinderController: grinderController',
      'auxiliaryScaleRegistry: auxiliaryScaleRegistry',
      'connectionManager: connectionManager',
      'pluginLoaderService: pluginService',
    ]) {
      expect(source, contains(seam), reason: 'missing wiring for $seam');
    }
  });
}
