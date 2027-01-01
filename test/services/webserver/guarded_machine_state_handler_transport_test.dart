import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/device.dart' show ConnectionState;
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/mock_device_discovery_service.dart';
import '../../helpers/mock_settings_service.dart';
import '../../helpers/test_scale.dart';

final class _CancelBeforeDispatchTransport extends FakeBleTransport {
  Object? cancelGuardedWrites;
  Object? cancelGuardedWritesAfterDispatch;
  bool reportDisconnected = false;

  @override
  Stream<ConnectionState> get connectionState => reportDisconnected
      ? Stream.value(ConnectionState.disconnected)
      : super.connectionState;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    final cancel = cancelGuardedWrites;
    if (cancel != null) throw cancel;
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
    final postDispatchCancel = cancelGuardedWritesAfterDispatch;
    if (postDispatchCancel != null) {
      cancelGuardedWritesAfterDispatch = null;
      throw postDispatchCancel;
    }
  }
}

void main() {
  late _CancelBeforeDispatchTransport transport;
  late UnifiedDe1 machine;
  late De1Controller controller;
  late ScaleController scales;
  late SettingsController settings;
  late Handler handler;
  late StreamSubscription<MachineSnapshot> snapshots;
  late TestScale brewingScale;

  setUp(() async {
    transport = _CancelBeforeDispatchTransport()..queueOnConnectResponses();
    machine = UnifiedDe1(transport: transport);
    await machine.onConnect();
    final devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    controller = De1Controller(controller: devices);
    controller.adoptDevice(machine);
    snapshots = machine.currentSnapshot.listen((_) {});
    transport.emitNotification(Endpoint.stateInfo, [
      De1StateEnum.fromMachineState(MachineState.idle).hexValue,
      0,
    ]);
    transport.emitNotification(Endpoint.shotSample, List.filled(19, 0));
    await pumpEventQueue();

    scales = ScaleController();
    brewingScale = TestScale(deviceId: 'brew-scale');
    await scales.connectToScale(brewingScale);
    settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    final de1Handler = De1Handler(
      controller: controller,
      settingsController: settings,
      scaleController: scales,
      workflowController: WorkflowController(),
    );
    final app = Router().plus;
    de1Handler.addRoutes(app);
    ScaleHandler(
      controller: scales,
      auxiliaryScaleRegistry: AuxiliaryScaleRegistry(),
      de1Controller: controller,
      settingsController: settings,
    ).addRoutes(app);
    handler = app.call;
  });

  tearDown(() async {
    await snapshots.cancel();
    scales.dispose();
    brewingScale.dispose();
    await controller.dispose();
    await machine.dispose();
    await transport.dispose();
  });

  Future<Map<String, dynamic>> guardedStartBody() async {
    final state = await handler(
      Request('GET', Uri.parse('http://localhost/api/v1/machine/state')),
    );
    final stateJson = jsonDecode(await state.readAsString());
    final connections = await handler(
      Request('GET', Uri.parse('http://localhost/api/v1/scale/connections')),
    );
    final primary =
        (jsonDecode(await connections.readAsString())
                as Map<String, dynamic>)['primary']
            as Map<String, dynamic>;
    return {
      'guarded': true,
      'expectedMachineId': stateJson['deviceId'],
      'expectedMachineGeneration': stateJson['connectionGeneration'],
      'expectedState': 'idle',
      'requireInactiveGhc': true,
      'sourceScale': {
        'role': 'primary',
        'deviceId': primary['deviceId'],
        'connectionId': primary['connectionId'],
        'selectionId': primary['selectionId'],
      },
    };
  }

  Iterable<FakeBleWrite> requestedStateWrites() => transport.writes.where(
    (write) => write.characteristicUUID == Endpoint.requestedState.uuid,
  );

  test(
    'a guarded start is accepted while the transport does not cancel',
    () async {
      final response = await handler(
        Request(
          'PUT',
          Uri.parse('http://localhost/api/v1/machine/state/espresso'),
          body: jsonEncode(await guardedStartBody()),
        ),
      );

      expect(response.statusCode, 200);
      expect(requestedStateWrites(), hasLength(1));
    },
  );

  test('a transport guard cancellation before dispatch returns 409 guarded_action_rejected', () async {
    final errors = <Object>[
      const BleGuardedWriteCancelledException(
        'GATT write cancelled at transport dispatch',
      ),
      const SerialGuardedWriteCancelledException(
        'serial transport session changed before dispatch',
      ),
    ];
    for (final error in errors) {
      transport.cancelGuardedWrites = error;

      final response = await handler(
        Request(
          'PUT',
          Uri.parse('http://localhost/api/v1/machine/state/espresso'),
          body: jsonEncode(await guardedStartBody()),
        ),
      );
      final captured = await response.readAsString();

      expect(response.statusCode, 409, reason: '$error');
      final body = jsonDecode(captured);
      expect(body, {
        'error': 'Guarded machine action rejected',
        'type': 'guarded_action_rejected',
        'reason': 'stale_precondition',
      }, reason: '$error');
      expect(requestedStateWrites(), isEmpty, reason: '$error');
    }
  });

  test(
    'a pre-dispatch disconnect returns 409 guarded_action_rejected',
    () async {
      final body = await guardedStartBody();
      transport.reportDisconnected = true;

      final response = await handler(
        Request(
          'PUT',
          Uri.parse('http://localhost/api/v1/machine/state/espresso'),
          body: jsonEncode(body),
        ),
      );
      final captured = await response.readAsString();

      expect(response.statusCode, 409);
      expect(jsonDecode(captured), {
        'error': 'Guarded machine action rejected',
        'type': 'guarded_action_rejected',
        'reason': 'stale_precondition',
      });
      expect(requestedStateWrites(), isEmpty);
    },
  );

  test(
    'post-dispatch typed transport cancellations are not mapped to guarded 409',
    () async {
      final errors = <Object>[
        const BleGuardedWriteCancelledException(
          'GATT write cancelled after dispatch',
        ),
        const SerialGuardedWriteCancelledException(
          'serial session changed after dispatch',
        ),
      ];
      for (final error in errors) {
        transport.writes.clear();
        transport.cancelGuardedWritesAfterDispatch = error;
        final response = await handler(
          Request(
            'PUT',
            Uri.parse('http://localhost/api/v1/machine/state/espresso'),
            body: jsonEncode(await guardedStartBody()),
          ),
        );
        final captured = await response.readAsString();

        expect(response.statusCode, 500, reason: '$error');
        expect(captured, isNot(contains('guarded_action_rejected')));
        expect(requestedStateWrites(), hasLength(1), reason: '$error');
      }
    },
  );
}
