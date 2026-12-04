import 'dart:async';

import 'package:rxdart/subjects.dart';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/sensor.dart';

import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/impl/sensor/serial_line_buffer.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';

class SensorBasket implements Sensor {
  late Logger _log;
  final SerialTransport _transport;

  SensorBasket({required this._transport}) {
    _log = Logger("SensorBasket");
  }

  final BehaviorSubject<ConnectionState> _connectionSubject =
      BehaviorSubject.seeded(ConnectionState.discovered);
  @override
  Stream<ConnectionState> get connectionState =>
      _connectionSubject.asBroadcastStream();

  @override
  Stream<Map<String, dynamic>> get data => _streamSubject.asBroadcastStream();

  @override
  String get deviceId => _transport.id;

  @override
  DeviceImplementation get implementation => DeviceImplementation.sensorBasket;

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
  String get name => "SensorBasket";

  final BehaviorSubject<Map<String, dynamic>> _streamSubject =
      BehaviorSubject();
  _SensorSession? _session;
  Future<void>? _connectOperation;
  Future<void>? _transportClose;
  bool _transportNeedsClose = false;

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

  @override
  DeviceType get type => DeviceType.sensor;

  void _onData(_SensorSession session, String data) {
    if (!identical(_session, session)) return;
    for (final line in session.lines.add(data)) {
      _publish(line);
    }
  }

  void _publish(String line) {
    final elements = line.trim().split(RegExp(r'\s+'));
    if (elements.length < 5) {
      return;
    }
    final values = <String, dynamic>{
      'timestamp': DateTime.now().toIso8601String(),
      'temperature': _finiteValue(elements[1]),
      'pressure': _finiteValue(elements[2]),
      'weight': _finiteValue(elements[3]),
      'weightFlow': _finiteValue(elements[4]),
    };

    _streamSubject.add(values);
  }

  double? _finiteValue(String value) {
    final parsed = double.tryParse(value);
    return parsed != null && parsed.isFinite ? parsed : null;
  }

  @override
  Future<Map<String, dynamic>> execute(
    String commandId,
    Map<String, dynamic>? parameters,
  ) async {
    if (commandId == 'tare') {
      await _transport.writeCommand('tare');
      return {'status': 'ok'};
    }
    return {};
  }

  @override
  SensorInfo get info => SensorInfo(
    name: "SensorBasket",
    vendor: "DecentEspresso",
    dataChannels: [
      DataChannel(key: "timestamp", type: "string"),
      DataChannel(key: "temperature", type: "number", unit: "°C"),
      DataChannel(key: "pressure", type: "number", unit: "Bar"),
      DataChannel(key: "weight", type: "number", unit: "g"),
      DataChannel(key: "weightFlow", type: "number", unit: "g/s"),
    ],
    commands: [
      CommandDescriptor(
        id: 'tare',
        name: 'Tare',
        description: 'Tare sensor scale',
        paramsSchema: null,
        resultsSchema: null,
      ),
    ],
  );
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
