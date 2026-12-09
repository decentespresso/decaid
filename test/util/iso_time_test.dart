import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/util/iso_time.dart';

void main() {
  group('toIso8601WithOffset', () {
    test('local time keeps its wall-clock digits and gains an offset', () {
      final t = DateTime(2026, 8, 18, 10, 49, 12);
      final s = toIso8601WithOffset(t);
      expect(s, startsWith('2026-08-18T10:49:12.000'));
      expect(s, matches(RegExp(r'[+-]\d{2}:\d{2}$')));
      // It names the same instant as the DateTime it came from.
      expect(DateTime.parse(s).isAtSameMomentAs(t), isTrue);
    });

    test('UTC time keeps its Z', () {
      expect(
        toIso8601WithOffset(DateTime.utc(2026, 8, 18, 8, 49, 12)),
        '2026-08-18T08:49:12.000Z',
      );
    });
  });

  group('parseIso8601Local', () {
    test('an offset timestamp comes back as the same local instant', () {
      final t = DateTime(2026, 8, 18, 10, 49, 12);
      final back = parseIso8601Local(toIso8601WithOffset(t));
      expect(back.isUtc, isFalse);
      expect(back, t);
    });

    test('a legacy timestamp with no offset still reads as local', () {
      final back = parseIso8601Local('2026-08-18T10:49:12.057802');
      expect(back.isUtc, isFalse);
      expect(back.hour, 10);
    });
  });
}
