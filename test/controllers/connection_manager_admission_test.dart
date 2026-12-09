import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/models/scan_report.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_de1.dart';

void main() {
  test(
    'connection admission refuses an explicit connect during restoration',
    () async {
      final admission = DeviceOperationAdmission();
      final de1Controller = De1Controller(
        controller: DeviceController([MockDeviceDiscoveryService()]),
        admission: admission,
      );
      final settings = SettingsController(MockSettingsService());
      await settings.loadSettings();
      final scanner = MockDeviceScanner();
      final manager = ConnectionManager(
        deviceScanner: scanner,
        de1Controller: de1Controller,
        scaleController: ScaleController(admission: admission),
        settingsController: settings,
        admission: admission,
      );
      addTearDown(() async {
        await manager.dispose();
        scanner.dispose();
      });
      final restoration = admission.tryAcquireRestoration().value!;

      final result = await manager.connectMachine(TestDe1());

      expect(result.outcome, ConnectionOutcome.conflict);
      expect(manager.currentStatus.phase, ConnectionPhase.idle);
      admission.release(restoration);
    },
  );
}
