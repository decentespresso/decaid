import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/sensor/sensor_basket.dart';
import 'package:reaprime/src/models/device/impl/sensor/serial_line_buffer.dart';

import '../../helpers/fake_sensor_serial_transport.dart';

const _record = '24 24.69 0.04 0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms';
const _channelKeys = ['temperature', 'pressure', 'weight', 'weightFlow'];
const _recoveryRecord = '7 18.2 2.0 3.0 4.0\n';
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
  StreamSubscription<Map<String, dynamic>>? _subscription;

  Future<void> connect() async {
    await sensor.onConnect();
    _subscription ??= sensor.data.listen(snapshots.add);
    await _settle();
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
}
