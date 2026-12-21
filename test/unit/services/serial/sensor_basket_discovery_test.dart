import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/serial/utils.dart';

void main() {
  group('isSensorBasket', () {
    test('detects a telemetry line with four finite fields', () {
      expect(
        isSensorBasket(['24 24.69 0.04 0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms']),
        isTrue,
      );
    });

    test('detects a line with a non-finite field in every slot', () {
      for (final line in [
        '24 NaN  0.04 0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 NaN  0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 0.04 NaN  0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 0.04 0.00 NaN  bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 nan  0.04 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 Infinity  0.04 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 -Infinity  0.04 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        '24 24.69 NaN  0.00 0.00 bat:4.28V ...',
        '24 24.69 0.04 NaN  0.00 bat:4.28V ...',
        '24 24.69 nan  0.04 0.00 bat:4.28V ...',
      ]) {
        expect(isSensorBasket([line]), isTrue, reason: line);
      }
    });

    test('accepts whitespace separators without shifting fields', () {
      expect(
        isSensorBasket([
          '24\t24.69  0.04\t0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        ]),
        isTrue,
      );
    });

    test('rejects missing fields and malformed field suffixes', () {
      for (final line in [
        '24 24.69 0.04 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        'x 24.69 0.04 0.00 0.00 bat:4.28V',
        '24 24.69 -- 0.00 0.00 bat:4.28V',
        '24 24.69 0.04 0.00 0.00x bat:4.28V',
      ]) {
        expect(isSensorBasket([line]), isFalse, reason: line);
      }
    });

    test('ignores unrelated serial traffic', () {
      expect(isSensorBasket(['<+M>', 'R 1234 5678']), isFalse);
    });
  });

  group('isDecentScale', () {
    test('claims a port that emits the text weight line', () {
      expect(isDecentScale(['1024 Weight: 0.00'], <Uint8List>[]), isTrue);
    });

    test('does not claim a telemetry line', () {
      expect(
        isDecentScale([
          '24 24.69 0.04 0.00 0.00 bat:4.28V chg:Y usb:Y 1 ms',
        ], <Uint8List>[]),
        isFalse,
      );
    });
  });

  group('isDecentScale binary signature', () {
    final frame = Uint8List.fromList([0x03, 0xCE, 0x01, 0xF4, 0x00, 0x00]);

    Uint8List slice(int start, int end) =>
        Uint8List.fromList(frame.sublist(start, end));

    test('recognizes the signature in a single capture', () {
      expect(isDecentScale([], [frame]), isTrue);
    });

    test('recognizes the signature at every two-capture split', () {
      for (var split = 0; split <= frame.length; split++) {
        expect(
          isDecentScale([], [slice(0, split), slice(split, frame.length)]),
          isTrue,
          reason: 'HDS-SPLIT-1309: split at $split must still be recognized',
        );
      }
    });

    test('recognizes the signature under bytewise delivery', () {
      expect(
        isDecentScale([], <Uint8List>[
          for (var i = 0; i < frame.length; i++) slice(i, i + 1),
        ]),
        isTrue,
        reason: 'HDS-SPLIT-1309: bytewise delivery must still be recognized',
      );
    });

    test('recognizes the signature after unrelated prefix bytes', () {
      final prefixed = Uint8List.fromList([0x52, 0x20, 0x31, 0x0A, ...frame]);
      expect(
        isDecentScale([], [prefixed]),
        isTrue,
        reason: 'HDS-SPLIT-1309: an unrelated prefix must not hide the frame',
      );
      for (var split = 0; split <= prefixed.length; split++) {
        expect(
          isDecentScale([], [
            Uint8List.fromList(prefixed.sublist(0, split)),
            Uint8List.fromList(prefixed.sublist(split)),
          ]),
          isTrue,
          reason: 'HDS-SPLIT-1309: prefixed split at $split must be recognized',
        );
      }
    });

    test('recognizes the signature coalesced with trailing text', () {
      final coalesced = Uint8List.fromList([...frame, 0x0A, 0x52, 0x20, 0x31]);
      expect(isDecentScale([], [coalesced]), isTrue);
      expect(
        isDecentScale([], [
          Uint8List.fromList(coalesced.sublist(0, 4)),
          Uint8List.fromList(coalesced.sublist(4)),
        ]),
        isTrue,
        reason: 'HDS-SPLIT-1309: trailing text must not hide the frame',
      );
    });

    test('does not identify incomplete signatures', () {
      expect(isDecentScale([], [slice(0, 5)]), isFalse);
      expect(
        isDecentScale([], <Uint8List>[
          for (var i = 0; i < 5; i++) slice(i, i + 1),
        ]),
        isFalse,
        reason: 'HDS-SPLIT-1309: five captured bytes are not a signature',
      );
      expect(isDecentScale([], []), isFalse);
    });

    test('does not identify unrelated signatures', () {
      for (final capture in [
        [0x04, 0xCE, 0x01, 0xF4, 0x00, 0x00],
        [0x03, 0xCA, 0x01, 0xF4, 0x00, 0x00],
        [0x03, 0xCE, 0x01, 0xF4, 0x00, 0x01],
        [0x03, 0xCE, 0x01, 0xF4, 0x01, 0x00],
      ]) {
        expect(
          isDecentScale([], [Uint8List.fromList(capture)]),
          isFalse,
          reason: 'HDS-NEG-1309: $capture is not the existing signature',
        );
      }
      expect(isDecentScale(['[M] 1234', '<+M>', 'R 1234 5678'], []), isFalse);
    });

    test('separate sessions cannot combine captured bytes', () {
      expect(
        isDecentScale([], [slice(0, 3)]),
        isFalse,
        reason: 'HDS-NEG-1309: a session prefix alone is not a signature',
      );
      expect(
        isDecentScale([], [slice(3, frame.length)]),
        isFalse,
        reason: 'HDS-NEG-1309: a session suffix alone is not a signature',
      );
    });

    test('keeps text-based weight detection alongside bytes', () {
      expect(isDecentScale(['1024 Weight: 0.00'], []), isTrue);
      expect(
        isDecentScale(['1024 Weight: 0.00'], [slice(0, 2)]),
        isTrue,
        reason: 'HDS-NEG-1309: text detection is independent of captures',
      );
    });
  });
}
