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
  Completer<void>? connectGate;
  final connectStarted = Completer<void>();
  Completer<void>? disconnectGate;
  final disconnectStarted = Completer<void>();
  bool unsubscribeSupported = false;
  int unsubscribeCalls = 0;
  bool failDisconnect = false;
  int disconnectAttempts = 0;
  Object? lastTeardownError;

  @override
  Future<void> connect() async {
    if (!connectStarted.isCompleted) connectStarted.complete();
    await connectGate?.future;
    await super.connect();
    emitConnectionState(ConnectionState.connected);
  }

  @override
  Future<void> disconnect() async {
    disconnectAttempts++;
    if (!disconnectStarted.isCompleted) disconnectStarted.complete();
    await disconnectGate?.future;
    if (failDisconnect) {
      final error = StateError('teardown failed');
      lastTeardownError = error;
      throw error;
    }
    await super.disconnect();
    subscribers.clear();
    emitConnectionState(ConnectionState.disconnected);
  }

  @override
  Future<void> unsubscribe(
    String serviceUUID,
    String characteristicUUID,
  ) async {
    unsubscribeCalls++;
    if (!unsubscribeSupported) {
      return super.unsubscribe(serviceUUID, characteristicUUID);
    }
    subscribers.remove(characteristicUUID);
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
      await pumpEventQueue();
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
    await cancellation;

    transport.subscriptionGate!.complete();
    await disconnecting;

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
    await firstFailure;
    await repeatedFailure;

    transport.subscriptionGate!.complete();
    await disconnecting;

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
      await cancellation;

      transport.discoveryGate!.complete();
      await disconnecting;

      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      transport.discoveryGate = null;
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
    },
  );

  test(
    'a timed-out cancellation is quarantined and never joins a retry',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      final states = <ConnectionState>[];
      final stateSubscription = sensor.connectionState.listen(states.add);
      addTearDown(stateSubscription.cancel);
      final readings = <Map<String, dynamic>>[];
      final dataSubscription = sensor.data.listen(readings.add);
      addTearDown(dataSubscription.cancel);

      transport.subscriptionGate = Completer<void>();
      final first = sensor.onConnect();
      final firstFailure = expectLater(first, throwsA(isA<StateError>()));
      await transport.subscriptionStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      await firstFailure;
      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      // The cancelled attempt is still blocked; a retry must fail promptly
      // instead of silently joining it.
      await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));
      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      // Releasing the old attempt must not publish connected, emit readings,
      // or tear the transport down a second time. The fake does not support
      // unsubscribe here, so the stale callback remains installed and the
      // generation fence is what drops the late frame.
      transport.subscriptionGate!.complete();
      await pumpEventQueue();
      transport.emitTemperature(2000);
      await pumpEventQueue();
      expect(states, isNot(contains(ConnectionState.connected)));
      expect(readings, isEmpty);
      expect(transport.disconnectCalls, 1);

      // A fresh attempt now starts from scratch and delivers readings.
      transport.subscriptionGate = null;
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
      transport.emitTemperature(2210);
      await pumpEventQueue();
      expect(readings, isNotEmpty);
      expect(readings.last, {'temperature': 22.1});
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

  test('retries fail promptly while confirmed teardown is pending', () async {
    setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
    transport.subscriptionGate = Completer<void>();
    transport.disconnectGate = Completer<void>();
    final connecting = sensor.onConnect();
    final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
    await transport.subscriptionStarted.future;

    final disconnecting = sensor.disconnect();
    await transport.disconnectStarted.future;
    await cancellation;
    expect(transport.connectCalls, 1);

    // Teardown is still pending: a retry must fail promptly instead of
    // queueing behind the confirmed teardown.
    await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));
    expect(transport.connectCalls, 1);

    // Releasing teardown while the cancelled initialization is still
    // blocked keeps the retry failing promptly (quarantine).
    transport.disconnectGate!.complete();
    await disconnecting;
    await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));

    // Once the old attempt settles, a fresh connect works.
    transport.subscriptionGate!.complete();
    await pumpEventQueue();
    transport.subscriptionGate = null;
    transport.disconnectGate = null;
    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
  });

  test(
    'a cancelled subscription is removed when the transport supports it',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      transport.unsubscribeSupported = true;
      transport.subscriptionGate = Completer<void>();
      final first = sensor.onConnect();
      final failure = expectLater(first, throwsA(isA<StateError>()));
      await transport.subscriptionStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      await failure;

      transport.subscriptionGate!.complete();
      await pumpEventQueue();

      expect(transport.unsubscribeCalls, 1);
      expect(
        transport.subscribers.containsKey(
          DecentTemp.temperatureCharacteristic.long,
        ),
        isFalse,
      );
    },
  );

  test('a teardown failure while initialization is held is reported, not unhandled', () async {
    setUpSensor();
    transport.failDisconnect = true;
    transport.subscriptionGate = Completer<void>();
    final connecting = sensor.onConnect();
    final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
    await transport.subscriptionStarted.future;

    final disconnecting = sensor.disconnect();
    await cancellation;
    // The teardown fails immediately while the initialization is still
    // held; the error must be observed by disconnect, not escape into the
    // zone as an unhandled asynchronous error.
    await pumpEventQueue();
    expect(await sensor.connectionState.first, ConnectionState.disconnected);

    transport.subscriptionGate!.complete();
    await expectLater(
      disconnecting,
      throwsA(same(transport.lastTeardownError)),
    );

    transport.failDisconnect = false;
    transport.subscriptionGate = null;
    final connectCallsBefore = transport.connectCalls;
    // Recovery is explicit: the first request fails promptly while starting
    // the cleanup; it must not connect or reuse the unretired link.
    await expectLater(
      sensor.onConnect().timeout(const Duration(seconds: 1)),
      throwsA(isA<StateError>()),
    );
    await pumpEventQueue();
    expect(transport.connectCalls, connectCallsBefore);
    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.connectCalls, connectCallsBefore + 1);
  });

  test(
    'a teardown failure after the cancelled initialization settles is reported',
    () async {
      setUpSensor();
      transport.failDisconnect = true;
      transport.disconnectGate = Completer<void>();
      transport.subscriptionGate = Completer<void>();
      final connecting = sensor.onConnect();
      final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.subscriptionStarted.future;

      final disconnecting = sensor.disconnect();
      await transport.disconnectStarted.future;
      await cancellation;
      transport.subscriptionGate!.complete();
      await pumpEventQueue();
      // The initialization has settled; let the teardown fail now.
      transport.disconnectGate!.complete();
      Object? disconnectError;
      try {
        await disconnecting;
        fail('disconnect should fail');
      } catch (error) {
        disconnectError = error;
      }
      expect(disconnectError, same(transport.lastTeardownError));

      transport.failDisconnect = false;
      transport.disconnectGate = null;
      transport.subscriptionGate = null;
      final connectCallsBefore = transport.connectCalls;
      await expectLater(
        sensor.onConnect().timeout(const Duration(seconds: 1)),
        throwsA(isA<StateError>()),
      );
      await pumpEventQueue();
      expect(transport.connectCalls, connectCallsBefore);
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
      expect(transport.connectCalls, connectCallsBefore + 1);
    },
  );

  test(
    'a failed late-link retirement keeps the quarantine until cleanup succeeds',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      transport.connectGate = Completer<void>();
      final connecting = sensor.onConnect();
      final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.connectStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      await cancellation;
      expect(await sensor.connectionState.first, ConnectionState.disconnected);

      // The late connect completes after teardown and its retirement fails.
      transport.failDisconnect = true;
      transport.connectGate!.complete();
      await pumpEventQueue();

      // The link is not proven retired: retries fail promptly and start the
      // cleanup, which also fails while the fake keeps failing.
      await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));
      await pumpEventQueue();

      transport.failDisconnect = false;
      transport.connectGate = null;
      // The next request fails while starting the now-succeeding cleanup.
      await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));
      await pumpEventQueue();

      // Once cleanup is confirmed, a fresh connect works.
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
    },
  );

  test(
    'a held recovery cleanup keeps failing prompt connects without new work',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      transport.connectGate = Completer<void>();
      final connecting = sensor.onConnect();
      final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.connectStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      await cancellation;

      // The late connect completes after teardown and its retirement fails.
      transport.failDisconnect = true;
      transport.connectGate!.complete();
      await pumpEventQueue();
      transport.failDisconnect = false;

      // Hold the recovery cleanup.
      transport.disconnectGate = Completer<void>();
      final connectCallsBefore = transport.connectCalls;
      final subscribeCallsBefore = transport.subscribeCalls;
      final attemptsBefore = transport.disconnectAttempts;

      await expectLater(
        sensor.onConnect().timeout(const Duration(seconds: 1)),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        sensor.onConnect().timeout(const Duration(seconds: 1)),
        throwsA(isA<StateError>()),
      );
      expect(transport.disconnectAttempts, attemptsBefore + 1);
      expect(transport.connectCalls, connectCallsBefore);
      expect(transport.subscribeCalls, subscribeCallsBefore);

      // A disconnect during recovery joins the same cleanup teardown.
      final disconnecting = sensor.disconnect();
      transport.disconnectGate!.complete();
      await disconnecting.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      // Cleanup is confirmed; a fresh explicit connect initializes.
      transport.connectGate = null;
      transport.disconnectGate = null;
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
    },
  );

  test('a successful disconnect confirms a pending cleanup', () async {
    setUpSensor();
    await sensor.onConnect();
    transport.failDisconnect = true;
    await expectLater(sensor.disconnect(), throwsA(isA<StateError>()));
    expect(await sensor.connectionState.first, ConnectionState.disconnected);

    // A repeated explicit disconnect succeeds and confirms the cleanup.
    transport.failDisconnect = false;
    await sensor.disconnect();

    // The next connect must initialize directly, without a spurious
    // recovery-in-progress failure or another cleanup teardown.
    final attemptsBefore = transport.disconnectAttempts;
    final connectCallsBefore = transport.connectCalls;
    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.connectCalls, connectCallsBefore + 1);
    expect(transport.disconnectAttempts, attemptsBefore);
  });

  test('an ordinary failed disconnect keeps the cleanup quarantine', () async {
    setUpSensor();
    await sensor.onConnect();
    transport.failDisconnect = true;
    final attemptsBefore = transport.disconnectAttempts;
    Object? disconnectError;
    try {
      await sensor.disconnect();
      fail('disconnect should fail');
    } catch (error) {
      disconnectError = error;
    }
    expect(disconnectError, same(transport.lastTeardownError));
    expect(transport.disconnectAttempts, attemptsBefore + 1);
    expect(await sensor.connectionState.first, ConnectionState.disconnected);

    transport.failDisconnect = false;
    final connectCallsBefore = transport.connectCalls;
    // The next request fails promptly and starts the cleanup; it must not
    // connect or reuse the unretired link.
    await expectLater(
      sensor.onConnect().timeout(const Duration(seconds: 1)),
      throwsA(isA<StateError>()),
    );
    await pumpEventQueue();
    expect(transport.connectCalls, connectCallsBefore);
    expect(await sensor.connectionState.first, ConnectionState.disconnected);

    await sensor.onConnect();
    expect(await sensor.connectionState.first, ConnectionState.connected);
    expect(transport.connectCalls, connectCallsBefore + 1);
  });

  test(
    'a failed initialization cleanup keeps the cleanup quarantine',
    () async {
      setUpSensor();
      transport.failSubscribe = true;
      transport.failDisconnect = true;
      await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));

      // The failed setup's cleanup also failed; the next request fails
      // promptly and retries the cleanup.
      await expectLater(
        sensor.onConnect().timeout(const Duration(seconds: 1)),
        throwsA(isA<StateError>()),
      );
      await pumpEventQueue();

      transport.failDisconnect = false;
      transport.failSubscribe = false;
      // This request starts the succeeding cleanup and still fails promptly.
      await expectLater(
        sensor.onConnect().timeout(const Duration(seconds: 1)),
        throwsA(isA<StateError>()),
      );
      await pumpEventQueue();

      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
    },
  );

  test(
    'a cancelled connect that completes after teardown retires its link',
    () async {
      setUpSensor(initializationTeardownWait: const Duration(milliseconds: 50));
      final states = <ConnectionState>[];
      final stateSubscription = sensor.connectionState.listen(states.add);
      addTearDown(stateSubscription.cancel);
      final readings = <Map<String, dynamic>>[];
      final dataSubscription = sensor.data.listen(readings.add);
      addTearDown(dataSubscription.cancel);

      transport.connectGate = Completer<void>();
      final connecting = sensor.onConnect();
      final cancellation = expectLater(connecting, throwsA(isA<StateError>()));
      await transport.connectStarted.future;

      await sensor.disconnect().timeout(const Duration(seconds: 5));
      await cancellation;
      expect(await sensor.connectionState.first, ConnectionState.disconnected);
      expect(transport.disconnectCalls, 1);

      // The connect is still blocked; retries fail promptly.
      await expectLater(sensor.onConnect(), throwsA(isA<StateError>()));

      // Let the cancelled connect complete after teardown: the link it
      // opened is retired by a second teardown and nothing leaks.
      transport.connectGate!.complete();
      await pumpEventQueue();
      expect(transport.disconnectCalls, 2);
      expect(states, isNot(contains(ConnectionState.connected)));
      expect(readings, isEmpty);

      // The next attempt starts fresh and delivers readings.
      transport.connectGate = null;
      await sensor.onConnect();
      expect(await sensor.connectionState.first, ConnectionState.connected);
      transport.emitTemperature(2350);
      await pumpEventQueue();
      expect(readings.last, {'temperature': 23.5});
    },
  );
}
