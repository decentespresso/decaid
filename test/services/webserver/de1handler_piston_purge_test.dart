import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/bengle/mock_bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:yaml/yaml.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/fake_serial_transport.dart';
import '../../helpers/mock_settings_service.dart';
import '../../helpers/test_de1.dart';
import '../../helpers/test_scale.dart';
import '../../helpers/test_scale_controller.dart';

const _requestLimit = Duration(seconds: 6);
const _machineApi = '/api/v1/machine/';
const _statusAddress = 0x00803994;
const _sevenBengleCapabilities = [
  'cupWarmer',
  'integratedScale',
  'stopAtWeight',
  'ledStrip',
  'scaleCalibration',
  'preheat',
  'wakeSchedule',
];

void _expectNoStack(String text, String reason) {
  expect(text, isNot(contains('"st"')), reason: '${reason}_NO_STACK_KEY');
  expect(text, isNot(contains('#0')), reason: '${reason}_NO_STACK_TRACE');
}

int _addressOf(Uint8List data) => (data[1] << 16) | (data[2] << 8) | data[3];

List<FakeBleWrite> _statusReads(FakeBleTransport transport) => transport.writes
    .where(
      (write) =>
          write.characteristicUUID == Endpoint.readFromMMR.uuid &&
          write.data.length >= 4 &&
          _addressOf(write.data) == (_statusAddress & 0xFFFFFF),
    )
    .toList();

List<int> _requestedStateBytes(FakeBleTransport transport) => transport.writes
    .where((write) => write.characteristicUUID == Endpoint.requestedState.uuid)
    .map((write) => write.data.length == 1 ? write.data[0] : -1)
    .toList();

String _mmrReadRequest(int start, int words) {
  final bytes = List<int>.filled(20, 0);
  bytes[0] = words - 1;
  bytes[1] = (start >> 16) & 0xFF;
  bytes[2] = (start >> 8) & 0xFF;
  bytes[3] = start & 0xFF;
  return bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Future<void> _pumpUntil(bool Function() condition, String label) async {
  for (var turn = 0; turn < 2000; turn++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('condition not met: $label');
}

final class _HttpResult {
  _HttpResult(this.status, this.text)
    : body = text.isEmpty ? null : jsonDecode(text);

  final int status;
  final String text;
  final Object? body;

  Map<String, dynamic> get map => body as Map<String, dynamic>;
}

Future<_HttpResult> _sendDirect(
  Handler handler,
  String method,
  String path,
) async {
  final response = await Future.sync(
    () => handler(
      Request(method, Uri.parse('http://localhost$_machineApi$path')),
    ),
  ).timeout(_requestLimit);
  final text = await response.readAsString().timeout(_requestLimit);
  return _HttpResult(response.statusCode, text);
}

final class _LoopbackApi {
  _LoopbackApi(this.controller, this.handler, this.server, this.client);

  final De1Controller controller;
  final Handler handler;
  final HttpServer server;
  final HttpClient client;

  Future<_HttpResult> request(String method, String path) async {
    final url = Uri.http('127.0.0.1:${server.port}', '$_machineApi$path');
    final request = await client.openUrl(method, url).timeout(_requestLimit);
    final response = await request.close().timeout(_requestLimit);
    final text = await utf8.decoder
        .bind(response)
        .join()
        .timeout(_requestLimit);
    return _HttpResult(response.statusCode, text);
  }
}

final class _SocketReader {
  _SocketReader(this.socket) : _iterator = StreamIterator<dynamic>(socket);

  final WebSocket socket;
  final StreamIterator<dynamic> _iterator;
  bool _closed = false;

  Future<Map<String, dynamic>> nextFrame() async {
    if (!await _iterator.moveNext().timeout(_requestLimit)) {
      fail('WebSocket closed before expected frame');
    }
    return jsonDecode(_iterator.current as String) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> nextWhere(
    bool Function(Map<String, dynamic>) matches,
  ) async {
    while (true) {
      final frame = await nextFrame();
      if (matches(frame)) return frame;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _iterator.cancel();
    await socket.close();
  }
}

Future<Handler> _handlerFor(De1Controller controller) async {
  final settings = SettingsController(MockSettingsService());
  await settings.loadSettings();
  final de1Handler = De1Handler(
    controller: controller,
    settingsController: settings,
    scaleController: TestScaleController(TestScale()),
    workflowController: WorkflowController(),
  );
  final app = Router().plus;
  de1Handler.addRoutes(app);
  return app.call;
}

De1Controller _newController({
  DeviceOperationAdmission? admission,
  int maxPendingDeviceWrites = 32,
}) {
  final controller = De1Controller(
    controller: DeviceController(const []),
    admission: admission,
    maxPendingDeviceWrites: maxPendingDeviceWrites,
  );
  addTearDown(controller.dispose);
  return controller;
}

Future<_LoopbackApi> _startLoopback({
  De1Controller? controller,
  DeviceOperationAdmission? admission,
  int maxPendingDeviceWrites = 32,
}) async {
  final apiController =
      controller ??
      _newController(
        admission: admission,
        maxPendingDeviceWrites: maxPendingDeviceWrites,
      );
  final handler = await _handlerFor(apiController);
  final server = await shelf_io.serve(handler, InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(() => client.close(force: true));
  return _LoopbackApi(apiController, handler, server, client);
}

Future<_SocketReader> _openSocket(_LoopbackApi api, String path) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(() => client.close(force: true));
  final socket = await WebSocket.connect(
    'ws://127.0.0.1:${api.server.port}$path',
    customClient: client,
  ).timeout(_requestLimit);
  final reader = _SocketReader(socket);
  addTearDown(reader.close);
  return reader;
}

Future<void> _connectDevice(
  De1Controller controller,
  De1Interface device,
) async {
  await controller.connectToDe1(device).timeout(_requestLimit);
  final generation = controller.connectionGeneration;
  await controller.initSettled
      .firstWhere((settled) => settled == generation)
      .timeout(_requestLimit);
}

Future<void> _adoptDevice(De1Controller controller, De1Interface device) async {
  controller.adoptDevice(device);
  final generation = controller.connectionGeneration;
  await controller.initSettled
      .firstWhere((settled) => settled == generation)
      .timeout(_requestLimit);
}

class _BengleSerialStatusTransport extends FakeSerialTransport {
  final Map<int, int> mmrWords = {
    MMRItem.v13Model.address: 128,
    MMRItem.ghcInfo.address: 0,
    MMRItem.serialN.address: 12345,
    MMRItem.cpuFirmwareBuild.address: 472,
    MMRItem.heaterV.address: 230,
    MMRItem.refillKitPresent.address: 0,
    MMRItem.calFlowEst.address: 1000,
    0x00803970: 2,
  };
  List<int> statusPayload = const [0, 0, 0, 0];
  int statusReads = 0;
  int statusGuards = 0;
  bool stallNextStatusReadQueueFull = false;
  bool stallNextStart = false;

  List<int> _frame(int address, List<int> payload) {
    final data = ByteData(20)..setInt32(0, address, Endian.big);
    data.setUint8(0, 4);
    for (var i = 0; i < payload.length && i + 4 < 20; i++) {
      data.setUint8(4 + i, payload[i]);
    }
    return data.buffer.asUint8List();
  }

  List<int> _wordPayload(int value) => [
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ];

  String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  int? _mmrAddress(String command) {
    if (!command.startsWith('<E>') || command.length < 9) return null;
    final bytes = <int>[
      for (var i = 3; i + 1 < command.length; i += 2)
        int.parse(command.substring(i, i + 2), radix: 16),
    ];
    if (bytes.length < 4) return null;
    return (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  }

  @override
  Future<void> writeCommand(String command) async {
    writes.add(command);
    final address = _mmrAddress(command);
    if (address != null) {
      List<int> payload;
      if (address == _statusAddress) {
        statusReads++;
        payload = statusPayload;
      } else {
        payload = _wordPayload(mmrWords[address] ?? 0);
      }
      final frame = _frame(address, payload);
      scheduleMicrotask(() => injectSerial('[E]${_hex(frame)}\n'));
    }
  }

  @override
  Future<void> writeCommandGuarded(
    String command, {
    required void Function() beforeDispatch,
  }) async {
    final address = _mmrAddress(command);
    if (address == _statusAddress && stallNextStatusReadQueueFull) {
      stallNextStatusReadQueueFull = false;
      throw const SerialGuardedWriteQueueFullException();
    }
    if (command == '<B>17' && stallNextStart) {
      stallNextStart = false;
      beforeDispatch();
      writes.add(command);
      throw SerialWriteStalledException(
        'Serial write stalled (0 bytes in 500ms)',
      );
    }
    if (address == _statusAddress) statusGuards++;
    beforeDispatch();
    await writeCommand(command);
  }
}

Future<({Bengle bengle, _BengleSerialStatusTransport transport})>
_connectSerialBengle(De1Controller controller) async {
  final transport = _BengleSerialStatusTransport();
  addTearDown(transport.dispose);
  final bengle = Bengle(transport: transport);
  addTearDown(bengle.dispose);
  await _connectDevice(controller, bengle);
  await _pumpUntil(
    () => transport.statusReads >= 1,
    'serial connect status refresh',
  );
  await pumpEventQueue(times: 5);
  return (bengle: bengle, transport: transport);
}

final class _TimedOutPurgeBleTransport extends FakeBleTransport {
  int purgeAttempts = 0;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (characteristicUUID == Endpoint.requestedState.uuid &&
        data.length == 1 &&
        data[0] == De1StateEnum.pistonPurge.hexValue) {
      purgeAttempts++;
      beforeDispatch();
      throw BleTimeoutException('requestedState');
    }
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
  }
}

Future<({Bengle bengle, FakeBleTransport transport})> _connectRealBengle(
  De1Controller controller, {
  FakeBleTransport? bleTransport,
  int featureCaps = 2,
  List<int> statusPayload = const [0, 0, 0, 0],
  List<int>? initialState,
}) async {
  final transport = bleTransport ?? FakeBleTransport();
  transport.queueOnConnectResponses(v13Model: 128);
  transport.queuePaletteHydrationResponses();
  if (initialState != null) {
    transport.queueRead(
      Endpoint.stateInfo.uuid,
      Uint8List.fromList(initialState),
    );
  }
  transport.queueMmrResponseInt(BengleMmr.featureCaps, featureCaps);
  if ((featureCaps & 0x02) != 0) {
    transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, statusPayload);
  }
  final bengle = Bengle(transport: transport);
  addTearDown(bengle.dispose);
  await _connectDevice(controller, bengle);
  if ((featureCaps & 0x02) != 0) {
    await _pumpUntil(
      () => _statusReads(transport).isNotEmpty,
      'connect status refresh',
    );
    await pumpEventQueue(times: 5);
  }
  return (bengle: bengle, transport: transport);
}

final class _ScriptedTicket implements PistonPurgeStartTicket {
  _ScriptedTicket(this._device);

  final _ScriptedPurgeDevice _device;
  bool _dispatched = false;
  bool _cancelled = false;

  @override
  bool get dispatched => _dispatched;

  @override
  bool get isCancelled => _cancelled;

  @override
  void cancel() {
    _cancelled = true;
    if (!_dispatched && identical(_device.pendingTicket, this)) {
      _device.pendingTicket = null;
    }
  }

  void markDispatched() {
    _dispatched = true;
  }
}

final class _ScriptedPurgeDevice extends MockDe1
    implements PistonPurgeCapability {
  _ScriptedPurgeDevice({this.supported = true});

  bool supported;
  int statusReads = 0;
  int beginCalls = 0;
  int dispatchCalls = 0;
  Object? statusError;
  Object? beginError;
  Object? dispatchError;
  PistonPurgeStatus status = const PistonPurgeStatus(
    requiredFlag: true,
    cause: 1,
    stage: 0,
    lastResult: 0,
  );
  Completer<void>? statusEntered;
  Completer<void>? statusRelease;
  Completer<void>? dispatchEntered;
  Completer<void>? dispatchRelease;
  _ScriptedTicket? pendingTicket;
  final List<MachineState> requestStates = [];

  @override
  bool get pistonPurgeSupported => supported;

  @override
  Future<PistonPurgeStatus> readPistonPurgeStatus() async {
    statusReads++;
    final entered = statusEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    await statusRelease?.future;
    final error = statusError;
    if (error != null) throw error;
    return status;
  }

  @override
  PistonPurgeStartTicket beginPistonPurgeStart() {
    beginCalls++;
    if (!supported) throw const PistonPurgeUnsupportedException();
    final error = beginError;
    if (error != null) throw error;
    final ticket = _ScriptedTicket(this);
    pendingTicket = ticket;
    return ticket;
  }

  @override
  Future<void> dispatchPistonPurgeStart(
    PistonPurgeStartTicket ticket, {
    void Function()? verifyOwner,
  }) async {
    dispatchCalls++;
    final entered = dispatchEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    await dispatchRelease?.future;
    if (ticket.isCancelled) {
      throw const PistonPurgeStartCancelledException();
    }
    verifyOwner?.call();
    final error = dispatchError;
    if (error != null) throw error;
    if (ticket is _ScriptedTicket) ticket.markDispatched();
    if (identical(pendingTicket, ticket)) pendingTicket = null;
  }

  @override
  Future<void> requestState(MachineState newState) async {
    requestStates.add(newState);
    if (newState == MachineState.pistonPurge) {
      final ticket = beginPistonPurgeStart();
      await dispatchPistonPurgeStart(ticket);
      return;
    }
    await super.requestState(newState);
  }
}

Future<
  ({_ScriptedPurgeDevice device, De1Controller controller, Handler handler})
>
_openScripted({
  bool supported = true,
  DeviceOperationAdmission? admission,
  int maxPendingDeviceWrites = 32,
}) async {
  final controller = _newController(
    admission: admission,
    maxPendingDeviceWrites: maxPendingDeviceWrites,
  );
  final device = _ScriptedPurgeDevice(supported: supported);
  addTearDown(device.dispose);
  await _adoptDevice(controller, device);
  final handler = await _handlerFor(controller);
  return (device: device, controller: controller, handler: handler);
}

MachineSnapshot _snapshot({
  MachineState state = MachineState.idle,
  MachineSubstate substate = MachineSubstate.idle,
  bool? pumpPurgeRequired,
}) => MachineSnapshot(
  timestamp: DateTime(2026, 12, 20, 10),
  state: MachineStateSnapshot(state: state, substate: substate),
  flow: 0,
  pressure: 0,
  targetFlow: 0,
  targetPressure: 0,
  mixTemperature: 93,
  groupTemperature: 93,
  targetMixTemperature: 93,
  targetGroupTemperature: 93,
  profileFrame: 0,
  steamTemperature: 0,
  pumpPurgeRequired: pumpPurgeRequired,
);

void main() {
  group('public REST and persistent snapshot socket agreement', () {
    test('HANDLER_REST_WS_AGREE_MASKED_UNKNOWN_DONE_CLEAR_LEGACY', () async {
      final controller = _newController();
      final api = await _startLoopback(controller: controller);
      final device = TestDe1();
      addTearDown(device.dispose);
      await _connectDevice(controller, device);
      final snapshots = await _openSocket(api, '/ws/v1/machine/snapshot');
      final initial = await snapshots.nextFrame();
      expect(initial['state']['state'], 'idle');

      Future<Map<String, dynamic>> emitAndAgree(
        MachineSnapshot snapshot,
        String reason,
      ) async {
        final wsFuture = snapshots.nextWhere(
          (frame) =>
              frame['state']['state'] == snapshot.state.state.name &&
              frame['state']['substate'] == snapshot.state.substate.name,
        );
        device.emitSnapshot(snapshot);
        final ws = await wsFuture;
        final rest = await api.request('GET', 'state');
        expect(rest.status, 200, reason: '${reason}_REST_200');
        final restMap = rest.map;
        expect(
          restMap['pumpPurgeRequired'],
          ws['pumpPurgeRequired'],
          reason: '${reason}_REST_WS_REQUIRED_AGREE',
        );
        expect(
          restMap['state'],
          ws['state'],
          reason: '${reason}_REST_WS_STATE_AGREE',
        );
        return ws;
      }

      final masked = await emitAndAgree(
        _snapshot(
          state: MachineState.idle,
          substate: MachineSubstate.preparingForShot,
          pumpPurgeRequired: true,
        ),
        'PISTON_PURGE_MASKED',
      );
      expect(
        masked['pumpPurgeRequired'],
        isTrue,
        reason: 'PISTON_PURGE_MASKED_REQUIREMENT_STILL_TRUE',
      );

      final unknown = await emitAndAgree(
        _snapshot(
          state: MachineState.idle,
          substate: MachineSubstate.preparingForShot,
          pumpPurgeRequired: null,
        ),
        'PISTON_PURGE_FAILED_UNKNOWN',
      );
      expect(
        unknown['pumpPurgeRequired'],
        isNull,
        reason: 'PISTON_PURGE_FAILED_NOT_FALSE',
      );

      final done = await emitAndAgree(
        _snapshot(
          state: MachineState.pistonPurge,
          substate: MachineSubstate.purgeDone,
          pumpPurgeRequired: true,
        ),
        'PISTON_PURGE_DONE_PENDING_PARK',
      );
      expect(
        done['pumpPurgeRequired'],
        isTrue,
        reason: 'PISTON_PURGE_DONE_DOES_NOT_CLEAR_EARLY',
      );

      final cleared = await emitAndAgree(
        _snapshot(pumpPurgeRequired: false),
        'PISTON_PURGE_CLEARED',
      );
      expect(cleared['pumpPurgeRequired'], isFalse);

      final legacy = await emitAndAgree(
        MachineSnapshot.fromJson({
          'timestamp': '2026-12-20T10:00:00.000Z',
          'state': {'state': 'idle', 'substate': 'idle'},
          'flow': 0.0,
          'pressure': 0.0,
          'targetFlow': 0.0,
          'targetPressure': 0.0,
          'mixTemperature': 0.0,
          'groupTemperature': 0.0,
          'targetMixTemperature': 0.0,
          'targetGroupTemperature': 0.0,
          'profileFrame': 0,
          'steamTemperature': 0,
        }),
        'PISTON_PURGE_LEGACY_SNAPSHOT',
      );
      expect(legacy['pumpPurgeRequired'], isNull);
      expect(legacy, contains('pumpPurgeRequired'));

      final capabilities = await api.request('GET', 'capabilities');
      expect(capabilities.status, 200);
      expect(capabilities.map['capabilities'], isEmpty);
      final status = await api.request('GET', 'pistonPurge');
      expect(status.status, 404);
      _expectNoStack(status.text, 'PISTON_PURGE_PLAIN_DE1_STATUS');
      final put = await api.request('PUT', 'state/pistonPurge');
      expect(put.status, 404);
      _expectNoStack(put.text, 'PISTON_PURGE_PLAIN_DE1_PUT');
      expect(
        device.requestedStates,
        isEmpty,
        reason: 'PISTON_PURGE_PLAIN_DE1_NO_START_OR_REPLAY',
      );
    });

    test(
      'HANDLER_MOCK_BENGLE_OPT_IN_REST_WS_FLOW_RECONNECT_AND_RETRY',
      () async {
        final admission = DeviceOperationAdmission();
        final controller = _newController(admission: admission);
        final api = await _startLoopback(controller: controller);
        final machine = MockBengle(simulatePistonPurge: true);
        addTearDown(machine.dispose);
        final snapshots = await _openSocket(api, '/ws/v1/machine/snapshot');

        final down = await api.request('GET', 'pistonPurge');
        expect(down.status, 500);
        _expectNoStack(down.text, 'PISTON_PURGE_DISCONNECTED_STATUS');

        await _connectDevice(controller, machine);
        await snapshots.nextWhere(
          (frame) =>
              frame['state']['state'] == 'idle' &&
              frame['pumpPurgeRequired'] == true,
        );
        final capabilities = await api.request('GET', 'capabilities');
        expect(capabilities.status, 200);
        expect(capabilities.map['capabilities'], [
          ..._sevenBengleCapabilities,
          'pistonPurge',
        ], reason: 'PISTON_PURGE_CAPABILITY_APPENDED_EIGHTH');
        final state = await api.request('GET', 'state');
        expect(state.status, 200);
        expect(state.map['pumpPurgeRequired'], isTrue);
        expect((state.map['state'] as Map)['substate'], 'pumpPurgeNeeded');
        expect((await api.request('GET', 'pistonPurge')).map, {
          'required': true,
          'cause': 1,
          'stage': 0,
          'lastResult': 0,
        });
        final info = await api.request('GET', 'info');
        expect(info.map, isNot(contains('pumpPurgeRequired')));

        final restoration = admission.tryAcquireRestoration().value!;
        try {
          final denied = await api.request('PUT', 'state/pistonPurge');
          expect(denied.status, 503);
          _expectNoStack(denied.text, 'PISTON_PURGE_ADMISSION_DENIED');
        } finally {
          admission.release(restoration);
        }

        final start = await api.request('PUT', 'state/pistonPurge');
        expect(start.status, 200, reason: 'PISTON_PURGE_START_REQUEST_WRITTEN');
        await snapshots.nextWhere(
          (frame) => frame['state']['state'] == 'pistonPurge',
        );
        final duplicate = await api.request('PUT', 'state/pistonPurge');
        expect(duplicate.status, 409, reason: 'PISTON_PURGE_DUPLICATE_409');
        _expectNoStack(duplicate.text, 'PISTON_PURGE_DUPLICATE');
        final stop = await api.request('PUT', 'state/idle');
        expect(stop.status, 200);
        await snapshots.nextWhere(
          (frame) =>
              frame['state']['state'] == 'idle' &&
              frame['pumpPurgeRequired'] == true,
        );
        final stoppedStatus = await api.request('GET', 'pistonPurge');
        expect(stoppedStatus.status, 200);
        expect(stoppedStatus.map['required'], isTrue);
        expect(stoppedStatus.map['lastResult'], 3);
        expect(
          (await api.request('GET', 'state')).map['pumpPurgeRequired'],
          isTrue,
        );

        final detached = controller.de1
            .firstWhere((device) => device == null)
            .timeout(_requestLimit);
        machine.simulateDisconnect();
        await detached;
        final whileDown = await api.request('GET', 'pistonPurge');
        expect(whileDown.status, 500);
        _expectNoStack(whileDown.text, 'PISTON_PURGE_DISCONNECTED_AFTER_LOSS');

        await _connectDevice(controller, machine);
        final reconnectFrames = <Map<String, dynamic>>[];
        for (var i = 0; i < 3; i++) {
          reconnectFrames.add(await snapshots.nextFrame());
        }
        expect(
          reconnectFrames.every(
            (frame) =>
                frame['state']['state'] == 'idle' &&
                frame['pumpPurgeRequired'] == true,
          ),
          isTrue,
          reason: 'PISTON_PURGE_RECONNECT_NO_AUTOMATIC_START',
        );
        final heldStatus = await api.request('GET', 'pistonPurge');
        expect(heldStatus.status, 200);
        expect(heldStatus.map['required'], isTrue);
        expect(heldStatus.map['lastResult'], 3);
        expect(
          (await api.request('GET', 'state')).map['pumpPurgeRequired'],
          isTrue,
        );

        expect((await api.request('PUT', 'state/pistonPurge')).status, 200);
        await snapshots.nextWhere(
          (frame) => frame['state']['state'] == 'pistonPurge',
        );
        await snapshots.nextWhere(
          (frame) =>
              frame['state']['state'] == 'idle' &&
              frame['pumpPurgeRequired'] == false,
        );
        final clearedStatus = await api.request('GET', 'pistonPurge');
        expect(clearedStatus.status, 200);
        expect(clearedStatus.map['required'], isFalse);
        expect(clearedStatus.map['lastResult'], 1);
        expect(
          (await api.request('GET', 'state')).map['pumpPurgeRequired'],
          isFalse,
        );

        expect((await api.request('PUT', 'state/pistonPurge')).status, 200);
        await snapshots.nextWhere(
          (frame) => frame['state']['state'] == 'pistonPurge',
        );
        expect((await api.request('PUT', 'state/idle')).status, 200);
        await snapshots.nextWhere(
          (frame) =>
              frame['state']['state'] == 'idle' &&
              frame['pumpPurgeRequired'] == false,
        );
        final voluntaryStopped = await api.request('GET', 'pistonPurge');
        expect(voluntaryStopped.status, 200);
        expect(voluntaryStopped.map['required'], isFalse);
        expect(voluntaryStopped.map['lastResult'], 3);
      },
    );
  });

  group('piston purge REST errors and real device surfaces', () {
    test('HANDLER_PISTON_PURGE_UNSUPPORTED_404_NO_STATUS_READ', () async {
      final h = await _openScripted(supported: false);
      final status = await _sendDirect(h.handler, 'GET', 'pistonPurge');
      expect(status.status, 404);
      _expectNoStack(status.text, 'PISTON_PURGE_UNSUPPORTED_STATUS');
      final put = await _sendDirect(h.handler, 'PUT', 'state/pistonPurge');
      expect(put.status, 404);
      _expectNoStack(put.text, 'PISTON_PURGE_UNSUPPORTED_START');
      expect(h.device.statusReads, 0);
      expect(h.device.beginCalls, 0);
      expect(h.device.dispatchCalls, 0);
      expect(h.device.requestStates, isEmpty);
    });

    test(
      'HANDLER_PISTON_PURGE_GUARDED_OR_MALFORMED_BODY_400_NO_DISPATCH',
      () async {
        final h = await _openScripted();
        final bodies = <String>[
          '{not-json',
          jsonEncode({'guarded': 'true'}),
          jsonEncode({'guarded': true}),
          jsonEncode({
            'guarded': true,
            'expectedMachineId': 'MockDe1',
            'expectedMachineGeneration': 0,
            'expectedState': 'idle',
            'requireInactiveGhc': true,
            'sourceScale': {
              'role': 'primary',
              'deviceId': 'scale',
              'connectionId': 'c',
              'selectionId': 's',
            },
          }),
        ];
        for (final body in bodies) {
          final response = await h.handler(
            Request(
              'PUT',
              Uri.parse('http://localhost/api/v1/machine/state/pistonPurge'),
              body: body,
            ),
          );
          final text = await response.readAsString();
          expect(response.statusCode, 400, reason: body);
          _expectNoStack(text, 'PISTON_PURGE_INVALID_BODY');
        }
        expect(h.device.beginCalls, 0);
        expect(h.device.dispatchCalls, 0);
        expect(h.device.requestStates, isEmpty);
      },
    );

    test(
      'HANDLER_PISTON_PURGE_STATUS_ERRORS_MAP_504_500_NO_FAKE_CLEAR',
      () async {
        final h = await _openScripted();
        h.device.statusError = PistonPurgeStatusUnavailableException(
          quarantined: true,
        );
        var response = await _sendDirect(h.handler, 'GET', 'pistonPurge');
        expect(response.status, 504, reason: 'PISTON_PURGE_QUARANTINE_504');
        _expectNoStack(response.text, 'PISTON_PURGE_QUARANTINE');
        expect(response.map, isNot(contains('required')));

        h.device.statusError = PistonPurgeStatusUnavailableException(
          quarantined: false,
          cause: const MmrTimeoutException(
            'pumpPurgeStatus',
            Duration(seconds: 2),
          ),
        );
        response = await _sendDirect(h.handler, 'GET', 'pistonPurge');
        expect(response.status, 504, reason: 'PISTON_PURGE_TIMEOUT_504');
        _expectNoStack(response.text, 'PISTON_PURGE_TIMEOUT');
        expect(response.map, isNot(contains('required')));

        h.device.statusError = const PistonPurgeProtocolException(
          'invalid flag',
        );
        response = await _sendDirect(h.handler, 'GET', 'pistonPurge');
        expect(response.status, 500, reason: 'PISTON_PURGE_MALFORMED_500');
        _expectNoStack(response.text, 'PISTON_PURGE_MALFORMED');
        expect(response.map, isNot(contains('required')));

        h.device.statusError = const DeviceNotConnectedException.machine();
        response = await _sendDirect(h.handler, 'GET', 'pistonPurge');
        expect(response.status, 500, reason: 'PISTON_PURGE_DISCONNECTED_500');
        _expectNoStack(response.text, 'PISTON_PURGE_DISCONNECTED');
        expect(h.device.statusReads, 4);
      },
    );

    test('HANDLER_PISTON_PURGE_START_ERRORS_MAP_409_404_504_500', () async {
      final h = await _openScripted();
      final cases = <({Object error, int status, String label})>[
        (
          error: const PistonPurgeStateConflictException(),
          status: 409,
          label: 'CONFLICT',
        ),
        (
          error: const PistonPurgeStartPendingException(),
          status: 409,
          label: 'PENDING',
        ),
        (
          error: const PistonPurgeStartCancelledException(),
          status: 409,
          label: 'SUPERSEDED',
        ),
        (
          error: const PistonPurgeUnsupportedException(),
          status: 404,
          label: 'UNSUPPORTED',
        ),
        (
          error: const PistonPurgeCommandTimeoutException(outcomeUnknown: true),
          status: 504,
          label: 'UNCERTAIN_TIMEOUT',
        ),
        (
          error: DeviceOperationAdmissionException(
            AdmissionRefusalCode.shutdown,
          ),
          status: 503,
          label: 'ADMISSION',
        ),
        (
          error: const De1WriteQueueFullException(1),
          status: 503,
          label: 'QUEUE_FULL',
        ),
        (
          error: const SerialGuardedWriteQueueFullException(),
          status: 503,
          label: 'SERIAL_QUEUE_FULL',
        ),
        (error: StateError('unexpected'), status: 500, label: 'UNEXPECTED'),
      ];
      for (final entry in cases) {
        h.device
          ..beginError = null
          ..dispatchError = null;
        if (entry.label == 'UNSUPPORTED') {
          h.device.beginError = entry.error;
        } else if (entry.label == 'QUEUE_FULL') {
          h.device.dispatchError = entry.error;
        } else {
          h.device.dispatchError = entry.error;
        }
        final response = await _sendDirect(
          h.handler,
          'PUT',
          'state/pistonPurge',
        );
        expect(
          response.status,
          entry.status,
          reason: 'PISTON_PURGE_START_${entry.label}_STATUS',
        );
        _expectNoStack(response.text, 'PISTON_PURGE_START_${entry.label}');
      }
      expect(h.device.beginCalls, cases.length);
    });

    test('HANDLER_PISTON_PURGE_DUPLICATE_AND_SUPERSEDED_409', () async {
      final h = await _openScripted();
      h.device
        ..dispatchEntered = Completer<void>()
        ..dispatchRelease = Completer<void>();
      final first = _sendDirect(h.handler, 'PUT', 'state/pistonPurge');
      await h.device.dispatchEntered!.future.timeout(_requestLimit);
      final duplicate = await _sendDirect(
        h.handler,
        'PUT',
        'state/pistonPurge',
      );
      expect(duplicate.status, 409, reason: 'PISTON_PURGE_PENDING_409');
      _expectNoStack(duplicate.text, 'PISTON_PURGE_PENDING');
      h.device.dispatchRelease!.complete();
      expect((await first).status, 200);
      expect(h.device.dispatchCalls, 1);

      h.device
        ..dispatchEntered = Completer<void>()
        ..dispatchRelease = Completer<void>();
      final superseded = _sendDirect(h.handler, 'PUT', 'state/pistonPurge');
      await h.device.dispatchEntered!.future.timeout(_requestLimit);
      final idle = await _sendDirect(h.handler, 'PUT', 'state/idle');
      expect(idle.status, 200);
      h.device.dispatchRelease!.complete();
      final supersededResponse = await superseded;
      expect(
        supersededResponse.status,
        409,
        reason: 'PISTON_PURGE_SUPERSEDED_409',
      );
      _expectNoStack(supersededResponse.text, 'PISTON_PURGE_SUPERSEDED');
      expect(h.device.dispatchCalls, 2);
      expect(h.device.requestStates, [MachineState.idle]);
    });

    test('HANDLER_PISTON_PURGE_QUEUE_FULL_503_RELEASES_PENDING', () async {
      final h = await _openScripted(maxPendingDeviceWrites: 0);
      final entered = Completer<void>();
      final release = Completer<void>();
      final active = h.controller.runDeviceWrite((_) async {
        entered.complete();
        await release.future;
      });
      await entered.future.timeout(_requestLimit);
      final full = await _sendDirect(h.handler, 'PUT', 'state/pistonPurge');
      expect(full.status, 503, reason: 'PISTON_PURGE_QUEUE_FULL_503');
      _expectNoStack(full.text, 'PISTON_PURGE_QUEUE_FULL');
      expect(h.device.beginCalls, 1);
      expect(h.device.dispatchCalls, 0);
      release.complete();
      await active.timeout(_requestLimit);
      h.device.dispatchEntered = null;
      h.device.dispatchRelease = null;
      expect(
        (await _sendDirect(h.handler, 'PUT', 'state/pistonPurge')).status,
        200,
        reason: 'PISTON_PURGE_QUEUE_FULL_FRESH_START',
      );
      expect(h.device.dispatchCalls, 1);
    });

    test(
      'HANDLER_PISTON_PURGE_STATUS_DEVICE_SWITCH_NO_STALE_RESPONSE',
      () async {
        final h = await _openScripted();
        h.device
          ..statusEntered = Completer<void>()
          ..statusRelease = Completer<void>();
        final pending = _sendDirect(h.handler, 'GET', 'pistonPurge');
        await h.device.statusEntered!.future.timeout(_requestLimit);
        final replacement = TestDe1();
        addTearDown(replacement.dispose);
        await _adoptDevice(h.controller, replacement);
        h.device.statusRelease!.complete();
        final response = await pending;
        expect(response.status, 500, reason: 'PISTON_PURGE_SWITCH_500');
        _expectNoStack(response.text, 'PISTON_PURGE_SWITCH');
        expect(
          response.map,
          isNot(contains('required')),
          reason: 'PISTON_PURGE_SWITCH_NO_OLD_STATUS',
        );
        expect(h.device.statusReads, 1);
      },
    );

    test('HANDLER_PISTON_PURGE_REAL_BENGLE_EIGHT_CAPS_FRESH_STATUS', () async {
      final controller = _newController();
      final handler = await _handlerFor(controller);
      final h = await _connectRealBengle(controller);
      h.transport.writes.clear();
      h.transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [
        0x01,
        0x04,
        0x02,
        0x0D,
      ]);
      final capabilities = await _sendDirect(handler, 'GET', 'capabilities');
      expect(capabilities.status, 200);
      expect(capabilities.map['capabilities'], [
        ..._sevenBengleCapabilities,
        'pistonPurge',
      ], reason: 'PISTON_PURGE_NEGOTIATED_CAPABILITY_EIGHTH');
      final status = await _sendDirect(handler, 'GET', 'pistonPurge');
      expect(status.status, 200);
      expect(status.map, {
        'required': true,
        'cause': 4,
        'stage': 2,
        'lastResult': 13,
      }, reason: 'PISTON_PURGE_STATUS_NORMALIZED_BYTES');
      final reads = _statusReads(h.transport);
      expect(reads, hasLength(1), reason: 'PISTON_PURGE_ONE_STATUS_READ');
      expect(reads.single.data[0], 0, reason: 'PISTON_PURGE_SINGLE_WORD_READ');
    });

    test('HANDLER_PISTON_PURGE_UNNEGOTIATED_BENGLE_404_NO_TRAFFIC', () async {
      final controller = _newController();
      final handler = await _handlerFor(controller);
      final h = await _connectRealBengle(controller, featureCaps: 0);
      h.transport.writes.clear();
      final capabilities = await _sendDirect(handler, 'GET', 'capabilities');
      expect(capabilities.status, 200);
      expect(capabilities.map['capabilities'], _sevenBengleCapabilities);
      expect(
        (await _sendDirect(handler, 'GET', 'pistonPurge')).status,
        404,
        reason: 'PISTON_PURGE_UNNEGOTIATED_STATUS_404',
      );
      final put = await _sendDirect(handler, 'PUT', 'state/pistonPurge');
      expect(put.status, 404, reason: 'PISTON_PURGE_UNNEGOTIATED_START_404');
      _expectNoStack(put.text, 'PISTON_PURGE_UNNEGOTIATED');
      expect(
        h.transport.writes,
        isEmpty,
        reason: 'PISTON_PURGE_UNNEGOTIATED_ZERO_TRAFFIC',
      );
    });

    test('HANDLER_PISTON_PURGE_WRITE_TIMEOUT_504_REAL_BENGLE', () async {
      final controller = _newController();
      final handler = await _handlerFor(controller);
      final transport = _TimedOutPurgeBleTransport();
      addTearDown(transport.dispose);
      await _connectRealBengle(controller, bleTransport: transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      final response = await _sendDirect(handler, 'PUT', 'state/pistonPurge');
      expect(response.status, 504, reason: 'PISTON_PURGE_UNCERTAIN_504');
      _expectNoStack(response.text, 'PISTON_PURGE_UNCERTAIN');
      expect(transport.purgeAttempts, 1);
      expect(_requestedStateBytes(transport), isEmpty);
    });
  });

  group('panel remediation 2 serial stall and status spec', () {
    test(
      'HANDLER_PISTON_PURGE_SERIAL_STALL_504_UNKNOWN_SINGLE_SUBMIT',
      () async {
        final controller = _newController();
        final handler = await _handlerFor(controller);
        final h = await _connectSerialBengle(controller);
        h.transport.injectSerial('[N]0200\n');
        await pumpEventQueue();
        h.transport.writes.clear();
        h.transport.stallNextStart = true;

        final response = await _sendDirect(handler, 'PUT', 'state/pistonPurge');
        expect(
          response.status,
          504,
          reason: 'HANDLER_PISTON_PURGE_SERIAL_STALL_504',
        );
        _expectNoStack(response.text, 'HANDLER_PISTON_PURGE_SERIAL_STALL');
        expect(
          response.map['error'],
          contains('outcomeUnknown: true'),
          reason: 'HANDLER_PISTON_PURGE_SERIAL_STALL_UNKNOWN',
        );
        final starts = h.transport.writes.where((w) => w == '<B>17').toList();
        expect(starts, [
          '<B>17',
        ], reason: 'HANDLER_PISTON_PURGE_SERIAL_STALL_SINGLE_SUBMIT');

        h.transport.injectSerial('[N]0200\n');
        await pumpEventQueue();
        h.transport.stallNextStart = false;
        final fresh = await _sendDirect(handler, 'PUT', 'state/pistonPurge');
        expect(
          fresh.status,
          200,
          reason: 'HANDLER_PISTON_PURGE_SERIAL_STALL_FRESH_CONTROL',
        );
        expect(
          h.transport.writes.where((w) => w == '<B>17').length,
          2,
          reason: 'HANDLER_PISTON_PURGE_SERIAL_STALL_FRESH_SINGLE_WIRE',
        );
      },
    );

    test(
      'HANDLER_PISTON_PURGE_STATUS_SERIAL_QUEUE_FULL_503_NO_DISPATCH_RECOVERS',
      () async {
        final controller = _newController();
        final handler = await _handlerFor(controller);
        final h = await _connectSerialBengle(controller);
        h.transport.writes.clear();
        final readsBefore = h.transport.statusReads;
        final guardsBefore = h.transport.statusGuards;
        h.transport.stallNextStatusReadQueueFull = true;

        final saturated = await _sendDirect(handler, 'GET', 'pistonPurge');
        expect(
          saturated.status,
          503,
          reason: 'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL_503',
        );
        _expectNoStack(
          saturated.text,
          'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL',
        );
        expect(
          h.transport.statusReads,
          readsBefore,
          reason: 'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL_NO_WIRE',
        );
        expect(
          h.transport.statusGuards,
          guardsBefore,
          reason: 'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL_BEFORE_DISPATCH',
        );

        h.transport.statusPayload = const [1, 4, 2, 13];
        final control = await _sendDirect(handler, 'GET', 'pistonPurge');
        expect(
          control.status,
          200,
          reason: 'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL_FOLLOWUP_200',
        );
        expect(control.map, {
          'required': true,
          'cause': 4,
          'stage': 2,
          'lastResult': 13,
        }, reason: 'HANDLER_PISTON_PURGE_STATUS_QUEUE_FULL_FOLLOWUP_BODY');
        expect(
          h.transport.statusReads,
          readsBefore + 1,
          reason: 'HANDLER_PISTON_PURGE_STATUS_FOLLOWUP_SINGLE_WIRE',
        );
      },
    );

    test('PISTON_PURGE_GET_STATUS_SPEC_AND_DOC_503', () async {
      final rest = loadYaml(
        await File('assets/api/rest_v1.yml').readAsString(),
      );
      final responses =
          (rest['paths']['/api/v1/machine/pistonPurge']['get']['responses']
              as Map);
      expect(
        responses.keys.map((key) => '$key'),
        contains('503'),
        reason: 'PISTON_PURGE_GET_SPEC_503',
      );
      final description = '${responses['503']}';
      expect(
        description.toLowerCase(),
        contains('queue'),
        reason: 'PISTON_PURGE_GET_SPEC_503_QUEUE',
      );
      final doc = await File('doc/Api.md').readAsString();
      String? line;
      for (final candidate in doc.split('\n')) {
        if (candidate.contains('GET | `/api/v1/machine/pistonPurge`')) {
          line = candidate;
          break;
        }
      }
      expect(line, isNotNull, reason: 'PISTON_PURGE_GET_DOC_ROW');
      expect(line, contains('503'), reason: 'PISTON_PURGE_GET_DOC_503');
    });
  });

  group('raw machine socket collision reservation', () {
    test(
      'HANDLER_RAW_WS_REJECTS_PUMP_PURGE_STATUS_COLLISIONS_KEEPS_CONTROL',
      () async {
        final controller = _newController();
        final api = await _startLoopback(controller: controller);
        final h = await _connectRealBengle(controller);
        final transport = h.transport;
        transport.writes.clear();
        final raw = await _openSocket(api, '/ws/v1/machine/raw');
        Map<String, dynamic> rawWrite(String payload) => {
          'type': 'request',
          'operation': 'write',
          'characteristicUUID': Endpoint.readFromMMR.uuid,
          'payload': payload,
        };

        raw.socket.add(
          jsonEncode(rawWrite(_mmrReadRequest(_statusAddress, 1))),
        );
        raw.socket.add(jsonEncode(rawWrite(_mmrReadRequest(0x00803984, 5))));
        final safePayload = _mmrReadRequest(0x00803984, 4);
        raw.socket.add(jsonEncode(rawWrite(safePayload)));
        final frames = <Map<String, dynamic>>[];
        while (true) {
          final frame = await raw.nextFrame();
          frames.add(frame);
          if (frame['payload'] == safePayload) break;
        }
        expect(
          frames,
          hasLength(1),
          reason: 'HANDLER_RAW_COLLISION_NO_RECEIPT',
        );
        expect(frames.single['payload'], safePayload);
        expect(
          transport.writes
              .where(
                (write) =>
                    write.characteristicUUID == Endpoint.readFromMMR.uuid,
              )
              .map((write) => write.data),
          [
            Uint8List.fromList([
              for (var i = 0; i < safePayload.length; i += 2)
                int.parse(safePayload.substring(i, i + 2), radix: 16),
            ]),
          ],
          reason: 'HANDLER_RAW_COLLISION_ZERO_WIRE_SAFE_ONE_WIRE',
        );

        await raw.close();
        transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
        await pumpEventQueue();
        transport.writes.clear();
        final start = await api.request('PUT', 'state/pistonPurge');
        expect(start.status, 200, reason: 'HANDLER_RAW_NATIVE_CONTROL_START');
        expect(_requestedStateBytes(transport), [
          De1StateEnum.pistonPurge.hexValue,
        ], reason: 'HANDLER_RAW_NATIVE_CONTROL_SINGLE_0x17');
        expect(
          _requestedStateBytes(transport),
          isNot(contains(De1StateEnum.fwUpgrade.hexValue)),
        );
      },
    );
  });

  group('snapshot lifetime ends with source on disconnect', () {
    for (final bengle in [false, true]) {
      final label = bengle ? 'BENGLE' : 'DE1';
      test('HANDLER_STATE_SNAPSHOT_ENDS_WITH_SOURCE_$label', () async {
        final controller = _newController();
        final handler = await _handlerFor(controller);
        final De1Interface device;
        if (bengle) {
          device = (await _connectRealBengle(controller)).bengle;
        } else {
          final transport = FakeBleTransport()
            ..queueOnConnectResponses(v13Model: 1);
          final de1 = UnifiedDe1(transport: transport);
          addTearDown(de1.dispose);
          await controller.connectToDe1(de1);
          device = de1;
        }

        final pending = _sendDirect(handler, 'GET', 'state');
        var settled = false;
        Object? result;
        pending.then<void>(
          (response) {
            settled = true;
            result = response;
          },
          onError: (Object error, StackTrace stack) {
            settled = true;
            result = error;
          },
        );
        await pumpEventQueue();
        expect(
          settled,
          isFalse,
          reason: 'STATE_SNAPSHOT_GET_PENDING_BEFORE_DISCONNECT_$label',
        );

        await device.disconnect();
        await pumpEventQueue();
        expect(
          settled,
          isTrue,
          reason: 'STATE_SNAPSHOT_GET_SETTLES_AT_DISCONNECT_$label',
        );
        expect(
          (result! as _HttpResult).status,
          500,
          reason: 'STATE_SNAPSHOT_GET_500_AT_DISCONNECT_$label',
        );
        await pending;
      });
    }
  });
}
