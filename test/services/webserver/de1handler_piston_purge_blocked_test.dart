import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/device/impl/bengle/mock_bengle.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/impl/replay/mock_replay_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/services/simulated_shot_library.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../../helpers/mock_device_discovery_service.dart';
import '../../helpers/mock_settings_service.dart';
import '../../helpers/test_scale.dart';
import '../../helpers/test_scale_controller.dart';

final class _RecordingMockBengle extends MockBengle {
  final List<MachineState> requestedStates = [];

  @override
  Future<void> requestState(MachineState newState) async {
    requestedStates.add(newState);
    await super.requestState(newState);
  }
}

void main() {
  group('REST piston purge is blocked before dispatch', () {
    late Handler handler;
    late De1Controller controller;
    late _RecordingMockBengle machine;

    tearDown(() async {
      await controller.dispose();
    });

    Future<void> wire() async {
      final deviceController = DeviceController([MockDeviceDiscoveryService()]);
      await deviceController.initialize();
      controller = De1Controller(controller: deviceController);
      machine = _RecordingMockBengle();
      controller.adoptDevice(machine);
      await controller.initSettled.firstWhere(
        (generation) => generation != null,
      );

      final settingsController = SettingsController(MockSettingsService());
      await settingsController.loadSettings();
      final de1Handler = De1Handler(
        controller: controller,
        settingsController: settingsController,
        scaleController: TestScaleController(TestScale()),
        workflowController: WorkflowController(),
      );
      final app = Router().plus;
      de1Handler.addRoutes(app);
      handler = app.call;
    }

    test(
      'PUT /api/v1/machine/state/pistonPurge returns 404 without dispatch',
      () async {
        await wire();
        final response = await handler(
          Request(
            'PUT',
            Uri.parse('http://localhost/api/v1/machine/state/pistonPurge'),
          ),
        );

        expect(response.statusCode, 404);
        final body = jsonDecode(await response.readAsString());
        expect(body, isA<Map<String, dynamic>>());
        expect(body.toString(), isNot(contains('#0')));
        expect(body['error'], contains('pistonPurge'));
        expect(machine.requestedStates, isEmpty);
      },
    );

    test(
      'GET /api/v1/machine/capabilities does not advertise pistonPurge',
      () async {
        await wire();
        final response = await handler(
          Request(
            'GET',
            Uri.parse('http://localhost/api/v1/machine/capabilities'),
          ),
        );

        expect(response.statusCode, 200);
        final body = jsonDecode(await response.readAsString());
        final capabilities = (body['capabilities'] as List).cast<String>();
        expect(capabilities, isNot(contains('pistonPurge')));
        expect(capabilities, [
          'cupWarmer',
          'integratedScale',
          'stopAtWeight',
          'ledStrip',
          'scaleCalibration',
          'preheat',
          'wakeSchedule',
        ]);
      },
    );
  });

  group('Simulators reject typed pistonPurge without mutation', () {
    test('MockDe1 rejects pistonPurge', () async {
      final machine = MockDe1();
      await expectLater(
        machine.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      await machine.dispose();
    });

    test('MockReplayDe1 rejects pistonPurge before replay mutation', () async {
      final machine = MockReplayDe1(library: SimulatedShotLibrary());
      await expectLater(
        machine.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      await machine.dispose();
    });

    test('MockBengle inherits the rejection', () async {
      final machine = MockBengle();
      await expectLater(
        machine.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      await machine.dispose();
    });
  });
}
