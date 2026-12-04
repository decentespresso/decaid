import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/sensor/debug_port.dart';
import 'package:reaprime/src/models/device/impl/sensor/serial_line_buffer.dart';

import '../../helpers/fake_sensor_serial_transport.dart';

String _paddedLine(int length) => 'x' * length;

Future<void> _settle([int turns = 4]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _DebugPortHarness {
  _DebugPortHarness() {
    sensor = DebugPort(transport: transport);
  }

  final FakeSensorSerialTransport transport = FakeSensorSerialTransport();
  late final DebugPort sensor;
  final List<Map<String, dynamic>> events = [];
  StreamSubscription<Map<String, dynamic>>? _subscription;

  List<String> get outputs =>
      events.map((event) => event['output'] as String).toList();

  Future<void> connect() async {
    await sensor.onConnect();
    _subscription ??= sensor.data.listen(events.add);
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

void main() {
  test('coalesced lines are emitted once each and in order', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('alpha\nbeta\ngamma\n');

    expect(
      harness.outputs,
      ['alpha', 'beta', 'gamma'],
      reason: 'FRAMING-1309: every complete line in one chunk is emitted once',
    );
    for (final event in harness.events) {
      expect(event['timestamp'], isA<String>());
    }
    await harness.dispose();
  });

  test('every two-chunk split emits both lines once and in order', () async {
    const payload = 'first\nsecond\n';
    for (var split = 0; split <= payload.length; split++) {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject(payload.substring(0, split));
      await harness.inject(payload.substring(split));

      expect(
        harness.outputs,
        ['first', 'second'],
        reason:
            'FRAMING-1309: split at $split of ${payload.length} must emit both lines',
      );
      await harness.dispose();
    }
  });

  test('bytewise delivery emits each line once and in order', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    for (final unit in 'first\nsecond\n'.split('')) {
      await harness.inject(unit);
    }

    expect(harness.outputs, [
      'first',
      'second',
    ], reason: 'FRAMING-1309: bytewise delivery must emit both lines');
    await harness.dispose();
  });

  test('strips ANSI escape sequences from assembled lines', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('\x1B[31mred\x1B[0m plain\n');

    expect(harness.outputs, [
      'red plain',
    ], reason: 'ANSI-1309: escape sequences must be removed after assembly');
    await harness.dispose();
  });

  test('strips ANSI escape sequences fragmented across chunks', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('\x1B[');
    await harness.inject('32mgreen');
    await harness.inject('\x1B[0');
    await harness.inject('m tail\n');

    expect(harness.outputs, [
      'green tail',
    ], reason: 'ANSI-1309: a fragmented escape sequence must not leak bytes');
    await harness.dispose();
  });

  test(
    'oversized screen-sized input is discarded and framing recovers',
    () async {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject('x' * (1 << 16));
      expect(
        harness.events,
        isEmpty,
        reason: 'OVERSIZE-1309: an unterminated oversized line is not an event',
      );

      await harness.inject('y' * (1 << 16));
      await harness.inject('\n');
      expect(
        harness.events,
        isEmpty,
        reason: 'OVERSIZE-1309: the discarded line must not be emitted at its newline',
      );

      await harness.inject('recovered\n');
      expect(
        harness.outputs,
        ['recovered'],
        reason: 'OVERSIZE-1309: framing must recover at the next line boundary',
      );
      await harness.dispose();
    },
  );

  test('an oversized line terminated in one chunk is discarded', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('${_paddedLine(serialLineLengthLimit + 1)}\n');
    expect(
      harness.events,
      isEmpty,
      reason: 'OVERSIZE-1309: a newline-terminated oversized line must not be emitted',
    );

    await harness.inject('recovered\n');
    expect(harness.outputs, [
      'recovered',
    ], reason: 'OVERSIZE-1309: framing must recover at the next line boundary');
    await harness.dispose();
  });

  test(
    'a retained prefix plus an oversized terminated suffix is discarded',
    () async {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject('partial-');
      await harness.inject('${_paddedLine(serialLineLengthLimit + 1)}\n');
      expect(
        harness.events,
        isEmpty,
        reason: 'OVERSIZE-1309: a retained prefix merged with oversized padding must not be emitted',
      );

      await harness.inject('recovered\n');
      expect(
        harness.outputs,
        ['recovered'],
        reason: 'OVERSIZE-1309: framing must recover at the next line boundary',
      );
      await harness.dispose();
    },
  );

  test('an oversized line followed by a valid line in one chunk drops only the oversized one', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject(
      '${_paddedLine(serialLineLengthLimit + 1)}\nrecovered\n',
    );

    expect(
      harness.outputs,
      ['recovered'],
      reason: 'OVERSIZE-1309: only the oversized line is discarded in a coalesced chunk',
    );
    await harness.dispose();
  });

  test('every two-chunk split of an oversized line discards it and recovers', () async {
    final oversize = _paddedLine(serialLineLengthLimit + 8);
    for (var split = 0; split <= oversize.length; split++) {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject(oversize.substring(0, split));
      await harness.inject('${oversize.substring(split)}\n');

      expect(
        harness.events,
        isEmpty,
        reason:
            'OVERSIZE-1309: split at $split of ${oversize.length} must not emit the oversized line',
      );

      await harness.inject('recovered\n');
      expect(
        harness.outputs,
        ['recovered'],
        reason:
            'OVERSIZE-1309: split at $split of ${oversize.length} must recover at the next line boundary',
      );
      await harness.dispose();
    }
  });

  test('a line exactly at the length limit is emitted', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('${_paddedLine(serialLineLengthLimit)}\n');
    expect(
      harness.outputs,
      [_paddedLine(serialLineLengthLimit)],
      reason:
          'OVERSIZE-1309: a line of exactly $serialLineLengthLimit code units is framed',
    );

    await harness.inject('${_paddedLine(serialLineLengthLimit + 1)}\n');
    expect(
      harness.events,
      hasLength(1),
      reason: 'OVERSIZE-1309: a line one code unit over the limit is discarded',
    );

    await harness.inject(_paddedLine(serialLineLengthLimit));
    await harness.inject('\n');
    expect(
      harness.events,
      hasLength(2),
      reason: 'OVERSIZE-1309: an at-limit line split before its newline is still emitted',
    );

    await harness.inject(_paddedLine(serialLineLengthLimit + 1));
    await harness.inject('\n');
    expect(
      harness.events,
      hasLength(2),
      reason: 'OVERSIZE-1309: an over-limit line split before its newline is discarded',
    );
    await harness.dispose();
  });

  test('disconnect discards the partial line', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('partial-');
    await harness.disconnect();
    expect(
      harness.events,
      isEmpty,
      reason: 'RESET-1309: a partial line is not an event',
    );

    await harness.reconnect();
    await harness.inject('full\n');

    expect(harness.outputs, [
      'full',
    ], reason: 'RESET-1309: the previous session bytes must not be prepended');
    await harness.dispose();
  });

  test('stream error discards the partial line before reconnecting', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('partial-');
    harness.transport.failSerial(StateError('serial read failed'));
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);
    expect(
      harness.events,
      isEmpty,
      reason: 'RESET-1309: an error must not emit the retained bytes',
    );

    await harness.reconnect();
    await harness.inject('full\n');

    expect(
      harness.outputs,
      ['full'],
      reason: 'RESET-1309: error reset must discard the previous session bytes',
    );
    await harness.dispose();
  });

  test('stream completion discards the partial line', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('partial-');
    await harness.transport.closeSerial();
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);
    expect(
      harness.events,
      isEmpty,
      reason: 'RESET-1309: completion must not emit the retained bytes',
    );

    await harness.reconnect();
    await harness.inject('full\n');

    expect(harness.outputs, [
      'full',
    ], reason: 'RESET-1309: completion reset must discard the previous bytes');
    await harness.dispose();
  });
}
