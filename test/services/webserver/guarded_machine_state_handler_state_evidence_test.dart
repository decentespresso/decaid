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
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../../helpers/fake_serial_transport.dart';
import '../../helpers/mock_device_discovery_service.dart';
import '../../helpers/mock_settings_service.dart';
import '../../helpers/test_scale.dart';

class _StateEvidenceSerialTransport extends FakeSerialTransport {
  final Map<int, int> mmrValues = {
    MMRItem.v13Model.address: DecentMachineModel.DE1Pro.value,
    MMRItem.ghcInfo.address: 0,
    MMRItem.serialN.address: 12345,
    MMRItem.cpuFirmwareBuild.address: 1300,
    MMRItem.heaterV.address: 230,
    MMRItem.refillKitPresent.address: 0,
    MMRItem.calFlowEst.address: 1000,
  };

  bool holdNextStateSubscribe = false;
  Completer<void>? stateSubscribeEntered;
  Completer<void>? stateSubscribeGate;

  String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  @override
  Future<void> writeCommand(String command) async {
    await super.writeCommand(command);
    if (command.startsWith('<E>')) {
      final request = Uint8List.fromList([
        for (var i = 3; i < command.length; i += 2)
          int.parse(command.substring(i, i + 2), radix: 16),
      ]);
      final address = (request[1] << 16) | (request[2] << 8) | request[3];
      final data = ByteData(20)..setInt32(0, address, Endian.big);
      data.setUint8(0, 4);
      data.setInt32(4, mmrValues[address] ?? 0, Endian.little);
      final response = data.buffer.asUint8List();
      scheduleMicrotask(() => injectSerial('[E]${_hex(response)}\n'));
    } else if (command == '<+N>') {
      if (holdNextStateSubscribe) {
        holdNextStateSubscribe = false;
        stateSubscribeEntered?.complete();
        await stateSubscribeGate!.future;
      }
      scheduleMicrotask(() => injectSerial('[N]0200\n'));
    }
  }
}

class _Fixture {
  _Fixture({
    required this.serial,
    required this.machine,
    required this.controller,
    required this.scales,
    required this.scale,
    required this.handler,
    required this.connectionId,
    required this.selectionId,
  });

  final _StateEvidenceSerialTransport serial;
  final UnifiedDe1 machine;
  final De1Controller controller;
  final ScaleController scales;
  final TestScale scale;
  final Handler handler;
  final String connectionId;
  final String selectionId;

  Map<String, dynamic> guardedStartBody() => {
    'guarded': true,
    'expectedMachineId': machine.deviceId,
    'expectedMachineGeneration': controller.guardedConnectionGeneration,
    'expectedState': 'idle',
    'requireInactiveGhc': true,
    'sourceScale': {
      'role': 'primary',
      'deviceId': 'brew-scale',
      'connectionId': connectionId,
      'selectionId': selectionId,
    },
  };

  Future<Response> request(String state, Map<String, dynamic> body) async =>
      handler(
        Request(
          'PUT',
          Uri.parse('http://localhost/api/v1/machine/state/$state'),
          body: jsonEncode(body),
        ),
      );

  Iterable<String> get espressoWrites =>
      serial.writes.where((command) => command.startsWith('<B>04'));
}

Future<_Fixture> _openFixture() async {
  final serial = _StateEvidenceSerialTransport();
  final machine = UnifiedDe1(transport: serial);
  await machine.onConnect();
  await pumpEventQueue();
  expect(machine.latestMachineState, MachineState.idle);

  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final controller = De1Controller(controller: devices);
  controller.adoptDevice(machine);
  await controller.initSettled.firstWhere((generation) => generation != null);

  final scales = ScaleController();
  final scale = TestScale(deviceId: 'brew-scale');
  await scales.connectToScale(scale);
  final settings = SettingsController(MockSettingsService());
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
  final handler = app.call;
  final connections = await handler(
    Request('GET', Uri.parse('http://localhost/api/v1/scale/connections')),
  );
  final primary =
      (jsonDecode(await connections.readAsString())
              as Map<String, dynamic>)['primary']
          as Map<String, dynamic>;

  addTearDown(() async {
    scales.dispose();
    scale.dispose();
    await controller.dispose();
    await machine.dispose();
    await serial.dispose();
  });

  return _Fixture(
    serial: serial,
    machine: machine,
    controller: controller,
    scales: scales,
    scale: scale,
    handler: handler,
    connectionId: primary['connectionId'] as String,
    selectionId: primary['selectionId'] as String,
  );
}

Future<void> _expectGuardedRejection(Response response) async {
  expect(response.statusCode, 409);
  final body = jsonDecode(await response.readAsString());
  expect(body, {
    'error': 'Guarded machine action rejected',
    'type': 'guarded_action_rejected',
    'reason': 'stale_precondition',
  });
}

void main() {
  test(
    'malformed or short serial StateInfo frames reject guarded dispatch',
    () async {
      final fixture = await _openFixture();
      for (final malformed in ['[N]0\n', '[N]02\n']) {
        fixture.serial.injectSerial('[N]0200\n');
        await pumpEventQueue();
        expect(fixture.machine.latestMachineState, MachineState.idle);

        final body = fixture.guardedStartBody();
        fixture.serial.injectSerial(malformed);
        await pumpEventQueue();
        expect(
          fixture.machine.latestMachineState,
          isNull,
          reason: 'malformed serial StateInfo must clear live state evidence',
        );

        final response = await fixture.request('espresso', body);

        await _expectGuardedRejection(response);
        expect(
          fixture.espressoWrites,
          isEmpty,
          reason: 'rejected guarded start must not write requestedState',
        );
      }
    },
  );

  test('pre-first-state reconnect window rejects guarded dispatch', () async {
    final fixture = await _openFixture();
    fixture.serial
      ..holdNextStateSubscribe = true
      ..stateSubscribeEntered = Completer<void>()
      ..stateSubscribeGate = Completer<void>();

    final reconnect = fixture.machine.onConnect();
    await fixture.serial.stateSubscribeEntered!.future;

    expect(
      fixture.machine.latestMachineState,
      isNull,
      reason: 'reconnect must not reuse the previous session state',
    );
    final response = await fixture.request(
      'espresso',
      fixture.guardedStartBody(),
    );
    await _expectGuardedRejection(response);
    expect(fixture.espressoWrites, isEmpty);

    fixture.serial.stateSubscribeGate!.complete();
    await reconnect;
    await pumpEventQueue();
  });
}
