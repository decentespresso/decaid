import 'dart:async';

import 'package:ansi_escape_codes/ansi_escape_codes.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/impl/sensor/serial_line_buffer.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:rxdart/rxdart.dart';

class DebugPort implements Sensor {
  late Logger _log;
  final SerialTransport _transport;

  DebugPort({required SerialTransport transport}) : _transport = transport {
    _log = Logger("Debug Port(${transport.name})");
  }

  final BehaviorSubject<ConnectionState> _connectionSubject =
      BehaviorSubject.seeded(ConnectionState.discovered);

  @override
  Stream<ConnectionState> get connectionState =>
      _connectionSubject.asBroadcastStream();

  late StreamSubscription<String> _transportSubscription;
  final BehaviorSubject<Map<String, dynamic>> _streamSubject =
      BehaviorSubject();

  @override
  Stream<Map<String, dynamic>> get data => _streamSubject.stream;

  @override
  String get deviceId => _transport.id;

  @override
  DeviceImplementation get implementation => DeviceImplementation.debugPort;

  @override
  TransportType get transportType => _transport.transportType;

  @override
  disconnect() async {
    _connectionSubject.add(ConnectionState.disconnected);
    _lines.reset();
    _transportSubscription.cancel();
    await _transport.disconnect();
  }

  @override
  Future<Map<String, dynamic>> execute(
    String commandId,
    Map<String, dynamic>? parameters,
  ) async {
    if (commandId != "input") {
      throw "Invalid command";
    }
    if (parameters == null) {
      throw 'Parameter "command" required';
    }

    final command = parameters["command"];

    if (command == null || command.runtimeType != String) {
      throw 'Invalid "command" type: ${command.runtimeType}';
    }

    _log.fine("executing $commandId");
    await _transport.writeCommand(command);
    final response = await data.first;
    return response;
  }

  @override
  SensorInfo get info => SensorInfo(
    name: "Debug Port",
    vendor: "Decent Espresso",
    dataChannels: [DataChannel(key: "output", type: "string")],
    commands: [
      CommandDescriptor(
        id: "input",
        name: "input",
        description: "Send line to debug port",
        paramsSchema: {"command": "string"},
        resultsSchema: null,
      ),
    ],
  );

  @override
  String get name => "Debug Port";

  @override
  Future<void> onConnect() async {
    if (await _connectionSubject.first == ConnectionState.connected) {
      return;
    }
    _log.info("on connect");
    await _transport.connect();
    _lines.reset();
    _transportSubscription = _transport.readStream.listen(
      onData,
      onError: (error) {
        _log.warning("transport error", error);
        disconnect();
      },
      onDone: () {
        disconnect();
      },
    );
    _connectionSubject.add(ConnectionState.connected);
  }

  final SerialLineBuffer _lines = SerialLineBuffer();

  void onData(String data) {
    for (final line in _lines.add(data)) {
      final values = <String, dynamic>{
        'timestamp': DateTime.now().toIso8601String(),
        'output': Parser(line).removeAll(),
      };
      _streamSubject.add(values);
    }
  }

  @override
  DeviceType get type => DeviceType.sensor;
}
