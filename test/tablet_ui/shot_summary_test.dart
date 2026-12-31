import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/taste_point.dart';
import 'package:reaprime/src/tablet_ui/charts/shot_story_chart.dart';
import 'package:reaprime/src/tablet_ui/summary/taste_field.dart';
import 'package:reaprime/src/tablet_ui/summary/taste_map.dart';

import '../helpers/dial_harness.dart';

String _figure(WidgetTester tester, String id) =>
    tester.widget<Text>(dialKey('chart-$id')).textSpan!.toPlainText();

ChartOverlay? _overlay(WidgetTester tester) =>
    tester.widget<ShotStoryChart>(dialKey('summary-chart')).overlay;

Future<void> _finish(WidgetTester tester, DialHarness dial) async {
  await dial.pump(tester);
  await dial.finishShot(tester, 'today');
  await dial.persistence.persistShot(dial.shot('today'));
  for (var i = 0; i < 12; i++) {
    await tester.pump();
  }
}

Future<void> _openChart(WidgetTester tester) async {
  await tapKey(tester, 'summary-page-chart');
  await tester.pumpAndSettle();
}

Future<Set<String>> _raisedEdges(WidgetTester tester) async {
  final field = find.byWidgetPredicate(
    (widget) => widget is CustomPaint && widget.painter is TasteFieldPainter,
  );
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.ancestor(of: field, matching: find.byType(RepaintBoundary)).first,
  );
  final size = boundary.size;
  final pixels = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = image.width;
    image.dispose();
    return (bytes: bytes!, width: width);
  });
  bool painted(double x, double y) =>
      pixels!.bytes.getUint8((y.round() * pixels.width + x.round()) * 4 + 3) >
      0;
  return {
    if (painted(size.width / 2, 8)) 'strong',
    if (painted(size.width / 2, size.height - 8)) 'watery',
    if (painted(8, size.height / 2 + 40)) 'sour',
    if (painted(size.width - 8, size.height / 2 + 40)) 'bitter',
  };
}

void main() {
  testWidgets('tapping the map logs, moves and clears the taste', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    expect(dialKey('taste-prompt'), findsOneWidget);
    final map = tester.getRect(dialKey('taste-map'));

    await tester.tapAt(map.center);
    await tester.pump();
    expect(dialKey('taste-prompt'), findsNothing);
    expect(
      dialText(tester, 'taste-status'),
      'Logged: balanced. Keep everything the same.',
    );

    await tester.tapAt(map.center + Offset(map.width * 0.15, 0));
    await tester.pump();
    expect(dialText(tester, 'taste-status'), contains('a bit bitter'));

    await tester.tapAt(tester.getCenter(dialKey('taste-marker')));
    await tester.pump();
    expect(dialKey('taste-marker'), findsNothing);

    await tapKey(tester, 'taste-strong');
    await tester.pump(shotReviewSaveDelay);
    await dial.settle(tester);
    expect(
      TastePoint.fromExtras(dial.storage.shots['today']!.annotations?.extras),
      TastePoint(balance: 0, strength: 0.75),
    );
    await tapKey(tester, 'summary-done');
  });

  testWidgets('dragging follows the finger and saves once on release', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    var edits = 0;
    session.addListener(() => edits++);
    final map = tester.getRect(dialKey('taste-map'));

    final drag = await tester.startGesture(map.center);
    await tester.pump();
    expect(dialKey('taste-prompt'), findsNothing);
    expect(
      dialText(tester, 'taste-status'),
      'Balanced. Keep everything the same.',
    );
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.getCenter(dialKey('taste-marker')),
      offsetMoreOrLessEquals(map.center - const Offset(120, 0), epsilon: 0.5),
    );
    expect(
      dialText(tester, 'taste-status'),
      'Very sour. Next time, grind a little finer.',
    );
    expect(edits, 0);
    expect(session.taste, isNull);

    await drag.up();
    await tester.pump();
    expect(edits, 1);
    expect(dialText(tester, 'taste-status'), startsWith('Logged: very sour.'));
    await tester.pumpAndSettle();
    expect(dialKey('taste-map').hitTestable(), findsOneWidget);
    expect(tester.getRect(dialKey('taste-map')), map);
  });

  testWidgets('a drag past the edge stays on the map', (tester) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    final map = tester.getRect(dialKey('taste-map'));

    final drag = await tester.startGesture(map.center);
    await drag.moveTo(map.topRight + const Offset(200, -60));
    await drag.up();
    await tester.pumpAndSettle();
    expect(session.taste, TastePoint(balance: 1, strength: 1));
    expect(map.contains(tester.getCenter(dialKey('taste-marker'))), isTrue);
  });

  testWidgets('the marker drags from where it was gripped', (tester) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    await tester.tapAt(tester.getCenter(dialKey('taste-map')));
    await tester.pumpAndSettle();
    final marker = tester.getCenter(dialKey('taste-marker'));

    final drag = await tester.startGesture(marker + const Offset(10, 0));
    await drag.moveBy(const Offset(4, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(dialKey('taste-marker')), marker);
    await drag.moveBy(const Offset(46, 0));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(dialKey('taste-marker')),
      offsetMoreOrLessEquals(marker + const Offset(50, 0), epsilon: 0.5),
    );
    await drag.up();
    await tester.pumpAndSettle();
    expect(session.taste!.balance, greaterThan(0.2));
  });

  testWidgets('an interrupted drag puts the taste back', (tester) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    await tapKey(tester, 'taste-strong');
    await tester.pumpAndSettle();
    final marker = tester.getCenter(dialKey('taste-marker'));

    final drag = await tester.startGesture(
      tester.getCenter(dialKey('taste-map')),
    );
    await drag.moveBy(const Offset(80, 60));
    await tester.pump();
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(session.taste, TastePoint(balance: 0, strength: 0.75));
    expect(tester.getCenter(dialKey('taste-marker')), marker);
    expect(dialText(tester, 'taste-status'), startsWith('Logged: very strong'));
  });

  testWidgets('a second finger does not disturb a drag', (tester) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    final map = tester.getRect(dialKey('taste-map'));

    final drag = await tester.startGesture(map.center);
    final stray = await tester.startGesture(
      map.topLeft + const Offset(40, 40),
      pointer: 9,
    );
    await stray.moveBy(const Offset(30, 0));
    await stray.up();
    expect(session.taste, isNull);
    await drag.up();
    await tester.pumpAndSettle();
    expect(session.taste, TastePoint(balance: 0, strength: 0));
  });

  testWidgets('the edges a taste leans toward rise while dragging', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final center = tester.getCenter(dialKey('taste-map'));

    final drag = await tester.startGesture(center);
    await tester.pumpAndSettle();
    expect(await _raisedEdges(tester), isEmpty);
    await drag.moveTo(center + const Offset(110, -90));
    await tester.pumpAndSettle();
    expect(await _raisedEdges(tester), {'strong', 'bitter'});
    await drag.moveTo(center + const Offset(-110, 90));
    await tester.pumpAndSettle();
    expect(await _raisedEdges(tester), {'watery', 'sour'});
    await drag.up();
    await tester.pumpAndSettle();
    expect(await _raisedEdges(tester), {'watery', 'sour'});
  });

  testWidgets('a finger still down when the page closes is ignored', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;
    final drag = await tester.startGesture(
      tester.getCenter(dialKey('taste-map')),
      pointer: 9,
    );
    await tester.pump();
    await _openChart(tester);
    expect(dialKey('taste-map'), findsNothing);

    await drag.moveBy(const Offset(40, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(session.taste, isNull);
  });

  testWidgets('with reduced motion the marker jumps to the finger', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final dial = DialHarness();
    await _finish(tester, dial);
    await tapKey(tester, 'taste-strong');
    await tester.pump();
    final target =
        tester.getCenter(dialKey('taste-map')) + const Offset(100, 60);

    final drag = await tester.startGesture(target);
    await tester.pump();
    expect(
      tester.getCenter(dialKey('taste-marker')),
      offsetMoreOrLessEquals(target, epsilon: 0.5),
    );
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a screen reader sets and clears a taste by edge', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final dial = DialHarness();
    await _finish(tester, dial);
    final session = tester.widget<TastePanel>(find.byType(TastePanel)).session;

    tester.semantics.tap(find.semantics.byLabel('Sour'));
    await tester.pumpAndSettle();
    expect(session.taste, TastePoint(balance: -0.75, strength: 0));
    tester.semantics.tap(find.semantics.byLabel('Sour'));
    await tester.pumpAndSettle();
    expect(session.taste, isNull);
    semantics.dispose();
  });

  testWidgets('dragging within one wording rebuilds nothing', (tester) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    final map = tester.getRect(dialKey('taste-map'));
    final drag = await tester.startGesture(map.center + const Offset(-130, 0));
    await tester.pumpAndSettle();

    final rebuilt = <Type>[];
    debugOnRebuildDirtyWidget = (element, _) =>
        rebuilt.add(element.widget.runtimeType);
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(-6, 2));
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, isEmpty);
    await drag.up();
    await tester.pumpAndSettle();
  });

  testWidgets('earlier tastes appear once this shot is logged', (tester) async {
    final dial = DialHarness();
    dial.storage.shots['before'] = dial.shot(
      'before',
      at: DateTime(2026, 12, 20, 8),
      annotations: ShotAnnotations(
        enjoyment: 6,
        extras: {'taste': TastePoint(balance: 0.4, strength: 0.1).toJson()},
      ),
    );
    await _finish(tester, dial);
    final past = tester.widget<TasteMap>(find.byType(TasteMap)).past;
    expect(past, [
      (taste: TastePoint(balance: 0.4, strength: 0.1), rating: 6.0),
    ]);
    await tapKey(tester, 'summary-done');
  });

  testWidgets('the chart compares with yesterday and the last ten days', (
    tester,
  ) async {
    final dial = DialHarness();
    dial.storage.shots['ancient'] = dial.shot(
      'ancient',
      at: DateTime(2026, 11, 2, 8),
    );
    dial.storage.shots['monday'] = dial.shot(
      'monday',
      at: DateTime(2026, 12, 14, 8),
      heatingSamples: 30,
    );
    dial.storage.shots['yesterday'] = dial.shot(
      'yesterday',
      at: DateTime(2026, 12, 20, 8),
    );
    dial.storage.shots['other recipe'] = dial.shot(
      'other recipe',
      at: DateTime(2026, 12, 20, 9),
      workflow: dial.current.copyWith(
        profile: dial.current.profile.copyWith(title: 'Something else'),
      ),
    );
    await _finish(tester, dial);
    await _openChart(tester);
    expect(_overlay(tester), isNull);
    expect(find.text('vs yesterday'), findsOneWidget);

    await tapKey(tester, 'chart-vs-last');
    await tester.pumpAndSettle();
    expect(_overlay(tester), isA<LastShotOverlay>());
    expect(_figure(tester, 'comparison'), '27 seconds');
    expect(find.text('Shorter than yesterday'), findsOneWidget);

    await tapKey(tester, 'chart-vs-recent');
    await tester.pumpAndSettle();
    expect(_overlay(tester)!.curves, hasLength(2));
    expect(_figure(tester, 'comparison'), '22 to 27 seconds');

    await tapKey(tester, 'chart-only-this');
    await tester.pumpAndSettle();
    expect(_overlay(tester), isNull);
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'summary-done');
  });

  testWidgets('with no earlier shots there is nothing to compare', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    await _openChart(tester);
    expect(dialKey('chart-only-this'), findsNothing);
    await tapKey(tester, 'summary-done');
  });

  testWidgets('dragging the chart reads a moment, swiping the page returns', (
    tester,
  ) async {
    final dial = DialHarness();
    await _finish(tester, dial);
    await _openChart(tester);
    final chart = tester.getRect(dialKey('story-scrub'));
    final gesture = await tester.startGesture(chart.center);
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(dialKey('chart-pressure'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(dialKey('chart-time'), findsOneWidget);

    await tester.dragFrom(
      tester.getCenter(dialKey('chart-time')),
      const Offset(600, 0),
    );
    await tester.pumpAndSettle();
    expect(dialKey('taste-map'), findsOneWidget);
    await tapKey(tester, 'summary-done');
  });

  test('a taste survives storage and rejects damaged values', () {
    final taste = TastePoint(balance: -0.333, strength: 2);
    expect(taste, TastePoint(balance: -0.33, strength: 1));
    expect(TastePoint.fromExtras({'taste': taste.toJson()}), taste);
    expect(taste.description, 'a bit sour and very strong');
    for (final damaged in [
      null,
      'sour',
      {'balance': 1},
      {'balance': double.nan, 'strength': 0},
    ]) {
      expect(TastePoint.fromExtras({'taste': damaged}), isNull);
    }
  });
}
