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
  final Duration _initializationTeardownWait;

  /// Upper bound for `disconnect()` to wait for an in-flight shared
  /// initialization to settle. The BLE transport already bounds its own
  /// operations (connect about 20 s, discovery about 15 s, subscription
  /// about 5 s); this guard only matters for a transport that never
  /// completes.
  DecentTemp({
    required BLETransport transport,
    Duration initializationTeardownWait = const Duration(seconds: 30),
  }) : _transport = transport,
       // ignore: prefer_initializing_formals — named parameters cannot be private.
       _initializationTeardownWait = initializationTeardownWait {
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
    _connectionGeneration++;
    final connecting = _connecting;
    await _tearDown();
    if (connecting == null) return;
    try {
      await connecting.timeout(_initializationTeardownWait);
    } on TimeoutException {
      _log.warning(
        'Initialization did not settle within $_initializationTeardownWait; '
        'disconnect continues without it',
      );
    } catch (_) {
      // The initialization failed; this disconnect owns its teardown.
    }
  }

  Future<void>? _tearingDown;

  Future<void> _tearDown() =>
      _tearingDown ??= _performTearDown().whenComplete(() {
        _tearingDown = null;
      });

  Future<void> _performTearDown() async {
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
  int _connectionGeneration = 0;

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
    final generation = _connectionGeneration;
    _log.info("on connect (id=$deviceId)");
    _setConnectionState(.connecting);
    try {
      final transportState = await _transport.connectionState.first;
      _checkConnectionGeneration(generation);
      if (transportState != .connected) await _transport.connect();
      _checkConnectionGeneration(generation);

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
      _checkConnectionGeneration(generation);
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
      _checkConnectionGeneration(generation);
      if (linkLostDuringInitialization) {
        throw StateError('Temperature sensor disconnected during subscription');
      }
      _setConnectionState(.connected);
    } catch (error, stackTrace) {
      if (generation != _connectionGeneration) {
        // A disconnect owns teardown for this generation; fail the shared
        // connect future so no caller sees a successful cancelled connect.
        rethrow;
      }
      _log.warning('Failed to initialize temp', error, stackTrace);
      try {
        await _tearDown();
      } catch (error, stackTrace) {
        _log.warning('Failed to disconnect temp', error, stackTrace);
      }
      rethrow;
    }
  }

  void _checkConnectionGeneration(int generation) {
    if (generation != _connectionGeneration) {
      throw StateError(
        'Temperature sensor connection was cancelled by a disconnect',
      );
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
