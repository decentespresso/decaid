import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/database/database.dart' show AppDatabase;
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_history_panel.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_history_query.dart';

import '../helpers/dial_harness.dart';

Workflow _recipe(DialHarness dial, String title, [WorkflowContext? context]) =>
    dial.current.copyWith(
      profile: dial.current.profile.copyWith(title: title),
      context: context,
    );

void _store(
  DialHarness dial,
  String id, {
  String title = 'Default',
  WorkflowContext? context,
  double? rating,
  String? notes,
}) => dial.storage.shots[id] = dial.shot(
  id,
  workflow: _recipe(dial, title, context),
  annotations: ShotAnnotations(enjoyment: rating, espressoNotes: notes),
);

Future<void> _open(WidgetTester tester, DialHarness dial) async {
  await dial.pump(tester);
  await tapKey(tester, 'home-last-shot');
  await dial.settle(tester);
}

List<String> _listed(WidgetTester tester) => tester
    .widgetList<DialSelectableTile>(
      find.descendant(
        of: dialKey('shot-history-list'),
        matching: find.byType(DialSelectableTile),
      ),
    )
    .map((tile) => tile.title)
    .toList();

Future<void> _type(WidgetTester tester, String text) =>
    tester.enterText(dialKey('shot-search'), text);

void main() {
  testWidgets('fast typing runs one search, for the final text', (
    tester,
  ) async {
    final dial = DialHarness();
    _store(dial, 'a', title: 'Adaptive');
    _store(dial, 'b', title: 'Blooming');
    await _open(tester, dial);
    dial.storage.searches.clear();

    for (final text in ['b', 'bl', 'blo']) {
      await _type(tester, text);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(dial.storage.searches, isEmpty);
    await tester.pump(shotSearchDelay);
    await dial.settle(tester);
    expect(dial.storage.searches.toSet(), {'blo'});
    expect(_listed(tester), ['Blooming']);
    expect(dialText(tester, 'shot-detail-title'), 'Blooming');

    await _type(tester, 'nothing');
    await tester.pump(shotSearchDelay);
    await dial.settle(tester);
    expect(find.text('No shots match.'), findsOneWidget);
    expect(dialKey('shot-detail-title'), findsNothing);
  });

  testWidgets('a slow answer to an older search is discarded', (tester) async {
    final dial = DialHarness();
    _store(dial, 'a', title: 'Adaptive');
    _store(dial, 'b', title: 'Blooming');
    await _open(tester, dial);
    final slow = dial.storage.gates['adap'] = Completer<void>();

    await _type(tester, 'adap');
    await tester.pump(shotSearchDelay);
    await _type(tester, 'bloom');
    await tester.pump(shotSearchDelay);
    await dial.settle(tester);
    expect(_listed(tester), ['Blooming']);

    slow.complete();
    await dial.settle(tester);
    expect(_listed(tester), ['Blooming']);
    expect(dialText(tester, 'shot-detail-title'), 'Blooming');
  });

  testWidgets('an unrelated change does not lose a search in flight', (
    tester,
  ) async {
    final dial = DialHarness();
    _store(dial, 'a', title: 'Adaptive');
    _store(dial, 'b', title: 'Blooming');
    await _open(tester, dial);
    final slow = dial.storage.gates['bloom'] = Completer<void>();
    await _type(tester, 'bloom');
    await tester.pump(shotSearchDelay);
    dial.persistence.notifyShotsChanged();
    await tester.pump();
    slow.complete();
    await dial.settle(tester);
    expect(_listed(tester), ['Blooming']);
    expect(dialText(tester, 'shot-detail-title'), 'Blooming');
  });

  testWidgets('paging keeps the search and lists every match once', (
    tester,
  ) async {
    final dial = DialHarness();
    for (var i = 0; i < 95; i++) {
      _store(dial, 'm$i', title: 'Match $i');
      _store(dial, 'x$i', title: 'Other $i');
    }
    await _open(tester, dial);
    await _type(tester, 'match');
    await tester.pump(shotSearchDelay);
    await dial.settle(tester);

    final seen = <String>{};
    final list = dialKey('shot-history-list');
    for (var i = 0; i < 60; i++) {
      seen.addAll(_listed(tester));
      if (i == 10) {
        dial.storage.shots.remove('m0');
        dial.persistence.notifyShotsChanged();
      }
      await tester.drag(list, const Offset(0, -260));
      await dial.settle(tester);
    }
    seen.addAll(_listed(tester));
    expect(seen, {for (var i = 0; i < 95; i++) 'Match $i'});
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('deleting keeps the search and does not skip a shot', (
    tester,
  ) async {
    final dial = DialHarness();
    for (var i = 0; i < 45; i++) {
      _store(dial, 'm$i', title: 'Match $i');
      _store(dial, 'x$i', title: 'Other $i');
    }
    await _open(tester, dial);
    await _type(tester, 'match');
    await tester.pump(shotSearchDelay);
    await dial.settle(tester);
    await tapKey(tester, 'shot-delete');
    await tapKey(tester, 'shot-delete-confirm');
    await dial.settle(tester);

    expect(dial.storage.deleted, ['m0']);
    expect(dialText(tester, 'shot-detail-title'), 'Match 1');
    final seen = <String>{};
    for (var i = 0; i < 30; i++) {
      seen.addAll(_listed(tester));
      await tester.drag(dialKey('shot-history-list'), const Offset(0, -260));
      await dial.settle(tester);
    }
    seen.addAll(_listed(tester));
    expect(seen, {for (var i = 1; i < 45; i++) 'Match $i'});
  });

  testWidgets('filters narrow by rating, recipe and coffee', (tester) async {
    const onyx = WorkflowContext(coffeeName: 'Monarch', coffeeRoaster: 'Onyx');
    final dial = DialHarness();
    _store(dial, 'a', title: 'Adaptive', rating: 9);
    _store(dial, 'b', title: 'Blooming', rating: 8, context: onyx);
    _store(dial, 'c', title: 'Cremina', rating: 7);
    dial.workflow.setWorkflow(_recipe(dial, 'Cremina', onyx));
    await _open(tester, dial);

    for (final (filter, titles) in [
      ('rated', ['Adaptive', 'Blooming']),
      ('recipe', ['Cremina']),
      ('coffee', ['Blooming']),
      ('all', ['Adaptive', 'Blooming', 'Cremina']),
    ]) {
      await tapKey(tester, 'shot-filter-$filter');
      await dial.settle(tester);
      expect(_listed(tester), titles, reason: filter);
    }
  });

  testWidgets('a shot rated out of the filter leaves the list', (tester) async {
    final dial = DialHarness();
    _store(dial, 'a', title: 'Adaptive', rating: 9);
    _store(dial, 'b', title: 'Blooming', rating: 8);
    await _open(tester, dial);
    expect(dialKey('shot-filter-coffee'), findsNothing);
    await tapKey(tester, 'shot-filter-rated');
    await dial.settle(tester);
    await tapKey(tester, 'shot-edit');
    await tapKey(tester, 'review-rate-3');
    await tapKey(tester, 'shot-edit-done');
    await dial.settle(tester);
    expect(_listed(tester), ['Blooming']);
    expect(dialText(tester, 'shot-detail-title'), 'Adaptive');
  });

  group('real storage', () {
    late AppDatabase database;
    late DriftStorageService storage;
    final dial = DialHarness();

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      storage = DriftStorageService(database);
    });
    tearDown(() => database.close());

    Future<void> store(String id, int minute, Workflow workflow) =>
        storage.storeShot(
          domain.ShotRecord(
            id: id,
            timestamp: DateTime.utc(2026, 12, 21, 7, minute),
            measurements: sampleShot(count: 4),
            workflow: workflow,
          ),
        );

    Future<List<String>> ids(ShotQuery query) async => [
      for (final shot in await loadShotPage(storage, offset: 0, query: query))
        shot.id,
    ];

    test('search and coffee filters reach the database', () async {
      final batchOnly = _recipe(
        dial,
        'Blooming',
        const WorkflowContext(beanBatchId: 'batch'),
      );
      final named = _recipe(
        dial,
        'Adaptive',
        const WorkflowContext(coffeeName: 'Monarch', coffeeRoaster: 'Onyx'),
      );
      await store('a', 1, named);
      await store('b', 2, batchOnly);
      ShotQuery query(ShotFilter filter, Workflow workflow, [String s = '']) =>
          shotQuery(search: s, filter: filter, workflow: workflow);
      expect(await ids(query(ShotFilter.all, named)), ['b', 'a']);
      expect(await ids(query(ShotFilter.all, named, ' onyx ')), ['a']);
      expect(await ids(query(ShotFilter.coffee, named)), ['a']);
      expect(await ids(query(ShotFilter.coffee, batchOnly)), ['b']);
      expect(await ids(query(ShotFilter.recipe, batchOnly)), ['b']);
    });

    test('the previous shot is the next older one of that recipe', () async {
      final wanted = _recipe(dial, 'Adaptive');
      await store('first', 1, wanted);
      await store('second', 2, wanted);
      await store('other', 3, _recipe(dial, 'Blooming'));
      await store('third', 4, wanted);
      Future<String?> before(String id) async =>
          (await previousShotWithSameRecipe(
            storage,
            (await storage.getShot(id))!,
          ))?.id;
      expect(await before('third'), 'second');
      expect(await before('second'), 'first');
      expect(await before('first'), isNull);
      expect(await before('other'), isNull);
    });
  });
}
