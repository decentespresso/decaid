import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_compare.dart';

import '../helpers/dial_harness.dart';

typedef _Run = ({ui.PointMode mode, Float32List points, Color color});

class _RecordingCanvas implements Canvas {
  final runs = <_Run>[];
  final calls = <Symbol>[];

  @override
  void drawRawPoints(ui.PointMode mode, Float32List points, Paint paint) =>
      runs.add((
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

_RecordingCanvas _painted(WidgetTester tester, String key) {
  final canvas = _RecordingCanvas();
  tester
      .widget<CustomPaint>(dialKey(key))
      .painter!
      .paint(canvas, tester.getSize(dialKey(key)));
  return canvas;
}

DialHarness _twoShots({
  int heating = 4,
  int otherHeating = 24,
  bool otherScale = true,
}) {
  final dial = DialHarness();
  dial.storage.shots['new'] = dial.shot(
    'new',
    heatingSamples: heating,
    annotations: const ShotAnnotations(
      actualDoseWeight: 18.5,
      actualYield: 36.4,
      enjoyment: 8,
    ),
    workflow: dial.current.copyWith(
      context: const WorkflowContext(grinderSetting: '2.4'),
    ),
  );
  dial.storage.shots['old'] = dial.shot(
    'old',
    heatingSamples: otherHeating,
    withScale: otherScale,
    at: DateTime(2026, 12, 20, 7, 20),
    annotations: const ShotAnnotations(
      actualDoseWeight: 18,
      actualYield: 35.8,
      enjoyment: 6,
    ),
    workflow: dial.current.copyWith(
      context: const WorkflowContext(grinderSetting: '2.5'),
    ),
  );
  return dial;
}

Future<void> _compare(WidgetTester tester, DialHarness dial) async {
  await dial.pump(tester);
  await tapKey(tester, 'home-last-shot');
  await dial.settle(tester);
  await tapKey(tester, 'shot-compare-open');
  await dial.settle(tester);
}

Finder _inTable(String text) => find.descendant(
  of: dialKey('shot-compare-table'),
  matching: find.text(text),
);

void main() {
  test('different heating times both start at first flow', () {
    for (final heating in [0, 4, 24]) {
      final measurements = sampleShot(heatingSamples: heating);
      final samples = CurveSamples.fromMeasurements(measurements);
      expect(firstFlowIndex(measurements), heating);
      expect(samples.seconds.first, 0);
      expect(samples.length, 120 - heating);
      expect(
        samples.pressure.first,
        closeTo(measurements[heating].machine.pressure, 1e-6),
      );
      samples.dispose();
    }
  });

  testWidgets('both curves are drawn from the same first-flow line', (
    tester,
  ) async {
    await _compare(tester, _twoShots());
    final theme = DialTheme.darkGlass;
    final runs = _painted(tester, 'shot-curves-series').runs;
    final solid = runs.firstWhere(
      (run) =>
          run.mode == ui.PointMode.polygon &&
          run.color.toARGB32() == theme.seriesPressure.toARGB32(),
    );
    final dashed = runs.firstWhere(
      (run) =>
          run.mode == ui.PointMode.lines &&
          run.color.toARGB32() ==
              theme.seriesPressure.withValues(alpha: 0.55).toARGB32(),
    );
    expect(dashed.points[0], solid.points[0]);
    double end(_Run run) => run.points[run.points.length - 2];
    final plot = tester.getSize(dialKey('shot-curves-series')).width - 96;
    expect(end(solid) - solid.points[0], closeTo(plot * 28.75 / 30, 0.5));
    expect(end(dashed) - dashed.points[0], closeTo(plot * 23.75 / 30, 3));
    expect(dialKey('shot-compare-table'), findsOneWidget);
  });

  testWidgets('defaults to the previous shot and shows the differences', (
    tester,
  ) async {
    final dial = _twoShots();
    await _compare(tester, dial);
    for (final text in [
      '28.8 s',
      '23.8 s',
      '+5 s',
      '+0.5 g',
      '36.4 g',
      '+0.6 g',
      '-0.1',
      '+2',
      'same',
    ]) {
      expect(_inTable(text), findsOneWidget, reason: text);
    }
    await tapKey(tester, 'dial-panel-back');
    expect(dialKey('shot-history-panel'), findsOneWidget);
    expect(dialKey('shot-detail-title'), findsOneWidget);
  });

  testWidgets('dragging shows both shots at that moment', (tester) async {
    await _compare(tester, _twoShots());
    final chart = tester.getRect(dialKey('shot-compare-scrub'));
    final drag = await tester.startGesture(chart.center);
    await drag.moveBy(const Offset(30, 0));
    await drag.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(dialKey('shot-compare-moment'), findsOneWidget);
    expect(find.textContaining('At 1'), findsOneWidget);
    await drag.up();
    await tester.pump();
    expect(dialKey('shot-compare-table'), findsOneWidget);
  });

  testWidgets('Change picks another shot from the list', (tester) async {
    final dial = _twoShots();
    dial.storage.shots['other'] = dial.shot(
      'other',
      workflow: dial.current.copyWith(
        profile: dial.current.profile.copyWith(title: 'Blooming'),
      ),
    );
    await _compare(tester, dial);
    await tapKey(tester, 'shot-compare-change');
    expect(dialKey('shot-compare-prompt'), findsOneWidget);
    await tester.enterText(dialKey('shot-search'), 'bloom');
    await tester.pump(const Duration(milliseconds: 300));
    await dial.settle(tester);
    await tester.tap(find.text('Blooming'));
    await dial.settle(tester);
    expect(
      find.descendant(
        of: dialKey('shot-compare-reference'),
        matching: find.text('Blooming'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialKey('shot-compare-shot'),
        matching: find.text(dial.current.profile.title),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a recipe without an earlier shot asks for one', (tester) async {
    final dial = DialHarness();
    dial.storage.shots['only'] = dial.shot('only');
    await _compare(tester, dial);
    expect(dialKey('shot-compare-prompt'), findsOneWidget);
    await tapKey(tester, 'shot-compare-cancel');
    expect(dialKey('shot-detail-title'), findsOneWidget);
  });

  testWidgets('the summary compares the shot that just finished', (
    tester,
  ) async {
    final dial = DialHarness();
    await dial.pump(tester);
    await dial.finishShot(tester, 'fresh');
    expect(dialKey('summary-compare'), findsNothing);
    await dial.persistence.persistShot(dial.shot('fresh'));
    dial.storage.shots['before'] = dial.shot(
      'before',
      at: DateTime(2026, 12, 19, 8),
    );
    await dial.settle(tester);
    await tapKey(tester, 'summary-compare');
    await dial.settle(tester);
    expect(dialKey('shot-compare'), findsOneWidget);
    expect(
      find.descendant(
        of: dialKey('shot-compare-shot'),
        matching: find.textContaining('Today'),
      ),
      findsOneWidget,
    );
  });

  for (final finish in DialFinish.values) {
    testWidgets('${finish.wireName} separates the shots by line style', (
      tester,
    ) async {
      final dial = _twoShots(otherScale: false);
      await dial.settings.setDialThemeFinish(finish.wireName);
      await _compare(tester, dial);
      final theme = DialTheme.of(finish);
      final series = _painted(tester, 'shot-curves-series');
      Iterable<int> colors(ui.PointMode mode) => series.runs
          .where((run) => run.mode == mode)
          .map((run) => run.color.toARGB32());
      int faded(Color color) => color.withValues(alpha: 0.55).toARGB32();
      expect(
        colors(ui.PointMode.polygon),
        unorderedEquals([
          theme.seriesPressure.toARGB32(),
          theme.seriesFlow.toARGB32(),
          theme.seriesWeight.toARGB32(),
          theme.seriesTemperature.toARGB32(),
        ]),
      );
      expect(
        colors(ui.PointMode.lines),
        unorderedEquals([
          faded(theme.seriesPressure),
          faded(theme.seriesFlow),
          faded(theme.seriesTemperature),
        ]),
      );
      for (final layer in [series, _painted(tester, 'shot-curves-grid')]) {
        expect(layer.calls, isNot(contains(#saveLayer)));
      }
      expect(find.byType(BackdropFilter), findsNothing);
      expectTouchTargets(tester, finish.label);
    });
  }

  for (final (style, text) in [
    ('multi-word', 'The Extraordinarily Long Seasonal Recipe ' * 3),
    ('unbroken', 'Unbroken${'X' * 112}'),
  ]) {
    testWidgets('$style text fits compare in every finish', (tester) async {
      final dial = DialHarness();
      dial.workflow.updateWorkflow(
        profile: dial.current.profile.copyWith(title: text),
        context: WorkflowContext(
          grinderSetting: text,
          coffeeName: text,
          coffeeRoaster: text,
        ),
      );
      dial.storage.shots['a'] = dial.shot('a');
      dial.storage.shots['b'] = dial.shot('b');
      await _compare(tester, dial);
      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        await dial.settle(tester);
        expect(dialKey('shot-compare'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: finish.label);
        await tapKey(tester, 'shot-compare-change');
        expect(tester.takeException(), isNull, reason: finish.label);
        expectTouchTargets(tester, '${finish.label} choosing');
        await tester.tap(
          find
              .descendant(
                of: dialKey('shot-history-list'),
                matching: find.byType(InkWell),
              )
              .at(1),
        );
        await dial.settle(tester);
      }
    });
  }

  test('differences are taken from the displayed figures', () {
    expect(formatDifference(28.44, 28.36, ' s'), 'same');
    expect(formatDifference(30.5, 28.4, ' s'), '+2.1 s');
    expect(formatDifference(17, 18.5, ' g'), '-1.5 g');
    expect(formatDifference(null, 18, ' g'), '-');
  });
}
