import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/decent_temp/temperature.dart';

import '../../helpers/fake_ble_transport.dart';

class _TempTransport extends FakeBleTransport {
  _TempTransport({bool connected = false}) {
    if (!connected) emitConnectionState(ConnectionState.disconnected);
  }

  int subscribeCalls = 0;
  bool failSubscribe = false;
  Completer<void>? subscriptionGate;
  final subscriptionStarted = Completer<void>();
  Completer<void>? discoveryGate;
  final discoveryStarted = Completer<void>();

  @override
  Future<void> connect() async {
    await super.connect();
    emitConnectionState(ConnectionState.connected);
  }

  @override
  Future<void> disconnect() async {
    await super.disconnect();
    subscribers.clear();
    emitConnectionState(ConnectionState.disconnected);
  }

  @override
  Future<List<String>> discoverServices() async {
    if (!discoveryStarted.isCompleted) discoveryStarted.complete();
    await discoveryGate?.future;
    return [DecentTemp.serviceIdentifier.long];
  }

  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {
    subscribeCalls++;
    if (!subscriptionStarted.isCompleted) subscriptionStarted.complete();
    await subscriptionGate?.future;
    if (failSubscribe) throw StateError('subscription failed');
    await super.subscribe(serviceUUID, characteristicUUID, callback);
  }

  void emitTemperature(int hundredths) {
    final payload = ByteData(2)..setInt16(0, hundredths, Endian.little);
    subscribers[DecentTemp.temperatureCharacteristic.long]!(
      payload.buffer.asUint8List(),
    );
  }
}

void main() {
  late _TempTransport transport;
  late DecentTemp sensor;

  void setUpSensor({
    bool connected = false,
    Duration? initializationTeardownWait,
  }) {
    transport = _TempTransport(connected: connected);
    sensor = initializationTeardownWait == null
        ? DecentTemp(transport: transport)
        : DecentTemp(
            transport: transport,
            initializationTeardownWait: initializationTeardownWait,
          );
    addTearDown(() async {
      await sensor.disconnect();
      await transport.dispose();
    });
  }

  test('publishes connected only after one shared initialization', () async {
    setUpSensor();
    transport.subscriptionGate = Completer<void>();
    final first = sensor.onConnect();
    final repeated = sensor.onConnect();
    await transport.subscriptionStarted.future;

    expect(await sensor.connectionState.first, ConnectionState.connecting);
    transport.subscriptionGate!.complete();
    await Future.wait([first, repeated]);
    await sensor.onConnect();

    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.connectCalls, 1);
    expect(transport.subscribeCalls, 1);

    final data = sensor.data.first;
    transport.emitTemperature(2345);
    expect(await data, {'temperature': 23.45});
  });

  test('initializes an existing BLE link without opening it again', () async {
    setUpSensor(connected: true);
    await sensor.onConnect();

    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.connectCalls, 0);
    expect(transport.subscribeCalls, 1);
  });

  test('cleans up failed initialization and allows a retry', () async {
    setUpSensor();
    transport.failSubscribe = true;
    await expectLater(sensor.onConnect(), throwsStateError);

    expect(await sensor.connectionState.first, ConnectionState.disconnected);
    expect(transport.disconnectCalls, 1);

    transport.failSubscribe = false;
    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.subscribeCalls, 2);
  });

  test(
    'manual disconnect and link loss both allow a clean reconnect',
    () async {
      setUpSensor();
      await sensor.onConnect();
      await sensor.disconnect();
      expect(await sensor.connectionState.first, ConnectionState.disconnected);
      await sensor.onConnect();

      final disconnected = sensor.connectionState.firstWhere(
        (state) => state == ConnectionState.disconnected,
      );
      transport.emitConnectionState(ConnectionState.disconnected);
      await disconnected;
      await sensor.onConnect();

      expect(await sensor.connectionState.first, ConnectionState.connected);
      expect(transport.connectCalls, 3);
      expect(transport.subscribeCalls, 3);
      expect(transport.disconnectCalls, 2);
    },
  );

  test('disconnect during initialization fails the connect without a late '
      'connected state', () async {
    setUpSensor();
    final states = <ConnectionState>[];
    final subscription = sensor.connectionState.listen(states.add);
    addTearDown(subscription.cancel);
    transport.subscriptionGate = Completer<void>();
    final connecting = sensor.onConnect();
    final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
    await transport.subscriptionStarted.future;

    final disconnecting = sensor.disconnect();
    transport.subscriptionGate!.complete();
    await disconnecting;
    await cancellation;

    expect(await sensor.connectionState.first, ConnectionState.disconnected);
    expect(states, isNot(contains(ConnectionState.connected)));
    expect(transport.disconnectCalls, 1);
  });

  test('cancellation fails every coalesced connect caller', () async {
    setUpSensor();
    transport.subscriptionGate = Completer<void>();
    final first = sensor.onConnect();
    final repeated = sensor.onConnect();
    final firstFailure = expectLater(first, throwsA(isA<StateError>()));
    final repeatedFailure = expectLater(repeated, throwsA(isA<StateError>()));
    await transport.subscriptionStarted.future;

    final disconnecting = sensor.disconnect();
    transport.subscriptionGate!.complete();
    await disconnecting;
    await firstFailure;
    await repeatedFailure;

    expect(await sensor.connectionState.first, ConnectionState.disconnected);
    expect(transport.disconnectCalls, 1);
  });

  test(
    'disconnect during service discovery fails the connect and allows a retry',
    () async {
      setUpSensor();
      transport.discoveryGate = Completer<void>();
      final connecting = sensor.onConnect();
      final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.discoveryStarted.future;

      final disconnecting = sensor.disconnect();
      transport.discoveryGate!.complete();
      await disconnecting;
      await cancellation;

      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      transport.discoveryGate = null;
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
    },
  );

  test(
    'disconnect is not blocked indefinitely by a wedged initialization',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      final states = <ConnectionState>[];
      final subscription = sensor.connectionState.listen(states.add);
      addTearDown(subscription.cancel);
      transport.subscriptionGate = Completer<void>();
      final connecting = sensor.onConnect();
      final failure = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.subscriptionStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      transport.subscriptionGate!.complete();
      await failure;
      expect(states, isNot(contains(ConnectionState.connected)));
    },
  );

  test('link loss during initialization fails and allows a retry', () async {
    setUpSensor();
    transport.subscriptionGate = Completer<void>();
    final connecting = sensor.onConnect();
    final failure = expectLater(connecting, throwsStateError);
    await transport.subscriptionStarted.future;

    transport.emitConnectionState(ConnectionState.disconnected);
    transport.subscriptionGate!.complete();
    await failure;

    expect(await sensor.connectionState.first, ConnectionState.disconnected);
    expect(transport.disconnectCalls, 1);
    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
  });
}
