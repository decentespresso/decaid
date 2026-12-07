import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/serial/serial_read_session.dart';

void main() {
  const sample = 'R café € 😀\u001b[31mred\u001b[0m\nnext\n';
  final bytes = utf8.encode(sample);

  test('production read seam preserves every Unicode split and raw chunk', () {
    for (var split = 0; split <= bytes.length; split++) {
      final text = <String>[];
      final raw = <Uint8List>[];
      final session = SerialReadSession(onRaw: raw.add, onText: text.add);
      final first = Uint8List.fromList(bytes.sublist(0, split));
      final second = Uint8List.fromList(bytes.sublist(split));
      session.add(first);
      session.add(second);
      expect(
        text.join(),
        sample,
        reason: 'UTF8-1331: shared seam corrupts split $split',
      );
      expect(raw, hasLength(2));
      expect(raw.first, same(first));
      expect(raw.last, same(second));
      expect(raw.expand((chunk) => chunk), bytes);
      session.close();
    }
  });

  test('production read seam emits ASCII without waiting for a newline', () {
    final text = <String>[];
    final session = SerialReadSession(onRaw: (_) {}, onText: text.add);
    session.add(Uint8List.fromList(utf8.encode('R immediate')));
    expect(text.join(), 'R immediate');
    session.close();
  });

  test('production read seam preserves bytewise and coalesced text', () {
    final text = <String>[];
    final session = SerialReadSession(onRaw: (_) {}, onText: text.add);
    for (final byte in bytes) {
      session.add(Uint8List.fromList([byte]));
    }
    session.add(Uint8List.fromList([...bytes, ...bytes]));
    expect(text.join(), '$sample$sample$sample');
    session.close();
  });

  for (final invalid in <List<int>>[
    [0xff],
    [0x80],
    [0xc0, 0xaf],
    [0xed, 0xa0, 0x80],
    [0xe2, 0x28, 0xa1],
  ]) {
    test('production read seam recovers malformed input at every split $invalid', () {
      final payload = [
        ...utf8.encode('R café '),
        ...invalid,
        ...utf8.encode(' € ok\n'),
      ];
      for (var split = 0; split <= payload.length; split++) {
        final text = <String>[];
        final session = SerialReadSession(onRaw: (_) {}, onText: text.add);
        session.add(Uint8List.fromList(payload.sublist(0, split)));
        session.add(Uint8List.fromList(payload.sublist(split)));
        expect(
          text.join(),
          utf8.decode(payload, allowMalformed: true),
          reason:
              'UTF8-1331: malformed sequence loses valid text at split $split',
        );
        session.close();
      }
    });
  }

  test('incomplete code point is retained without premature replacement', () {
    final text = <String>[];
    final session = SerialReadSession(onRaw: (_) {}, onText: text.add);
    session.add(Uint8List.fromList([0xf0, 0x9f]));
    expect(text, isEmpty);
    session.add(Uint8List.fromList([0x98]));
    expect(text, isEmpty);
    session.add(Uint8List.fromList([0x80]));
    expect(text.join(), '😀');
    session.close();
  });

  test('closing discards old tail and makes late input and cleanup inert', () {
    final text = <String>[];
    final raw = <Uint8List>[];
    final old = SerialReadSession(onRaw: raw.add, onText: text.add);
    old.add(Uint8List.fromList([0xc3]));
    old.close();
    old.close();
    expect(text, isEmpty);
    final next = SerialReadSession(onRaw: raw.add, onText: text.add);
    next.add(Uint8List.fromList([0xa9, ...utf8.encode('R fresh\n')]));
    old.add(Uint8List.fromList(utf8.encode('R stale\n')));
    old.close();
    expect(
      text.join(),
      '\ufffdR fresh\n',
      reason: 'UTF8-1331: old read session contaminates replacement',
    );
    expect(raw, hasLength(2));
    next.close();
  });

  test('raw-only mode bypasses decoding without changing byte identity', () {
    final raw = <Uint8List>[];
    final text = <String>[];
    final session = SerialReadSession(
      onRaw: raw.add,
      onText: text.add,
      decodeUtf8Text: false,
    );
    final payload = Uint8List.fromList([0x00, 0xff, 0xc3, 0xa9, 0x80]);
    session.add(payload);
    expect(raw.single, same(payload));
    expect(text, isEmpty);
    session.close();
  });

  test('closing from raw delivery cannot write to a closed decoder', () {
    final text = <String>[];
    late final SerialReadSession session;
    session = SerialReadSession(
      onRaw: (_) => session.close(),
      onText: text.add,
    );
    session.add(Uint8List.fromList(bytes));
    expect(text, isEmpty);
  });

  test(
    'repeated incomplete prefixes recover using bounded standard decoder state',
    () {
      final text = <String>[];
      final session = SerialReadSession(onRaw: (_) {}, onText: text.add);
      for (var index = 0; index < 2048; index++) {
        session.add(Uint8List.fromList([0xe2]));
      }
      session.add(
        Uint8List.fromList([0x82, 0xac, ...utf8.encode('R recovery\n')]),
      );
      expect(text.join(), '${List.filled(2047, '\ufffd').join()}€R recovery\n');
      session.close();
    },
  );

  test('discovery decodes the ordered captures across every Unicode split', () {
    for (var split = 0; split <= bytes.length; split++) {
      final captures = [bytes.sublist(0, split), bytes.sublist(split)];
      expect(
        decodeSerialDiscoveryText(captures),
        sample.split('\n'),
        reason: 'UTF8-1331: discovery corrupts capture split $split',
      );
    }
    expect(
      decodeSerialDiscoveryText(bytes.map((byte) => [byte])),
      sample.split('\n'),
    );
  });

  test('discovery preserves valid detection lines around malformed bytes', () {
    final captures = [
      <int>[0xff],
      utf8.encode('\nR café\n123 93.5 9.0 18.2 1.5\n'),
    ];
    expect(decodeSerialDiscoveryText(captures), [
      '\ufffd',
      'R café',
      '123 93.5 9.0 18.2 1.5',
      '',
    ]);
    expect(
      decodeSerialDiscoveryText([
        [0xe2, 0x82],
      ]),
      ['\ufffd'],
    );
    expect(decodeSerialDiscoveryText([]), ['']);
  });
}
