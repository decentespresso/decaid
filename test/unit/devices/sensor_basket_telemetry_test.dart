import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/sensor/sensor_basket.dart';
import 'package:reaprime/src/models/device/impl/sensor/serial_line_buffer.dart';

import '../../helpers/fake_sensor_serial_transport.dart';

const _record = '24 24.69 0.04 0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms';
const _channelKeys = ['temperature', 'pressure', 'weight', 'weightFlow'];
const _recoveryBody = '7 18.2 2.0 3.0 4.0';
const _recoveryRecord = '$_recoveryBody\n';
const _validPrefix = '24 24.69 0.04 0.00 0.00 ';

String _paddedLine(int length) =>
    _validPrefix + 'x' * (length - _validPrefix.length);

String _spacePadding(int length) => 'x ' * (length ~/ 2);

Future<void> _settle([int turns = 4]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _BasketHarness {
  _BasketHarness() {
    sensor = SensorBasket(transport: transport);
  }

  final FakeSensorSerialTransport transport = FakeSensorSerialTransport();
  late final SensorBasket sensor;
  final List<Map<String, dynamic>> snapshots = [];
  final List<ConnectionState> states = [];
  StreamSubscription<Map<String, dynamic>>? _subscription;
  StreamSubscription<ConnectionState>? _stateSubscription;

  Future<void> connect() async {
    await sensor.onConnect();
    observe();
    await _settle();
  }

  void observe() {
    _subscription ??= sensor.data.listen(snapshots.add);
    _stateSubscription ??= sensor.connectionState.listen(states.add);
  }

  Future<void> reconnect() async {
    await sensor.onConnect();
    await _settle();
  }

  Future<void> disconnect() async {
    await sensor.disconnect();
    await _settle();
  }

  Future<void> inject(String chunk) async {
    transport.injectSerial(chunk);
    await _settle();
  }

  Future<ConnectionState> currentState() => sensor.connectionState.first;

  Future<void> dispose() async {
    await _subscription?.cancel();
    await _stateSubscription?.cancel();
    await transport.dispose();
  }
}

void _expectSnapshot(
  Map<String, dynamic> snapshot, {
  required double? temperature,
  required double? pressure,
  required double? weight,
  required double? weightFlow,
}) {
  expect(snapshot.keys, containsAll(_channelKeys));
  expect(snapshot['timestamp'], isA<String>());
  expect(DateTime.tryParse(snapshot['timestamp'] as String), isNotNull);
  expect(snapshot, containsPair('temperature', temperature));
  expect(snapshot, containsPair('pressure', pressure));
  expect(snapshot, containsPair('weight', weight));
  expect(snapshot, containsPair('weightFlow', weightFlow));
  expect(() => jsonEncode(snapshot), returnsNormally);
}

void main() {
  test('every two-chunk split of a complete record publishes one snapshot', () async {
    final framed = '$_record\n';
    for (var split = 0; split <= framed.length; split++) {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject(framed.substring(0, split));
      await harness.inject(framed.substring(split));

      expect(
        harness.snapshots,
        hasLength(1),
        reason:
            'FRAMING-1309: split at $split of ${framed.length} must yield one snapshot',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 24.69,
        pressure: 0.04,
        weight: 0.00,
        weightFlow: 0.00,
      );
      await harness.dispose();
    }
  });

  test('bytewise delivery publishes the same channel values', () async {
    final harness = _BasketHarness();
    await harness.connect();

    for (final unit in '$_record\n'.split('')) {
      await harness.inject(unit);
    }

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'FRAMING-1309: bytewise delivery must yield one snapshot',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 24.69,
      pressure: 0.04,
      weight: 0.00,
      weightFlow: 0.00,
    );
    await harness.dispose();
  });

  test('records joined by the issue reproducer form one snapshot', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('123 93.5 9.');
    await harness.inject('0 18.2 1.5\n');

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'FRAMING-1309: fragmented record must not be split into two',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 93.5,
      pressure: 9.0,
      weight: 18.2,
      weightFlow: 1.5,
    );
    await harness.dispose();
  });

  test(
    'coalesced records publish ordered snapshots without data loss',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject(
        '1 11.5 1.10 2.20 3.30 bat:4.28V\n'
        '2 12.5 2.10 3.20 4.30 bat:4.28V\n'
        '3 13.5 3.10 4.20 5.30 bat:4.28V\n',
      );

      expect(
        harness.snapshots,
        hasLength(3),
        reason: 'FRAMING-1309: coalesced records must all be published',
      );
      _expectSnapshot(
        harness.snapshots[0],
        temperature: 11.5,
        pressure: 1.10,
        weight: 2.20,
        weightFlow: 3.30,
      );
      _expectSnapshot(
        harness.snapshots[1],
        temperature: 12.5,
        pressure: 2.10,
        weight: 3.20,
        weightFlow: 4.30,
      );
      _expectSnapshot(
        harness.snapshots[2],
        temperature: 13.5,
        pressure: 3.10,
        weight: 4.20,
        weightFlow: 5.30,
      );
      await harness.dispose();
    },
  );

  test('incomplete records publish no snapshots', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject(_record);
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'FRAMING-1309: an unterminated record is not a snapshot',
    );

    await harness.inject('\n');
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'FRAMING-1309: the newline completes the retained record',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 24.69,
      pressure: 0.04,
      weight: 0.00,
      weightFlow: 0.00,
    );
    await harness.dispose();
  });

  test('records below five fields publish no snapshot', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('24 24.69 0.04 0.00\n');

    expect(
      harness.snapshots,
      isEmpty,
      reason: 'FRAMING-1309: a four-field record is not a snapshot',
    );
    await harness.dispose();
  });

  test('preserves channel alignment with repeated whitespace', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('24 24.69 NaN  0.04 0.00 bat:4.28V ...\n');

    expect(harness.snapshots, hasLength(1));
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 24.69,
      pressure: null,
      weight: 0.04,
      weightFlow: 0.00,
    );
    await harness.dispose();
  });

  test('normalizes non-finite and invalid channel readings to null in JSON snapshots', () async {
    for (final slot in [0, 1, 2, 3]) {
      for (final spelling in [
        'NaN',
        'nan',
        'Infinity',
        '-Infinity',
        'garbage',
        '1e999',
      ]) {
        final fields = ['24.69', '0.04', '0.00', '0.00'];
        fields[slot] = '$spelling ';
        final line = '24 ${fields.join(' ')} bat:4.28V chg:Y usb:Y 1 ms\n';
        final harness = _BasketHarness();
        await harness.connect();
        await harness.inject(line);

        final expected = <String, dynamic>{
          'temperature': 24.69,
          'pressure': 0.04,
          'weight': 0.00,
          'weightFlow': 0.00,
        };
        expected[_channelKeys[slot]] = null;

        expect(harness.snapshots, hasLength(1), reason: line);
        final snapshot = harness.snapshots.single;
        expect(snapshot.keys, containsAll(_channelKeys));
        for (final key in _channelKeys) {
          expect(snapshot, containsPair(key, expected[key]), reason: line);
        }
        expect(jsonEncode(snapshot), isNot(contains('NaN')), reason: line);
        expect(jsonEncode(snapshot), isNot(contains('Infinity')), reason: line);
        final timestamp = snapshot['timestamp'];
        expect(timestamp, isA<String>(), reason: line);
        expect(
          DateTime.tryParse(timestamp as String),
          isNotNull,
          reason: 'TIMESTAMP-1309: $line must publish a parseable timestamp',
        );
        await harness.dispose();
      }
    }
  });

  test(
    'oversized malformed input is discarded and the next record recovers',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject('x' * (1 << 16));
      expect(
        harness.snapshots,
        isEmpty,
        reason:
            'OVERSIZE-1309: an unterminated oversized record is not a snapshot',
      );

      await harness.inject('y' * (1 << 16));
      await harness.inject('\n');
      expect(
        harness.snapshots,
        isEmpty,
        reason: 'OVERSIZE-1309: the discarded record must not be published at its newline',
      );

      await harness.inject('$_record\n');
      expect(
        harness.snapshots,
        hasLength(1),
        reason:
            'OVERSIZE-1309: framing must recover at the next record boundary',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 24.69,
        pressure: 0.04,
        weight: 0.00,
        weightFlow: 0.00,
      );
      await harness.dispose();
    },
  );

  test('an oversized record terminated in one chunk is discarded', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject(
      '$_validPrefix${_spacePadding(serialLineLengthLimit + 2)}\n',
    );
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'OVERSIZE-1309: a newline-terminated oversized record must not be published',
    );

    await harness.inject(_recoveryRecord);
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'OVERSIZE-1309: framing must recover at the next record boundary',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test(
    'a retained prefix plus an oversized terminated suffix is discarded',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject('123 93.5 9.');
      await harness.inject('${_spacePadding(serialLineLengthLimit + 4)}\n');
      expect(
        harness.snapshots,
        isEmpty,
        reason: 'OVERSIZE-1309: a valid prefix merged with oversized padding must not be published',
      );

      await harness.inject(_recoveryRecord);
      expect(
        harness.snapshots,
        hasLength(1),
        reason:
            'OVERSIZE-1309: framing must recover at the next record boundary',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test('an oversized record followed by a valid record in one chunk drops only the oversized one', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject(
      '$_validPrefix${_spacePadding(serialLineLengthLimit + 2)}\n'
      '$_recoveryRecord',
    );

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'OVERSIZE-1309: only the oversized record is discarded in a coalesced chunk',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test('every two-chunk split of an oversized record discards it and recovers', () async {
    final oversize = _paddedLine(serialLineLengthLimit + 8);
    for (var split = 0; split <= oversize.length; split++) {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject(oversize.substring(0, split));
      await harness.inject('${oversize.substring(split)}\n');

      expect(
        harness.snapshots,
        isEmpty,
        reason:
            'OVERSIZE-1309: split at $split of ${oversize.length} must not publish the oversized record',
      );

      await harness.inject(_recoveryRecord);
      expect(
        harness.snapshots,
        hasLength(1),
        reason:
            'OVERSIZE-1309: split at $split of ${oversize.length} must recover at the next record boundary',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    }
  });

  test('a record exactly at the length limit is accepted', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('${_paddedLine(serialLineLengthLimit)}\n');
    expect(
      harness.snapshots,
      hasLength(1),
      reason:
          'OVERSIZE-1309: a record of exactly $serialLineLengthLimit code units is framed',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 24.69,
      pressure: 0.04,
      weight: 0.00,
      weightFlow: 0.00,
    );

    await harness.inject('${_paddedLine(serialLineLengthLimit + 1)}\n');
    expect(
      harness.snapshots,
      hasLength(1),
      reason:
          'OVERSIZE-1309: a record one code unit over the limit is discarded',
    );

    await harness.inject(_paddedLine(serialLineLengthLimit));
    await harness.inject('\n');
    expect(
      harness.snapshots,
      hasLength(2),
      reason: 'OVERSIZE-1309: an at-limit record split before its newline is still framed',
    );

    await harness.inject(_paddedLine(serialLineLengthLimit + 1));
    await harness.inject('\n');
    expect(
      harness.snapshots,
      hasLength(2),
      reason: 'OVERSIZE-1309: an over-limit record split before its newline is discarded',
    );
    await harness.dispose();
  });

  test('disconnect discards the incomplete record', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('123 93.5 9.');
    await harness.disconnect();
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'RESET-1309: an incomplete record carries no snapshot',
    );

    await harness.reconnect();
    await harness.inject('7 18.2 2.0 3.0 4.0\n');

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'RESET-1309: the previous session bytes must not be prepended',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test(
    'stream error discards the incomplete record before reconnecting',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject('123 93.5 9.');
      harness.transport.failSerial(StateError('serial read failed'));
      await _settle();
      expect(await harness.currentState(), ConnectionState.disconnected);
      expect(
        harness.snapshots,
        isEmpty,
        reason: 'RESET-1309: an error must not publish the retained bytes',
      );

      await harness.reconnect();
      await harness.inject('7 18.2 2.0 3.0 4.0\n');

      expect(
        harness.snapshots,
        hasLength(1),
        reason:
            'RESET-1309: error reset must discard the previous session bytes',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test('stream completion discards the incomplete record', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('123 93.5 9.');
    await harness.transport.closeSerial();
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'RESET-1309: completion must not publish the retained bytes',
    );

    await harness.reconnect();
    await harness.inject('7 18.2 2.0 3.0 4.0\n');

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'RESET-1309: completion reset must discard the previous bytes',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test('transport disconnection discards the incomplete record before reconnecting', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('123 93.5 9.');
    harness.transport.dropTransportConnection();
    await _settle();

    expect(
      await harness.currentState(),
      ConnectionState.disconnected,
      reason: 'TRANSPORT-LOSS-1309: a transport-initiated disconnect must invalidate the session',
    );
    expect(
      harness.transport.disconnectCalls,
      0,
      reason: 'TRANSPORT-LOSS-1309: a transport that reported the loss is not disconnected again',
    );
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'TRANSPORT-LOSS-1309: the retained bytes carry no snapshot',
    );

    await harness.reconnect();
    await harness.inject('7 18.2 2.0 3.0 4.0\n');

    expect(
      harness.snapshots,
      hasLength(1),
      reason:
          'TRANSPORT-LOSS-1309: the new session publishes exactly one snapshot',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test('transport disconnection during an oversized discard recovers at the next record', () async {
    final harness = _BasketHarness();
    await harness.connect();

    await harness.inject('x' * (1 << 16));
    harness.transport.dropTransportConnection();
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);

    await harness.reconnect();
    await harness.inject(_recoveryRecord);

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'TRANSPORT-LOSS-1309: oversized discard state must not survive the session',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test(
    'repeated transport disconnection notifications clean up once',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      await harness.inject('123 93.5 9.');
      harness.transport.dropTransportConnection();
      harness.transport.dropTransportConnection();
      harness.transport.dropTransportConnection();
      await _settle();

      expect(await harness.currentState(), ConnectionState.disconnected);
      expect(
        harness.transport.disconnectCalls,
        0,
        reason: 'TRANSPORT-LOSS-1309: repeated loss notifications must not disconnect the transport',
      );
      expect(harness.snapshots, isEmpty);

      await harness.reconnect();
      await harness.inject(_recoveryRecord);

      expect(harness.snapshots, hasLength(1));
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test('concurrent connect attempts install one session', () async {
    final harness = _BasketHarness();
    await Future.wait([harness.sensor.onConnect(), harness.sensor.onConnect()]);
    harness.observe();
    await _settle();

    expect(
      harness.transport.connectCalls,
      1,
      reason:
          'CONNECT-SESSION-1309: overlapping connects must share one session',
    );

    await harness.inject(_recoveryRecord);

    expect(
      harness.snapshots,
      hasLength(1),
      reason:
          'CONNECT-SESSION-1309: one record must publish exactly one snapshot',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );

    harness.transport.dropTransportConnection();
    await _settle();
    expect(
      await harness.currentState(),
      ConnectionState.disconnected,
      reason: 'CONNECT-SESSION-1309: the single session is the one that ends',
    );
    await harness.dispose();
  });

  test(
    'disconnect during connect fails and a later connect recovers',
    () async {
      final harness = _BasketHarness();
      harness.observe();
      harness.transport.holdConnect();

      final connecting = harness.sensor.onConnect();
      await harness.transport.connectStarted;

      await harness.sensor.disconnect();
      harness.transport.releaseConnect();

      await expectLater(
        connecting,
        throwsA(isA<StateError>()),
        reason:
            'CONNECT-CANCEL-1309: a cancelled connect must not report success',
      );
      await _settle();
      expect(await harness.currentState(), ConnectionState.disconnected);

      await harness.reconnect();
      await harness.inject(_recoveryRecord);

      expect(harness.snapshots, hasLength(1));
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test('overlapping disconnects share one transport close', () async {
    final harness = _BasketHarness();
    await harness.connect();

    harness.transport.holdDisconnect();
    final first = harness.sensor.disconnect();
    final second = harness.sensor.disconnect();
    harness.transport.releaseDisconnect();
    await Future.wait([first, second]);
    await _settle();

    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'CLEANUP-IDEMPOTENT-1309: overlapping disconnects must share one transport close',
    );
    expect(await harness.currentState(), ConnectionState.disconnected);

    await harness.reconnect();
    await harness.inject(_recoveryRecord);

    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'CLEANUP-IDEMPOTENT-1309: the shared close must not block reconnecting',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test('explicit disconnect after a transport loss does not close the transport again', () async {
    final harness = _BasketHarness();
    await harness.connect();

    harness.transport.dropTransportConnection();
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);

    await harness.disconnect();

    expect(
      harness.transport.disconnectCalls,
      0,
      reason: 'CLEANUP-IDEMPOTENT-1309: a transport that reported the loss is never disconnected again',
    );
    await harness.dispose();
  });

  test(
    'explicit disconnect after a read error shares the transport close',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      harness.transport.failSerial(StateError('serial read failed'));
      await _settle();
      expect(
        harness.transport.disconnectCalls,
        1,
        reason:
            'CLEANUP-IDEMPOTENT-1309: a read error closes the transport once',
      );

      await harness.sensor.disconnect();
      await _settle();

      expect(
        harness.transport.disconnectCalls,
        1,
        reason: 'CLEANUP-IDEMPOTENT-1309: read-error cleanup and the explicit disconnect share one close',
      );
      await harness.dispose();
    },
  );

  test(
    'read subscription is cancelled while state cancellation is pending',
    () async {
      final harness = _BasketHarness();
      await harness.connect();

      harness.transport.holdConnectionStateCancel();
      final ending = harness.sensor.disconnect();

      expect(
        harness.transport.activeConnectionStateSubscriptions,
        1,
        reason:
            'CLEANUP-DETACH-1309: the state cancellation is held by the gate',
      );
      expect(
        harness.transport.activeReadSubscriptions,
        0,
        reason: 'CLEANUP-DETACH-1309: the read subscription is cancelled without awaiting the state cancellation',
      );

      harness.transport.releaseConnectionStateCancel();
      await ending;
      await _settle();

      expect(harness.transport.activeReadSubscriptions, 0);
      expect(harness.transport.activeConnectionStateSubscriptions, 0);
      await harness.dispose();
    },
  );

  test('reconnect waits for the pending transport close', () async {
    final harness = _BasketHarness();
    await harness.connect();

    harness.transport.holdDisconnect();
    final ending = harness.sensor.disconnect();

    Object? connectError;
    final connecting = harness.sensor.onConnect().catchError((Object error) {
      connectError = error;
    });
    await _settle();

    expect(
      harness.transport.connectCalls,
      1,
      reason: 'CONNECT-CLOSE-1309: a connect must not race a transport close that is still pending',
    );

    harness.transport.releaseDisconnect();
    await ending;
    await connecting;
    await _settle();

    expect(connectError, isNull);
    expect(harness.transport.connectCalls, 2);
    expect(await harness.currentState(), ConnectionState.connected);

    await harness.inject(_recoveryRecord);
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'CONNECT-CLOSE-1309: the waited reconnect publishes exactly one snapshot',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );
    await harness.dispose();
  });

  test(
    'a transport loss while the connection is in flight fails the connect',
    () async {
      final harness = _BasketHarness();
      harness.observe();
      harness.transport.holdConnect();

      final connecting = harness.sensor.onConnect();
      await harness.transport.connectStarted;
      harness.transport.reportTransportDisconnected();
      await _settle();
      harness.transport.releaseConnect();

      await expectLater(
        connecting,
        throwsA(isA<StateError>()),
        reason: 'CONNECT-LOSS-1309: a transport lost while connecting must not report success',
      );
      await _settle();

      expect(
        harness.states,
        isNot(contains(ConnectionState.connected)),
        reason: 'CONNECT-LOSS-1309: no stale connected state reaches consumers',
      );
      expect(await harness.currentState(), ConnectionState.disconnected);
      expect(
        harness.transport.disconnectCalls,
        0,
        reason: 'CONNECT-LOSS-1309: the transport that reported the loss is not disconnected again',
      );
      expect(
        harness.transport.activeReadSubscriptions,
        0,
        reason: 'CONNECT-LOSS-1309: the cancelled connect installs no read subscription',
      );

      await harness.reconnect();
      await harness.inject(_recoveryRecord);

      expect(
        harness.snapshots,
        hasLength(1),
        reason: 'CONNECT-LOSS-1309: the retried connect publishes exactly one snapshot',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test(
    'a failed transport connection leaves no session and a retry connects',
    () async {
      final harness = _BasketHarness();
      harness.observe();

      harness.transport.failNextConnect(
        StateError('Failed to open serial port'),
      );
      await expectLater(
        harness.sensor.onConnect(),
        throwsA(isA<StateError>()),
        reason: 'CONNECT-RETRY-1309: a genuine open failure reaches the caller',
      );
      await _settle();

      expect(harness.states, isNot(contains(ConnectionState.connected)));
      expect(
        harness.transport.activeConnectionStateSubscriptions,
        0,
        reason: 'CONNECT-RETRY-1309: a failed connect leaves no transport-state subscription',
      );
      expect(harness.transport.activeReadSubscriptions, 0);

      await harness.reconnect();
      await harness.inject(_recoveryRecord);

      expect(
        harness.snapshots,
        hasLength(1),
        reason: 'CONNECT-RETRY-1309: the retried connect publishes exactly one snapshot',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      expect(harness.transport.activeReadSubscriptions, 1);
      await harness.dispose();
    },
  );

  test(
    'transport loss during an in-flight connection fails the connect',
    () async {
      final harness = _BasketHarness();
      harness.observe();
      harness.transport.holdConnect();

      final connecting = harness.sensor.onConnect();
      await harness.transport.connectStarted;
      harness.transport.dropTransportConnection();
      harness.transport.releaseConnect();

      await expectLater(
        connecting,
        throwsA(isA<StateError>()),
        reason: 'CONNECT-LOSS-1309: a transport lost while connecting must not report success',
      );
      await _settle();

      expect(harness.states, isNot(contains(ConnectionState.connected)));
      expect(
        harness.transport.activeReadSubscriptions,
        0,
        reason: 'CONNECT-LOSS-1309: the cancelled connect installs no read subscription',
      );
      expect(harness.transport.activeConnectionStateSubscriptions, 0);

      await harness.reconnect();
      await harness.inject(_recoveryRecord);

      expect(
        harness.snapshots,
        hasLength(1),
        reason: 'CONNECT-LOSS-1309: the retried connect publishes exactly one snapshot',
      );
      _expectSnapshot(
        harness.snapshots.single,
        temperature: 18.2,
        pressure: 2.0,
        weight: 3.0,
        weightFlow: 4.0,
      );
      await harness.dispose();
    },
  );

  test('stale read callbacks from an ending session publish nothing', () async {
    final harness = _BasketHarness();
    await harness.connect();
    await harness.inject('123 93.5 9.');

    harness.transport.holdReadCancel();
    harness.transport.holdConnectionStateCancel();
    final ending = harness.sensor.disconnect();

    harness.transport.injectSerial('0 18.2 1.5\n');
    harness.transport.failSerial(StateError('stale read failure'));
    await harness.transport.closeSerial();
    await _settle();

    expect(
      harness.snapshots,
      isEmpty,
      reason: 'STALE-CALLBACK-1309: an ended session publishes no stale data or retained bytes',
    );
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-CALLBACK-1309: stale error and completion do not close the transport again',
    );

    harness.transport.releaseReadCancel();
    harness.transport.releaseConnectionStateCancel();
    await ending;
    await _settle();
    expect(harness.snapshots, isEmpty);
    await harness.dispose();
  });

  test('delayed cancellation and stale state callbacks keep the replacement session', () async {
    final harness = _BasketHarness();
    await harness.connect();
    await harness.inject('123 93.5 9.');

    harness.transport.holdReadCancel();
    harness.transport.holdConnectionStateCancel();
    final ending = harness.sensor.disconnect();
    expect(await harness.currentState(), ConnectionState.disconnected);

    harness.transport.dropTransportConnection();
    await _settle();
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'STALE-CALLBACK-1309: a stale state callback publishes nothing',
    );
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-CALLBACK-1309: a stale state callback does not close the transport again',
    );

    await harness.reconnect();
    expect(await harness.currentState(), ConnectionState.connected);

    await harness.inject(_recoveryRecord);
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'STALE-CALLBACK-1309: ended-session bytes are not prepended to the replacement',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );

    harness.transport.releaseReadCancel();
    harness.transport.releaseConnectionStateCancel();
    await ending;
    await _settle();

    expect(
      await harness.currentState(),
      ConnectionState.connected,
      reason: 'STALE-CALLBACK-1309: delayed cancellation completion must not publish disconnected',
    );
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-CALLBACK-1309: delayed cancellation must not close the replacement transport',
    );
    expect(harness.snapshots, hasLength(1));
    expect(
      harness.transport.activeReadSubscriptions,
      1,
      reason:
          'STALE-CALLBACK-1309: only the replacement read subscription remains',
    );
    expect(harness.transport.activeConnectionStateSubscriptions, 1);

    await harness.inject(_recoveryRecord);
    expect(
      harness.snapshots,
      hasLength(2),
      reason: 'STALE-CALLBACK-1309: the replacement session still publishes',
    );
    await harness.dispose();
  });

  test('stale session callbacks delivered after a replacement exists are ignored', () async {
    final harness = _BasketHarness();
    await harness.connect();
    await harness.inject('123 93.5 9.');

    final staleRead = harness.transport.capturedReadHandlers.first;
    final staleState = harness.transport.capturedConnectionStateHandlers.first;

    harness.transport.holdReadCancel();
    harness.transport.holdConnectionStateCancel();
    final ending = harness.sensor.disconnect();
    expect(await harness.currentState(), ConnectionState.disconnected);
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-REPLACEMENT-1309: the ending session closes the transport once',
    );

    await harness.reconnect();
    expect(await harness.currentState(), ConnectionState.connected);
    await harness.inject(_recoveryBody);
    expect(
      harness.snapshots,
      isEmpty,
      reason: 'STALE-REPLACEMENT-1309: an incomplete replacement record publishes nothing',
    );

    staleRead.deliverData('0 99.9 8.8 7.7 6.6\n');
    staleRead.deliverError(StateError('stale read failure'));
    staleRead.deliverDone();
    staleState.deliverData(ConnectionState.disconnected);
    await _settle();

    expect(
      harness.snapshots,
      isEmpty,
      reason: 'STALE-REPLACEMENT-1309: stale session data, error and completion publish nothing',
    );
    expect(
      await harness.currentState(),
      ConnectionState.connected,
      reason: 'STALE-REPLACEMENT-1309: a stale state callback does not publish disconnected',
    );
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-REPLACEMENT-1309: stale error, completion and state do not close the replacement transport',
    );
    expect(
      harness.transport.activeReadSubscriptions,
      2,
      reason:
          'STALE-REPLACEMENT-1309: the ending read subscription is still live',
    );
    expect(harness.transport.activeConnectionStateSubscriptions, 2);

    await harness.inject('\n');
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'STALE-REPLACEMENT-1309: the replacement completes exactly one fresh record',
    );
    _expectSnapshot(
      harness.snapshots.single,
      temperature: 18.2,
      pressure: 2.0,
      weight: 3.0,
      weightFlow: 4.0,
    );

    harness.transport.releaseReadCancel();
    harness.transport.releaseConnectionStateCancel();
    await ending;
    await _settle();

    expect(
      await harness.currentState(),
      ConnectionState.connected,
      reason: 'STALE-REPLACEMENT-1309: delayed cancellation completion keeps the replacement connected',
    );
    expect(
      harness.transport.disconnectCalls,
      1,
      reason: 'STALE-REPLACEMENT-1309: delayed cancellation completion closes no transport',
    );
    expect(
      harness.snapshots,
      hasLength(1),
      reason: 'STALE-REPLACEMENT-1309: delayed cancellation completion publishes nothing stale',
    );
    expect(
      harness.transport.activeReadSubscriptions,
      1,
      reason: 'STALE-REPLACEMENT-1309: only the replacement read subscription remains',
    );
    expect(harness.transport.activeConnectionStateSubscriptions, 1);

    await harness.inject(_recoveryRecord);
    expect(
      harness.snapshots,
      hasLength(2),
      reason: 'STALE-REPLACEMENT-1309: the replacement session still publishes its own records',
    );

    await harness.disconnect();
    expect(
      await harness.currentState(),
      ConnectionState.disconnected,
      reason:
          'STALE-REPLACEMENT-1309: the replacement session disconnects cleanly',
    );
    expect(
      harness.transport.disconnectCalls,
      2,
      reason: 'STALE-REPLACEMENT-1309: the replacement close reaches the transport a second time',
    );
    expect(
      harness.transport.activeReadSubscriptions,
      0,
      reason: 'STALE-REPLACEMENT-1309: the replacement close releases its read subscription',
    );
    expect(
      harness.transport.activeConnectionStateSubscriptions,
      0,
      reason: 'STALE-REPLACEMENT-1309: the replacement close releases its state subscription',
    );
    await harness.dispose();
  });
}
