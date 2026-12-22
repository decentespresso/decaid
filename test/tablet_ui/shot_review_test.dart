import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart';

import '../helpers/dial_harness.dart';

Future<void> _openHistory(WidgetTester tester) async {
  await tapKey(tester, 'home-last-shot');
  await tester.pump();
  expect(dialKey('shot-history-panel'), findsOneWidget);
}

void main() {
  group('summary', () {
    testWidgets('a rating made before storage lands on that shot', (
      tester,
    ) async {
      final dial = DialHarness();
      final updated = <String>[];
      dial.persistence.onShotUpdated = (record, _) => updated.add(record.id);
      dial.storage.shots['previous'] = dial.shot('previous');
      await dial.pump(tester);
      await dial.finishShot(tester, 'fresh');

      await tapKey(tester, 'review-rate-8');
      expect(dialText(tester, 'review-rating'), '8 / 10');
      expect(dialText(tester, 'review-status'), 'Saving');
      await tester.pump(const Duration(seconds: 2));
      expect(updated, isEmpty);

      await dial.persistence.persistShot(dial.shot('fresh'));
      await dial.settle(tester);
      await dial.settle(tester);
      expect(dialText(tester, 'review-status'), 'Saved');
      expect(updated, ['fresh']);
      expect(dial.storage.shots['fresh']!.annotations?.enjoyment, 8);
      expect(dial.storage.shots['fresh']!.measurements, hasLength(120));
      expect(dial.storage.shots['previous']!.annotations, isNull);
      await tapKey(tester, 'summary-done');
    });

    testWidgets('leaving before storage still saves the rating', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await dial.finishShot(tester, 'first');
      await tapKey(tester, 'review-rate-9');
      await dial.finishShot(tester, 'second');
      await tapKey(tester, 'review-rate-2');

      await dial.persistence.persistShot(dial.shot('second'));
      await dial.persistence.persistShot(dial.shot('first'));
      await tester.pump(shotReviewSaveDelay);
      await dial.settle(tester);
      expect(dial.storage.shots['first']!.annotations?.enjoyment, 9);
      expect(dial.storage.shots['second']!.annotations?.enjoyment, 2);
      await tapKey(tester, 'summary-done');
    });

    testWidgets('dose, grind, words and notes are saved together', (
      tester,
    ) async {
      final dial = DialHarness();
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(
          targetDoseWeight: 18,
          targetYield: 36,
          grinderSetting: '2.4',
        ),
      );
      await dial.pump(tester);
      await dial.finishShot(tester, 'full');
      await dial.persistence.persistShot(dial.shot('full'));
      await dial.settle(tester);

      await tapKey(tester, 'review-dose-plus');
      await tapKey(tester, 'review-grind-plus');
      await tapKey(tester, 'review-word-sweet');
      await tapKey(tester, 'review-note');
      final field = dialKey('review-text-field');
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(250));
      expect(tester.getRect(field).width, greaterThan(850));
      expect(tester.widget<TextField>(field).controller!.text, 'Sweet');
      await tester.enterText(field, 'Sweet, plum');
      await tapKey(tester, 'review-text-done');
      expect(dialText(tester, 'review-note-text'), 'Sweet, plum');
      await tapKey(tester, 'review-use-grind');
      expect(dial.current.context?.grinderSetting, '2.5');
      expect(dialKey('review-use-grind'), findsNothing);
      await tester.pump(shotReviewSaveDelay);
      await dial.settle(tester);

      final stored = dial.storage.shots['full']!;
      expect(stored.annotations?.actualDoseWeight, 18.1);
      expect(stored.annotations?.espressoNotes, 'Sweet, plum');
      expect(stored.workflow.context?.grinderSetting, '2.5');
      await tapKey(tester, 'summary-done');
    });

    testWidgets('tapping the same rating clears it', (tester) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await dial.finishShot(tester, 'again');
      await dial.persistence.persistShot(
        dial.shot('again', annotations: const ShotAnnotations(enjoyment: 8.5)),
      );
      await dial.settle(tester);
      expect(dialText(tester, 'review-rating'), '8.5 / 10');
      await tapKey(tester, 'review-rate-8');
      expect(dialText(tester, 'review-rating'), '8 / 10');
      await tapKey(tester, 'review-rate-8');
      expect(dialText(tester, 'review-rating'), 'Not rated');
      await tapKey(tester, 'summary-done');
      await dial.settle(tester);
      expect(dial.storage.shots['again']!.annotations?.enjoyment, isNull);
    });

    testWidgets('a discarded shot says so and stops taking edits', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await dial.finishShot(tester, 'dropped');
      dial.publishShot(
        'dropped',
        decision: const ShotDecision(
          kind: ShotDecisionKind.terminal,
          reason: ShotDecisionReason.disconnected,
        ),
      );
      await dial.settle(tester);
      expect(dialText(tester, 'review-status'), 'This shot was not saved');
      await tapKey(tester, 'review-rate-8');
      expect(dialText(tester, 'review-rating'), 'Not rated');
      await tapKey(tester, 'summary-done');
    });

    testWidgets('a machine error still leaves a shot to review', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await dial.finishShot(tester, 'errored');
      dial.publishShot(
        'errored',
        decision: const ShotDecision(
          kind: ShotDecisionKind.terminal,
          reason: ShotDecisionReason.error,
        ),
      );
      await dial.settle(tester);
      await tapKey(tester, 'review-rate-4');
      expect(dialText(tester, 'review-rating'), '4 / 10');
      await dial.persistence.persistShot(dial.shot('errored'));
      await dial.settle(tester);
      await tapKey(tester, 'summary-done');
      expect(dial.storage.shots['errored']!.annotations?.enjoyment, 4);
    });

    testWidgets('steam skips summary and returns straight to home', (
      tester,
    ) async {
      final dial = DialHarness();
      await dial.pump(tester);
      await dial.emit(tester, MachineState.steam, MachineSubstate.pouring);
      await dial.emit(tester, MachineState.idle, MachineSubstate.idle);
      expect(dialKey('shot-summary-view'), findsNothing);
      expect(dialKey('shot-review'), findsNothing);
    });
  });

  group('history', () {
    testWidgets('edits a stored shot and shows the result', (tester) async {
      final dial = DialHarness();
      dial.storage.shots['old'] = dial.shot('old');
      await dial.pump(tester);
      await _openHistory(tester);
      expect(dialKey('shot-detail-chart'), findsOneWidget);
      await tapKey(tester, 'shot-edit');
      await tapKey(tester, 'review-rate-7');
      await tapKey(tester, 'review-word-bitter');
      await tapKey(tester, 'shot-edit-done');
      await dial.settle(tester);
      expect(dial.storage.shots['old']!.annotations?.enjoyment, 7);
      expect(dial.storage.shots['old']!.measurements, hasLength(120));
      expect(dialText(tester, 'shot-detail-notes'), 'Bitter');
      expect(find.text('7'), findsOneWidget);
    });

    testWidgets('delete asks first, names the shot, then moves on', (
      tester,
    ) async {
      final dial = DialHarness();
      dial.storage.shots['a'] = dial.shot('a');
      dial.storage.shots['b'] = dial.shot('b');
      await dial.pump(tester);
      await _openHistory(tester);
      await tapKey(tester, 'shot-delete');
      final prompt = dialKey('shot-delete-prompt');
      expect(
        find.descendant(
          of: prompt,
          matching: find.textContaining(dial.current.profile.title),
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'shot-delete-cancel');
      expect(dial.storage.deleted, isEmpty);

      dial.storage.failDeletes = true;
      await tapKey(tester, 'shot-delete');
      await tapKey(tester, 'shot-delete-confirm');
      expect(
        dialText(tester, 'shot-detail-subtitle'),
        'Could not delete this shot. Try again.',
      );

      dial.storage.failDeletes = false;
      await tapKey(tester, 'shot-delete');
      await tapKey(tester, 'shot-delete-confirm');
      await dial.settle(tester);
      expect(dial.storage.deleted, ['a']);
      expect(dialKey('shot-detail-title'), findsOneWidget);

      await tapKey(tester, 'shot-delete');
      await tapKey(tester, 'shot-delete-confirm');
      await dial.settle(tester);
      expect(dial.storage.deleted, ['a', 'b']);
      expect(find.text('No shots yet.'), findsOneWidget);
    });

    testWidgets('a shot without a curve says so', (tester) async {
      final dial = DialHarness();
      dial.storage.shots['flat'] = dial
          .shot('flat')
          .copyWith(measurements: const []);
      await dial.pump(tester);
      await _openHistory(tester);
      expect(find.text('No curve was recorded for this shot.'), findsOneWidget);
    });
  });

  for (final (style, text) in [
    ('multi-word', 'The Extraordinarily Long Seasonal Recipe ' * 3),
    ('unbroken', 'Unbroken${'X' * 112}'),
  ]) {
    testWidgets('$style text fits summary, editors and history', (
      tester,
    ) async {
      final dial = DialHarness();
      dial.workflow.updateWorkflow(
        profile: dial.current.profile.copyWith(title: text),
        context: WorkflowContext(
          targetDoseWeight: 18,
          targetYield: 36,
          grinderSetting: text,
        ),
      );
      await dial.pump(tester);
      await dial.finishShot(tester, 'long');
      await dial.persistence.persistShot(
        dial.shot('long', annotations: ShotAnnotations(espressoNotes: text)),
      );
      await dial.settle(tester);

      void check(String screen) {
        expect(tester.takeException(), isNull, reason: screen);
        expect(find.byType(BackdropFilter), findsNothing, reason: screen);
        expectTouchTargets(tester, screen);
      }

      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        await dial.settle(tester);
        check('${finish.label} summary');
        for (final opener in ['review-note', 'review-grind-edit']) {
          await tapKey(tester, opener);
          check('${finish.label} $opener');
          await tapKey(tester, 'review-text-done');
        }
      }
      await tapKey(tester, 'summary-history');
      await dial.settle(tester);
      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        await dial.settle(tester);
        check('${finish.label} history');
        await tapKey(tester, 'shot-edit');
        check('${finish.label} history edit');
        await tapKey(tester, 'shot-edit-done');
        await tapKey(tester, 'shot-delete');
        check('${finish.label} history delete');
        await tapKey(tester, 'shot-delete-cancel');
      }
    });
  }

  test('taste words only touch their own entry', () {
    expect(addNoteWord('', 'Sour'), 'Sour');
    expect(addNoteWord('Plum', 'Sour'), 'Plum, Sour');
    expect(addNoteWord('Plum\n', 'Sour'), 'Plum\nSour');
    expect(removeNoteWord('Sour, plum', 'Sour'), 'plum');
    expect(removeNoteWord('Plum, Sour', 'Sour'), 'Plum');
    expect(removeNoteWord('Plum\nSour', 'Sour'), 'Plum');
    expect(hasNoteWord('Fast pour today', 'Fast'), isFalse);
    expect(removeNoteWord('Fast pour today', 'Fast'), 'Fast pour today');
  });

  test('grind steps follow the grinder', () {
    expect(stepGrind('2.4', 1, null), '2.5');
    expect(stepGrind('12', -1, null), '11.9');
    expect(stepGrind(null, 1, null), '0.1');
    expect(stepGrind('0', -1, null), isNull);
    expect(stepGrind('coarse', 1, null), isNull);
    final numeric = Grinder.create(model: 'Niche', settingSmallStep: 0.25);
    expect(stepGrind('2.5', 1, numeric), '2.75');
    final whole = Grinder.create(model: 'Clicks', settingSmallStep: 1);
    expect(stepGrind('12', 1, whole), '13');
    final preset = Grinder.create(
      model: 'Steps',
      settingType: GrinderSettingType.preset,
      settingValues: const ['A', 'B', 'C'],
    );
    expect(stepGrind('B', 1, preset), 'C');
    expect(stepGrind('C', 1, preset), isNull);
    expect(stepGrind(null, 1, preset), 'A');
  });
}
