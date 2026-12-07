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
    final session = _session;
    if (session == null) {
      _connectionSubject.add(ConnectionState.disconnected);
      await _closeTransport();
      return;
    }
    await _endSession(session, disconnectTransport: true);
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
  Future<void> onConnect() {
    final operation = _connectOperation;
    if (operation != null) return operation;
    if (_session != null) return Future.value();
    return _connectOperation = _connect().whenComplete(() {
      _connectOperation = null;
    });
  }

  Future<void> _connect() async {
    final session = _session = _SensorSession();
    _log.info("on connect");
    try {
      await _waitForTransportClose();
      if (!identical(_session, session)) {
        throw StateError("connection cancelled");
      }
      session.stateSubscription = _transport.connectionState.listen(
        (state) => _onTransportState(session, state),
      );
      _transportNeedsClose = true;
      await _transport.connect();
      if (!identical(_session, session)) {
        throw StateError("connection cancelled");
      }
      session.readSubscription = _transport.readStream.listen(
        (data) => _onData(session, data),
        onError: (error) {
          _log.warning("transport error", error);
          _endSessionInBackground(session, disconnectTransport: true);
        },
        onDone: () =>
            _endSessionInBackground(session, disconnectTransport: true),
      );
      _connectionSubject.add(ConnectionState.connected);
    } catch (_) {
      if (identical(_session, session)) _session = null;
      await session.dispose();
      rethrow;
    }
  }

  Future<void> _waitForTransportClose() async {
    final close = _transportClose;
    if (close == null) return;
    try {
      await close;
    } catch (error) {
      _log.warning("transport close failed", error);
    } finally {
      if (identical(_transportClose, close)) _transportClose = null;
    }
  }

  Future<void> _closeTransport() {
    final close = _transportClose;
    if (close != null) return close;
    if (!_transportNeedsClose) return Future<void>.value();
    _transportNeedsClose = false;
    return _transportClose = _transport.disconnect();
  }

  void _onTransportState(_SensorSession session, ConnectionState state) {
    if (!identical(_session, session)) return;
    if (state != ConnectionState.disconnected) {
      session.transportProgressed = true;
      return;
    }
    if (!session.transportProgressed) return;
    _transportNeedsClose = false;
    _endSessionInBackground(session);
  }

  void _endSessionInBackground(
    _SensorSession session, {
    bool disconnectTransport = false,
  }) {
    unawaited(
      _endSession(session, disconnectTransport: disconnectTransport).catchError(
        (Object error, StackTrace stackTrace) {
          _log.warning("session cleanup failed", error, stackTrace);
        },
      ),
    );
  }

  Future<void> _endSession(
    _SensorSession session, {
    bool disconnectTransport = false,
  }) async {
    if (!identical(_session, session)) return;
    _session = null;
    _connectionSubject.add(ConnectionState.disconnected);
    session.lines.reset();
    await Future.wait([
      session.dispose(),
      if (disconnectTransport) _closeTransport(),
    ]);
  }

  _SensorSession? _session;
  Future<void>? _connectOperation;
  Future<void>? _transportClose;
  bool _transportNeedsClose = false;

  void _onData(_SensorSession session, String data) {
    if (!identical(_session, session)) return;
    for (final line in session.lines.add(data)) {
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

class _SensorSession {
  final SerialLineBuffer lines = SerialLineBuffer();
  StreamSubscription<String>? readSubscription;
  StreamSubscription<ConnectionState>? stateSubscription;
  bool transportProgressed = false;

  Future<void> dispose() async {
    final state = stateSubscription;
    final read = readSubscription;
    stateSubscription = null;
    readSubscription = null;
    await Future.wait([
      if (state != null) state.cancel(),
      if (read != null) read.cancel(),
    ]);
  }
}
