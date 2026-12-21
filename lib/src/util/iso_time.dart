/// ISO-8601 / RFC 3339 timestamps that always say which time zone they are in.
///
/// Dart's [DateTime.toIso8601String] writes a local time with no offset at all
/// (`2026-08-18T10:49:12.057802`), so whoever reads it (another app, a website
/// the shot is uploaded to) cannot tell when the shot actually happened. It is
/// also not valid RFC 3339, which the REST spec promises (`format: date-time`).
///
/// [toIso8601WithOffset] keeps the local wall-clock digits, so the string still
/// reads as the time on the machine, and appends the UTC offset that was in
/// force at that moment: `2026-08-18T10:49:12.057802+02:00`. UTC values keep
/// their `Z`.
String toIso8601WithOffset(DateTime t) {
  if (t.isUtc) return t.toIso8601String();
  final offset = t.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  final hh = (minutes ~/ 60).toString().padLeft(2, '0');
  final mm = (minutes % 60).toString().padLeft(2, '0');
  return '${t.toIso8601String()}$sign$hh:$mm';
}

/// Parses a record timestamp from JSON without changing which moment it names.
///
/// - `…Z` (UTC) stays a UTC [DateTime], as [DateTime.parse] has always returned,
///   so a UTC record read back and written again keeps its stored form.
/// - `…+02:00` / `…-07:00` (an explicit offset, what [toIso8601WithOffset]
///   writes) becomes a local [DateTime] for the same moment, so it displays in
///   the device's time zone rather than as UTC digits.
/// - No zone at all (older exports and API clients) is read as local time, as
///   [DateTime.parse] does.
DateTime parseIso8601Timestamp(String s) {
  final t = DateTime.parse(s);
  if (!t.isUtc) return t;
  final trimmed = s.trimRight();
  final explicitUtc = trimmed.endsWith('Z') || trimmed.endsWith('z');
  return explicitUtc ? t : t.toLocal();
}
