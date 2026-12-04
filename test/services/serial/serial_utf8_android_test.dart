import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/services/serial/serial_service_android.dart';
// ignore: depend_on_referenced_packages
import 'package:usb_serial/usb_serial.dart';

class _Input extends Stream<Uint8List> {
  final controller = StreamController<Uint8List>.broadcast(sync: true);
  final callbacks = <void Function(Uint8List)>[];
  final errorCallbacks = <Function>[];
  final doneCallbacks = <void Function()>[];

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (onData != null) callbacks.add(onData);
    if (onError != null) errorCallbacks.add(onError);
    if (onDone != null) doneCallbacks.add(onDone);
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class _Port extends Fake implements UsbPort {
  static var nextId = 0;
  _Port() : this._('serial-utf8-${nextId++}');
  _Port._(this.channelName) : controls = UsbPort(channelName);

  final String channelName;
  final UsbPort controls;

  @override
  Future<bool> open() => controls.open();
  @override
  Future<bool> close() => controls.close();
  @override
  Future<void> setDTR(bool value) => controls.setDTR(value);
  @override
  Future<void> setRTS(bool value) => controls.setRTS(value);
  @override
  Future<void> setPortParameters(int baud, int bits, int stop, int parity) =>
      controls.setPortParameters(baud, bits, stop, parity);
  _Input input = _Input();
  final inputs = <_Input>[];

  @override
  Stream<Uint8List> get inputStream => input;

  void prepareOpen() {
    if (input.controller.isClosed) {
      inputs.add(input);
      input = _Input();
    }
  }
}

class _Harness {
  _Harness({bool rawOnly = false, bool listenText = true}) {
    messenger.setMockMethodCallHandler(MethodChannel(port.channelName), (
      call,
    ) async {
      if (call.method == 'open') {
        if (!opening.isCompleted) opening.complete();
        final gate = openGate;
        if (gate != null && !await gate.future) return false;
        port.prepareOpen();
      }
      return true;
    });
    transport = AndroidSerialPort(
      device: UsbDevice(
        '/fixture/utf8',
        0x303a,
        0x1001,
        'Serial UTF8 Fixture',
        'Test',
        1,
        'utf8',
        1,
      ),
      port: port,
      decodeUtf8Text: !rawOnly,
    );
    rawSubscription = transport.rawStream.listen(
      (bytes) => raw.add(bytes.toList()),
    );
    if (listenText) textSubscription = transport.readStream.listen(text.add);
  }

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final port = _Port();
  late final AndroidSerialPort transport;
  final text = <String>[];
  final raw = <List<int>>[];
  final opening = Completer<void>();
  Completer<bool>? openGate;
  late final StreamSubscription<Uint8List> rawSubscription;
  StreamSubscription<String>? textSubscription;

  Future<void> inject(List<int> bytes) async {
    port.input.controller.add(Uint8List.fromList(bytes));
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> dispose() async {
    await rawSubscription.cancel();
    await textSubscription?.cancel();
    await transport.dispose();
    await port.input.controller.close();
    for (final input in port.inputs) {
      await input.controller.close();
    }
    messenger.setMockMethodCallHandler(MethodChannel(port.channelName), null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sample = 'R café € 😀\u001b[31mred\u001b[0m\n';
  final bytes = utf8.encode(sample);

  test('Android preserves Unicode at every possible two-chunk split', () async {
    for (var split = 0; split <= bytes.length; split++) {
      final harness = _Harness();
      try {
        await harness.transport.connect();
        await harness.inject(bytes.sublist(0, split));
        await harness.inject(bytes.sublist(split));
        expect(
          harness.text.join(),
          sample,
          reason: 'UTF8-1331: Android split $split loses valid text',
        );
        expect(harness.raw.expand((chunk) => chunk), bytes);
      } finally {
        await harness.dispose();
      }
    }
  });

  test('Android preserves bytewise Unicode and ANSI bytes', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.transport.connect();
    for (final byte in bytes) {
      await harness.inject([byte]);
    }
    expect(
      harness.text.join(),
      sample,
      reason: 'UTF8-1331: bytewise Unicode is lost',
    );
    expect(harness.raw.expand((chunk) => chunk), bytes);
  });

  test('Android preserves coalesced Unicode records', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.transport.connect();
    await harness.inject(utf8.encode('$sample$sample'));
    expect(harness.text.join(), '$sample$sample');
  });

  test(
    'Android retains incomplete characters without losing preceding ASCII',
    () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      await harness.transport.connect();
      await harness.inject([0x52, 0x20, 0xf0, 0x9f]);
      expect(
        harness.text.join(),
        'R ',
        reason: 'UTF8-1331: incomplete character discards preceding ASCII',
      );
      await harness.inject([0x98, 0x80, 0x0a]);
      expect(harness.text.join(), 'R 😀\n');
    },
  );

  for (final invalid in <List<int>>[
    [0xff],
    [0x80],
    [0xc0, 0xaf],
    [0xe2, 0x28, 0xa1],
  ]) {
    test(
      'Android preserves valid text around malformed bytes $invalid',
      () async {
        final harness = _Harness();
        addTearDown(harness.dispose);
        final payload = [0x52, 0x20, ...invalid, 0x20, 0x6f, 0x6b, 0x0a];
        await harness.transport.connect();
        await harness.inject(payload);
        await harness.inject(utf8.encode('R recovery\n'));
        expect(
          harness.text.join(),
          '${utf8.decode(payload, allowMalformed: true)}R recovery\n',
          reason:
              'UTF8-1331: malformed sequence discards surrounding valid text',
        );
        expect(harness.raw.expand((chunk) => chunk), [
          ...payload,
          ...utf8.encode('R recovery\n'),
        ]);
      },
    );
  }

  test('Android reconnect cannot complete a prior-session character', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.transport.connect();
    await harness.inject([0xc3]);
    expect(harness.text, isEmpty);
    await harness.transport.disconnect();
    await harness.transport.connect();
    final payload = [0xa9, ...utf8.encode('R new\n')];
    await harness.inject(payload);
    expect(
      harness.text.join(),
      utf8.decode(payload, allowMalformed: true),
      reason: 'UTF8-1331: reconnect discards new text or retains prior-session bytes',
    );
  });

  for (final loss in ['error', 'completion']) {
    test('Android $loss resets the decoder before reconnect', () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      await harness.transport.connect();
      await harness.inject([0xf0, 0x9f]);
      final disconnected = harness.transport.connectionState.firstWhere(
        (state) => state == ConnectionState.disconnected,
      );
      if (loss == 'error') {
        harness.port.input.controller.addError(StateError('injected USB loss'));
      } else {
        await harness.port.input.controller.close();
      }
      await disconnected;
      await harness.transport.connect();
      final payload = [0x98, 0x80, ...utf8.encode('R fresh\n')];
      await harness.inject(payload);
      expect(
        harness.text.join(),
        utf8.decode(payload, allowMalformed: true),
        reason: 'UTF8-1331: $loss contaminates replacement text',
      );
    });
  }

  test('Android ignores a captured callback from a replaced reader', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.transport.connect();
    final oldCallback = harness.port.input.callbacks.single;
    await harness.inject([0xc3]);
    await harness.transport.disconnect();
    await harness.transport.connect();
    harness.raw.clear();
    oldCallback(Uint8List.fromList(utf8.encode('R stale\n')));
    await harness.inject(utf8.encode('R new\n'));
    expect(
      harness.text.join(),
      'R new\n',
      reason: 'UTF8-1331: old callback publishes into new session',
    );
    expect(harness.raw.expand((chunk) => chunk), utf8.encode('R new\n'));
  });

  for (final event in ['error', 'completion']) {
    test(
      'Android ignores a captured $event callback from a replaced reader',
      () async {
        final harness = _Harness();
        addTearDown(harness.dispose);
        await harness.transport.connect();
        final oldError = harness.port.input.errorCallbacks.single;
        final oldDone = harness.port.input.doneCallbacks.single;
        await harness.transport.disconnect();
        await harness.transport.connect();
        if (event == 'error') {
          Function.apply(oldError, [StateError('stale USB error')]);
        } else {
          oldDone();
        }
        await harness.inject(utf8.encode('R current\n'));
        expect(
          await harness.transport.connectionState.first,
          ConnectionState.connected,
          reason: 'UTF8-1331: old $event callback disconnects replacement',
        );
        expect(harness.text.join(), 'R current\n');
      },
    );
  }

  test(
    'Android raw-only mode preserves all bytes without text conversion',
    () async {
      final harness = _Harness(rawOnly: true);
      addTearDown(harness.dispose);
      await harness.transport.connect();
      const chunks = <List<int>>[
        [0xc3],
        [0xa9, 0xff],
        [0x00, 0x80, 0x0a],
      ];
      for (final chunk in chunks) {
        await harness.inject(chunk);
      }
      expect(harness.text, isEmpty);
      expect(harness.raw, chunks);
    },
  );

  test('Android raw stream does not require text subscribers', () async {
    final harness = _Harness(listenText: false);
    addTearDown(harness.dispose);
    await harness.transport.connect();
    await harness.inject([0xc3]);
    await harness.inject([0xa9, 0xff]);
    expect(harness.raw, [
      [0xc3],
      [0xa9, 0xff],
    ]);
  });

  test(
    'Android cancelled opening does not retain decoder state on retry',
    () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      harness.openGate = Completer<bool>();
      final connecting = harness.transport.connect();
      final rejected = expectLater(connecting, throwsStateError);
      await harness.opening.future;
      await harness.transport.disconnect();
      harness.openGate!.complete(true);
      await rejected;
      harness.openGate = null;
      await harness.transport.connect();
      await harness.inject(utf8.encode(sample));
      expect(harness.text.join(), sample);
    },
  );
}
