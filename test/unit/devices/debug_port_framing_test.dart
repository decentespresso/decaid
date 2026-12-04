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
  final List<ConnectionState> states = [];
  StreamSubscription<Map<String, dynamic>>? _subscription;
  StreamSubscription<ConnectionState>? _stateSubscription;

  List<String> get outputs =>
      events.map((event) => event['output'] as String).toList();

  Future<void> connect() async {
    await sensor.onConnect();
    observe();
    await _settle();
  }

  void observe() {
    _subscription ??= sensor.data.listen(events.add);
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

  test(
    'transport disconnection discards the partial line before reconnecting',
    () async {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject('partial-');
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
        harness.events,
        isEmpty,
        reason: 'TRANSPORT-LOSS-1309: the retained bytes carry no event',
      );

      await harness.reconnect();
      await harness.inject('full\n');

      expect(
        harness.outputs,
        ['full'],
        reason:
            'TRANSPORT-LOSS-1309: ended-session bytes must not be prepended',
      );
      await harness.dispose();
    },
  );

  test('transport disconnection during an oversized discard recovers at the next line', () async {
    final harness = _DebugPortHarness();
    await harness.connect();

    await harness.inject('x' * (1 << 16));
    harness.transport.dropTransportConnection();
    await _settle();
    expect(await harness.currentState(), ConnectionState.disconnected);

    await harness.reconnect();
    await harness.inject('recovered\n');

    expect(
      harness.outputs,
      ['recovered'],
      reason: 'TRANSPORT-LOSS-1309: oversized discard state must not survive the session',
    );
    await harness.dispose();
  });

  test(
    'repeated transport disconnection notifications clean up once',
    () async {
      final harness = _DebugPortHarness();
      await harness.connect();

      await harness.inject('partial-');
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
      expect(harness.events, isEmpty);

      await harness.reconnect();
      await harness.inject('recovered\n');

      expect(harness.outputs, ['recovered']);
      await harness.dispose();
    },
  );

  test('concurrent connect attempts install one session', () async {
    final harness = _DebugPortHarness();
    await Future.wait([harness.sensor.onConnect(), harness.sensor.onConnect()]);
    harness.observe();
    await _settle();

    expect(
      harness.transport.connectCalls,
      1,
      reason:
          'CONNECT-SESSION-1309: overlapping connects must share one session',
    );

    await harness.inject('only-once\n');

    expect(harness.outputs, [
      'only-once',
    ], reason: 'CONNECT-SESSION-1309: one line must publish exactly one event');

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
      final harness = _DebugPortHarness();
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
      await harness.inject('full\n');

      expect(harness.outputs, ['full']);
      await harness.dispose();
    },
  );

  test('overlapping disconnects share one transport close', () async {
    final harness = _DebugPortHarness();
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
    await harness.inject('full\n');

    expect(
      harness.outputs,
      ['full'],
      reason: 'CLEANUP-IDEMPOTENT-1309: the shared close must not block reconnecting',
    );
    await harness.dispose();
  });

  test('explicit disconnect after a transport loss does not close the transport again', () async {
    final harness = _DebugPortHarness();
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
      final harness = _DebugPortHarness();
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
      final harness = _DebugPortHarness();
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
    final harness = _DebugPortHarness();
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

    await harness.inject('full\n');
    expect(
      harness.outputs,
      ['full'],
      reason: 'CONNECT-CLOSE-1309: the waited reconnect publishes exactly one event',
    );
    await harness.dispose();
  });

  test('a transport loss while the connection is in flight fails the connect', () async {
    final harness = _DebugPortHarness();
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
    await harness.inject('full\n');

    expect(
      harness.outputs,
      ['full'],
      reason:
          'CONNECT-LOSS-1309: the retried connect publishes exactly one event',
    );
    await harness.dispose();
  });

  test('a failed transport connection leaves no session and a retry connects', () async {
    final harness = _DebugPortHarness();
    harness.observe();

    harness.transport.failNextConnect(StateError('Failed to open serial port'));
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
    await harness.inject('full\n');

    expect(
      harness.outputs,
      ['full'],
      reason:
          'CONNECT-RETRY-1309: the retried connect publishes exactly one event',
    );
    expect(harness.transport.activeReadSubscriptions, 1);
    await harness.dispose();
  });

  test('transport loss during an in-flight connection fails the connect', () async {
    final harness = _DebugPortHarness();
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
    await harness.inject('full\n');

    expect(
      harness.outputs,
      ['full'],
      reason:
          'CONNECT-LOSS-1309: the retried connect publishes exactly one event',
    );
    await harness.dispose();
  });

  test('stale read callbacks from an ending session publish nothing', () async {
    final harness = _DebugPortHarness();
    await harness.connect();
    await harness.inject('parti');

    harness.transport.holdReadCancel();
    harness.transport.holdConnectionStateCancel();
    final ending = harness.sensor.disconnect();

    harness.transport.injectSerial('al\n');
    harness.transport.failSerial(StateError('stale read failure'));
    await harness.transport.closeSerial();
    await _settle();

    expect(
      harness.events,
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
    expect(harness.events, isEmpty);
    await harness.dispose();
  });

  test('delayed cancellation and stale state callbacks keep the replacement session', () async {
    final harness = _DebugPortHarness();
    await harness.connect();
    await harness.inject('parti');

    harness.transport.holdReadCancel();
    harness.transport.holdConnectionStateCancel();
    final ending = harness.sensor.disconnect();
    expect(await harness.currentState(), ConnectionState.disconnected);

    harness.transport.dropTransportConnection();
    await _settle();
    expect(
      harness.events,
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

    await harness.inject('parti');
    expect(
      harness.events,
      isEmpty,
      reason: 'STALE-CALLBACK-1309: ended-session bytes are not prepended to the replacement',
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
    expect(harness.events, isEmpty);
    expect(
      harness.transport.activeReadSubscriptions,
      1,
      reason:
          'STALE-CALLBACK-1309: only the replacement read subscription remains',
    );
    expect(harness.transport.activeConnectionStateSubscriptions, 1);

    await harness.inject('al\n');
    expect(
      harness.outputs,
      ['partial'],
      reason: 'STALE-CALLBACK-1309: the replacement session frames exactly one event',
    );
    await harness.dispose();
  });

  test('stale session callbacks delivered after a replacement exists are ignored', () async {
    final harness = _DebugPortHarness();
    await harness.connect();
    await harness.inject('old');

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
    await harness.inject('parti');
    expect(
      harness.events,
      isEmpty,
      reason: 'STALE-REPLACEMENT-1309: an incomplete replacement record publishes nothing',
    );

    staleRead.deliverData('al\n');
    staleRead.deliverError(StateError('stale read failure'));
    staleRead.deliverDone();
    staleState.deliverData(ConnectionState.disconnected);
    await _settle();

    expect(
      harness.events,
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

    await harness.inject('al\n');
    expect(
      harness.outputs,
      ['partial'],
      reason: 'STALE-REPLACEMENT-1309: the replacement frames exactly one fresh event',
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
      harness.outputs,
      ['partial'],
      reason: 'STALE-REPLACEMENT-1309: delayed cancellation completion publishes nothing stale',
    );
    expect(
      harness.transport.activeReadSubscriptions,
      1,
      reason: 'STALE-REPLACEMENT-1309: only the replacement read subscription remains',
    );
    expect(harness.transport.activeConnectionStateSubscriptions, 1);

    await harness.inject('next\n');
    expect(
      harness.outputs,
      ['partial', 'next'],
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
