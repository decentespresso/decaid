import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/charts/shot_curves_chart.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';

import '../helpers/dial_harness.dart';

typedef _Points = ({ui.PointMode mode, Float32List points, Color color});

class _RecordingCanvas implements Canvas {
  final List<_Points> points = [];
  final List<Symbol> calls = [];

  @override
  void drawRawPoints(ui.PointMode mode, Float32List points, Paint paint) =>
      this.points.add((
        mode: mode,
        points: Float32List.fromList(points),
        color: paint.color,
      ));

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName);
    return null;
  }
}

CurveSamples _samples({bool withScale = true}) => CurveSamples.fromMeasurements(
  sampleShot(withScale: withScale),
  weightTarget: 36,
  temperatureTarget: 93,
);

Future<void> _pump(
  WidgetTester tester,
  DialTheme theme,
  CurveSamples samples,
) async {
  tester.view.physicalSize = const Size(400, 360);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: DialThemeScope(
        theme: theme,
        child: RepaintBoundary(
          key: const Key('chart-frame'),
          child: ColoredBox(
            color: theme.backdrop[1],
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: ShotCurvesChart(
                samples: samples,
                strips: espressoStrips(hasWeight: samples.hasWeight),
                semanticsLabel: 'Shot chart',
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

_RecordingCanvas _paintLayer(WidgetTester tester, String key) {
  final finder = find.byKey(Key(key));
  final canvas = _RecordingCanvas();
  tester
      .widget<CustomPaint>(finder)
      .painter!
      .paint(canvas, tester.getSize(finder));
  return canvas;
}

void main() {
  for (final finish in DialFinish.values) {
    for (final withScale in [true, false]) {
      final name =
          '${finish.wireName}_${withScale ? 'with_scale' : 'no_scale'}';
      testWidgets('golden $name', (tester) async {
        final samples = _samples(withScale: withScale);
        await _pump(tester, DialTheme.of(finish), samples);
        await expectLater(
          find.byKey(const Key('chart-frame')),
          matchesGoldenFile('goldens/shot_curves_$name.png'),
        );
        await tester.pumpWidget(const SizedBox());
        samples.dispose();
      }, skip: !Platform.isMacOS);
    }

    testWidgets('${finish.wireName} draws every series in its own colour', (
      tester,
    ) async {
      final theme = DialTheme.of(finish);
      await _pump(tester, theme, _samples());
      final series = _paintLayer(tester, 'shot-curves-series');
      final solid = series.points
          .where((run) => run.mode == ui.PointMode.polygon)
          .map((run) => run.color.toARGB32());
      expect(
        solid,
        unorderedEquals([
          theme.seriesPressure.toARGB32(),
          theme.seriesFlow.toARGB32(),
          theme.seriesWeight.toARGB32(),
          theme.seriesTemperature.toARGB32(),
        ]),
      );
      for (final layer in [series, _paintLayer(tester, 'shot-curves-grid')]) {
        expect(layer.calls, isNot(contains(#saveLayer)));
        expect(layer.calls, isNot(contains(#drawPath)));
      }
    });
  }

  testWidgets('without a scale there is no weight line or strip', (
    tester,
  ) async {
    await _pump(tester, DialTheme.darkGlass, _samples(withScale: false));
    final colors = _paintLayer(
      tester,
      'shot-curves-series',
    ).points.map((run) => run.color.toARGB32());
    expect(
      colors,
      isNot(contains(DialTheme.darkGlass.seriesWeight.toARGB32())),
    );
  });

  testWidgets('an uncontrolled target breaks the line instead of reaching 0', (
    tester,
  ) async {
    final samples = CurveSamples(capacity: 40)..reset(temperatureTarget: 93);
    for (var i = 0; i < 40; i++) {
      samples.add(
        seconds: i / 2,
        pressure: 9,
        flow: 2,
        temperature: 93,
        targetPressure: i < 10 || i >= 30 ? 9 : 0,
      );
    }
    await _pump(tester, DialTheme.darkGlass, samples);
    final targets = _paintLayer(
      tester,
      'shot-curves-series',
    ).points.firstWhere((run) => run.mode == ui.PointMode.lines);
    final xs = [
      for (var i = 0; i < targets.points.length; i += 2) targets.points[i],
    ];
    final ys = {
      for (var i = 1; i < targets.points.length; i += 2)
        targets.points[i].round(),
    };
    expect(ys, hasLength(1));
    var widest = 0.0;
    for (var i = 1; i < xs.length; i++) {
      if (xs[i] - xs[i - 1] > widest) widest = xs[i] - xs[i - 1];
    }
    expect(widest, greaterThan(60));
  });

  testWidgets('a new sample repaints the lines but not the grid', (
    tester,
  ) async {
    final samples = CurveSamples(capacity: 40)..reset(temperatureTarget: 93);
    await _pump(tester, DialTheme.darkGlass, samples);
    RenderObject layer(String key) => tester.renderObject(find.byKey(Key(key)));
    void add(double seconds) =>
        samples.add(seconds: seconds, pressure: 9, flow: 2, temperature: 93);

    add(1);
    expect(layer('shot-curves-series').debugNeedsPaint, isTrue);
    expect(layer('shot-curves-grid').debugNeedsPaint, isFalse);
    await tester.pump();
    add(31);
    expect(layer('shot-curves-grid').debugNeedsPaint, isTrue);
    await tester.pump();
  });

  test('a moment maps to the nearest sample and stops at the end', () {
    final samples = CurveSamples(capacity: 4)..reset();
    for (var i = 0; i < 4; i++) {
      samples.add(seconds: i / 2, pressure: 9, flow: 2, temperature: 93);
    }
    expect(samples.indexAt(0), 0);
    expect(samples.indexAt(0.6), 1);
    expect(samples.indexAt(0.9), 2);
    expect(samples.indexAt(1.9), 3);
    expect(samples.indexAt(2.1), isNull);
    expect((CurveSamples()..reset()).indexAt(0), isNull);
  });
}
