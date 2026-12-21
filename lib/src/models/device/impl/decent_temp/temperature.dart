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
  /// initialization to settle. Native connect and discovery have explicit
  /// timeouts (about 20 s and 15 s), but notification subscription has no
  /// explicit deadline; this guard bounds the disconnect wait for a
  /// cancelled initialization that does not complete on its own.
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
    final cleanupEpoch = _cleanupEpoch;
    _connectionGeneration++;
    // Readiness flips immediately: API callers can no longer observe a
    // connected sensor while the native teardown is still running.
    _setConnectionState(.disconnected);
    final pending = _connectCompleter;
    _connectCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(
        StateError(
          'Temperature sensor connection was cancelled by a disconnect',
        ),
      );
    }
    // Confirmed native teardown can take arbitrarily long by transport
    // policy. Observe its result immediately so a failure can never surface
    // as an unhandled asynchronous error while the cancelled initialization
    // is awaited here (only within the configured bound).
    final teardown = _tearDown();
    Object? teardownError;
    StackTrace? teardownStack;
    final teardownDone = teardown.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        teardownError = error;
        teardownStack = stackTrace;
      },
    );
    final initialization = _initializationWork;
    if (initialization != null) {
      try {
        await initialization.timeout(_initializationTeardownWait);
      } on TimeoutException {
        _log.warning(
          'Cancelled initialization did not settle within '
          '$_initializationTeardownWait; it stays quarantined until the '
          'transport operation completes',
        );
      } catch (_) {
        // The cancelled initialization failed; this disconnect owns its
        // teardown.
      }
    }
    await teardownDone;
    if (teardownError != null) {
      _markCleanupPending();
      Error.throwWithStackTrace(teardownError!, teardownStack!);
    }
    // A successful confirmed teardown is itself a confirmed cleanup.
    if (cleanupEpoch == _cleanupEpoch) _cleanupPending = false;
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
  Completer<void>? _connectCompleter;
  Future<void>? _initializationWork;
  Future<void>? _disconnecting;
  bool _cleanupPending = false;
  int _cleanupEpoch = 0;
  Future<void>? _cleanupWork;
  int _connectionGeneration = 0;

  @override
  Future<void> onConnect() {
    // Never queue behind a disconnect, teardown or cleanup: confirmed teardown
    // has no total deadline on the production transport, so a retry fails
    // promptly until the cancelled generation has retired.
    if (_disconnecting != null) return Future.error(_recoveryInProgress());

    if (_cleanupPending) {
      // Start or join one internal cleanup attempt, but never make the caller
      // wait for it.
      _startCleanup();
      return Future.error(_recoveryInProgress());
    }

    if (_connectionStateController.value == .connected) return Future.value();

    final pending = _connectCompleter;
    if (pending != null) return pending.future;
    if (_initializationWork != null) return Future.error(_recoveryInProgress());

    final completer = Completer<void>();
    _connectCompleter = completer;
    final generation = _connectionGeneration;
    final work = _initialize(generation);
    _initializationWork = work;
    work.then(
      (_) {
        _retireAttempt(work, completer);
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object error, StackTrace stackTrace) {
        _retireAttempt(work, completer);
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }

  void _retireAttempt(Future<void> work, Completer<void> completer) {
    if (identical(_initializationWork, work)) _initializationWork = null;
    if (identical(_connectCompleter, completer)) _connectCompleter = null;
  }

  StateError _recoveryInProgress() => StateError(
    'Temperature sensor connection recovery is in progress; retry after '
    'the previous operation settles',
  );

  /// Any failed teardown keeps the connection quarantined until a later
  /// confirmed cleanup.
  void _markCleanupPending() {
    _cleanupPending = true;
    _cleanupEpoch++;
  }

  void _startCleanup() {
    if (_cleanupWork != null) return;
    final epoch = _cleanupEpoch;
    late final Future<void> work;
    work = _cleanupOnce(epoch).whenComplete(() {
      if (identical(_cleanupWork, work)) _cleanupWork = null;
    });
    _cleanupWork = work;
  }

  Future<void> _cleanupOnce(int epoch) async {
    try {
      await _tearDown();
      if (epoch == _cleanupEpoch) _cleanupPending = false;
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to retire a cancelled connection',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _initialize(int generation) async {
    _log.info("on connect (id=$deviceId)");
    _setConnectionState(.connecting);
    try {
      final transportState = await _transport.connectionState.first;
      _checkConnectionGeneration(generation);
      if (transportState != .connected) {
        await _transport.connect();
        if (generation != _connectionGeneration) {
          // The connect completed after this attempt was cancelled; retire
          // the link it may have opened before failing. New attempts are
          // quarantined until this attempt settles, so this cannot affect a
          // replacement generation.
          await _retireCancelledLink();
        }
      }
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
      await _registerNotifications(generation);
      if (generation != _connectionGeneration) {
        await _unsubscribeStaleNotifications();
        _checkConnectionGeneration(generation);
      }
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
        _markCleanupPending();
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

  Future<void> _registerNotifications(int generation) async {
    await _transport.subscribe(
      serviceIdentifier.long,
      temperatureCharacteristic.long,
      (data) => _parseNotification(generation, data),
    );
  }

  /// Removes a notification subscription installed by a cancelled attempt.
  /// New attempts are quarantined until that attempt settles, so this cannot
  /// remove a replacement generation's subscription.
  Future<void> _unsubscribeStaleNotifications() async {
    try {
      await _transport.unsubscribe(
        serviceIdentifier.long,
        temperatureCharacteristic.long,
      );
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to remove a cancelled temperature subscription',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _retireCancelledLink() async {
    try {
      await _tearDown();
    } catch (error, stackTrace) {
      // The late link is not proven retired; keep the connection quarantined
      // until a later connect confirms the cleanup.
      _markCleanupPending();
      _log.warning(
        'Failed to retire a cancelled connection',
        error,
        stackTrace,
      );
    }
  }

  void _parseNotification(int generation, List<int> data) {
    if (generation != _connectionGeneration ||
        _connectionStateController.value != ConnectionState.connected) {
      return;
    }
    var b = ByteData(2);
    b.setInt8(0, data[1]);
    b.setInt8(1, data[0]);

    _streamSubject.add({'temperature': b.getInt16(0) / 100});
  }

  @override
  DeviceType get type => .sensor;
}
