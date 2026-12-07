import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/ble_service_identifier.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:rxdart/rxdart.dart';

class DecentTemp implements Sensor {
  static final BleServiceIdentifier serviceIdentifier =
      BleServiceIdentifier.long('0001c155-5f7c-ce0b-3342-a58cf0def2d9');
  static final BleServiceIdentifier temperatureCharacteristic =
      BleServiceIdentifier.long('0002c155-5f7c-ce0b-3342-a58cf0def2d9');

  late Logger _log;
  final BLETransport _transport;

  DecentTemp({required BLETransport transport}) : _transport = transport {
    _log = Logger("DecentTemp(${transport.name})");
  }

  @override
  Stream<ConnectionState> get connectionState =>
      _connectionStateController.stream;

  final BehaviorSubject<Map<String, dynamic>> _streamSubject =
      BehaviorSubject();
  @override
  Stream<Map<String, dynamic>> get data => _streamSubject.stream;

  @override
  String get deviceId => _transport.id;

  @override
  DeviceImplementation get implementation => DeviceImplementation.decentTemp;

  @override
  TransportType get transportType => _transport.transportType;

  @override
  Future<void> disconnect() =>
      _disconnecting ??= _disconnect().whenComplete(() {
        _disconnecting = null;
      });

  Future<void> _disconnect() async {
    await _connecting?.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    await _tearDown();
  }

  Future<void> _tearDown() async {
    try {
      await _transportSubscription?.cancel();
      _transportSubscription = null;
      await _transport.disconnect();
    } finally {
      _setConnectionState(.disconnected);
    }
  }

  @override
  Future<Map<String, dynamic>> execute(
    String commandId,
    Map<String, dynamic>? parameters,
  ) {
    throw UnimplementedError();
  }

  @override
  SensorInfo get info => SensorInfo(
    name: "Decent Temp",
    vendor: "Decent Espresso",
    dataChannels: [
      DataChannel(key: 'temperature', type: 'number', unit: 'Celsius'),
    ],
    commands: [],
  );

  @override
  String get name => 'Decent Temp';

  final _connectionStateController = BehaviorSubject<ConnectionState>.seeded(
    ConnectionState.discovered,
  );
  StreamSubscription<ConnectionState>? _transportSubscription;
  Future<void>? _connecting;
  Future<void>? _disconnecting;

  @override
  Future<void> onConnect() {
    final disconnecting = _disconnecting;
    if (disconnecting != null) return disconnecting.then((_) => onConnect());
    if (_connectionStateController.value == .connected) return Future.value();
    return _connecting ??= _initialize().whenComplete(() {
      _connecting = null;
    });
  }

  Future<void> _initialize() async {
    _log.info("on connect (id=$deviceId)");
    _setConnectionState(.connecting);
    try {
      final transportState = await _transport.connectionState.first;
      if (_disconnecting != null) return;
      if (transportState != .connected) await _transport.connect();
      if (_disconnecting != null) return;

      var linkLostDuringInitialization = false;
      _transportSubscription = _transport.connectionState
          .where((state) => state == ConnectionState.disconnected)
          .listen((_) {
            _log.info("Transport disconnected");
            if (_connectionStateController.value == .connecting) {
              linkLostDuringInitialization = true;
            } else {
              unawaited(_disconnectAfterLinkLoss());
            }
          });

      final services = await _transport.discoverServices();
      if (_disconnecting != null) return;
      if (linkLostDuringInitialization) {
        throw StateError('Temperature sensor disconnected during discovery');
      }
      if (!serviceIdentifier.matchesAny(services)) {
        throw Exception(
          'Expected service ${serviceIdentifier.long} not found. '
          'Discovered services: $services',
        );
      }
      await _registerNotifications();
      if (_disconnecting != null) return;
      if (linkLostDuringInitialization) {
        throw StateError('Temperature sensor disconnected during subscription');
      }
      _setConnectionState(.connected);
    } catch (error, stackTrace) {
      if (_disconnecting != null) return;
      _log.warning('Failed to initialize temp', error, stackTrace);
      try {
        await _tearDown();
      } catch (error, stackTrace) {
        _log.warning('Failed to disconnect temp', error, stackTrace);
      }
      rethrow;
    }
  }

  Future<void> _disconnectAfterLinkLoss() async {
    try {
      await disconnect();
    } catch (error, stackTrace) {
      _log.warning('Failed to disconnect temp', error, stackTrace);
    }
  }

  void _setConnectionState(ConnectionState state) {
    if (_connectionStateController.value != state) {
      _connectionStateController.add(state);
    }
  }

  Future<void> _registerNotifications() async {
    await _transport.subscribe(
      serviceIdentifier.long,
      temperatureCharacteristic.long,
      _parseNotification,
    );
  }

  void _parseNotification(List<int> data) {
    var b = ByteData(2);
    b.setInt8(0, data[1]);
    b.setInt8(1, data[0]);

    _streamSubject.add({'temperature': b.getInt16(0) / 100});
  }

  @override
  DeviceType get type => .sensor;
}
