import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/import/parsers/shot_v2_json_parser.dart';
import 'package:reaprime/src/import/parsers/tcl_shot_parser.dart';

import 'helpers/synthetic_de1app_history.dart';

const _sampleCount = 600;
const _iterations = 50;

({double average, double max}) _measure(void Function() parse) {
  parse();
  var total = 0.0;
  var max = 0.0;
  for (var i = 0; i < _iterations; i++) {
    final watch = Stopwatch()..start();
    parse();
    watch.stop();
    final ms = watch.elapsedMicroseconds / 1000;
    total += ms;
    if (ms > max) max = ms;
  }
  return (average: total / _iterations, max: max);
}

void main() {
  group('de1app shot parse cost', () {
    test('records the parse cost of a legacy .shot', () {
      final content = syntheticLegacyShot(
        1699432544,
        sampleCount: _sampleCount,
      );
      final full = _measure(() => TclShotParser.parse(content));
      final metadata = _measure(
        () => TclShotParser.parse(content, metadataOnly: true),
      );

      // ignore: avoid_print
      print(
        'legacy full: avg ${full.average.toStringAsFixed(2)} ms, '
        'max ${full.max.toStringAsFixed(2)} ms; '
        'metadata only: avg ${metadata.average.toStringAsFixed(2)} ms, '
        'max ${metadata.max.toStringAsFixed(2)} ms',
      );

      expect(metadata.average, lessThan(full.average));
      expect(full.average, lessThan(100), reason: 'coarse regression guard');
    });

    test('records the parse cost of a v2 .json', () {
      final content = syntheticV2Shot(1710510622, sampleCount: _sampleCount);
      final parsed = _measure(() {
        ShotV2JsonParser.parse(jsonDecode(content) as Map<String, dynamic>);
      });

      // ignore: avoid_print
      print(
        'v2: avg ${parsed.average.toStringAsFixed(2)} ms, '
        'max ${parsed.max.toStringAsFixed(2)} ms',
      );

      expect(parsed.average, lessThan(100), reason: 'coarse regression guard');
    });
  });
}
