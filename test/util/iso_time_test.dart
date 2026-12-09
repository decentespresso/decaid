import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/util/iso_time.dart';

final _zoned = RegExp(r'(Z|[+-]\d{2}:\d{2})$');

void main() {
  group('toIso8601WithOffset', () {
    test('local time keeps its wall-clock digits and gains an offset', () {
      final t = DateTime(2026, 8, 18, 10, 49, 12);
      final s = toIso8601WithOffset(t);
      expect(s, startsWith('2026-08-18T10:49:12.000'));
      expect(s, matches(RegExp(r'[+-]\d{2}:\d{2}$')));
      expect(DateTime.parse(s).isAtSameMomentAs(t), isTrue);
    });

    test('UTC time keeps its Z', () {
      expect(
        toIso8601WithOffset(DateTime.utc(2026, 8, 18, 8, 49, 12)),
        '2026-08-18T08:49:12.000Z',
      );
    });

    test(
      'local times on both sides of a DST change name the right instant',
      () {
        // Whatever the process zone, each local moment round-trips exactly.
        for (final t in [
          DateTime(2026, 3, 29, 1, 30),
          DateTime(2026, 3, 29, 3, 30),
          DateTime(2026, 10, 25, 1, 30),
          DateTime(2026, 10, 25, 3, 30),
        ]) {
          final s = toIso8601WithOffset(t);
          expect(s, matches(_zoned));
          expect(DateTime.parse(s).isAtSameMomentAs(t), isTrue, reason: s);
        }
      },
    );
  });

  group('parseIso8601Timestamp', () {
    test('Z stays UTC', () {
      final t = parseIso8601Timestamp('2026-08-18T08:49:12.000Z');
      expect(t.isUtc, isTrue);
      expect(t, DateTime.utc(2026, 8, 18, 8, 49, 12));
    });

    test(
      'positive, negative and fractional offsets become local, same instant',
      () {
        const cases = {
          '2026-08-18T10:49:12.000+02:00': '2026-08-18T08:49:12.000Z',
          '2026-08-18T01:49:12.000-07:00': '2026-08-18T08:49:12.000Z',
          '2026-08-18T14:34:12.000+05:45': '2026-08-18T08:49:12.000Z',
          '2026-08-17T23:19:12.000-09:30': '2026-08-18T08:49:12.000Z',
          '2026-10-25T02:30:00.000+02:00': '2026-10-25T00:30:00.000Z',
          '2026-10-25T02:30:00.000+01:00': '2026-10-25T01:30:00.000Z',
        };
        cases.forEach((input, utc) {
          final t = parseIso8601Timestamp(input);
          expect(t.isUtc, isFalse, reason: input);
          expect(
            t.isAtSameMomentAs(DateTime.parse(utc)),
            isTrue,
            reason: input,
          );
        });
      },
    );

    test('a local time round-trips to an equal local DateTime', () {
      final t = DateTime(2026, 8, 18, 10, 49, 12, 57, 802);
      final back = parseIso8601Timestamp(toIso8601WithOffset(t));
      expect(back.isUtc, isFalse);
      expect(back, t);
    });

    test('a legacy timestamp with no offset still reads as local', () {
      final back = parseIso8601Timestamp('2026-08-18T10:49:12.057802');
      expect(back.isUtc, isFalse);
      expect(back.hour, 10);
      expect(back.microsecond, 802);
    });
  });
}
