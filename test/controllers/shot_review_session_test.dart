import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';

import '../helpers/shot_event_storage.dart';

void main() {
  late ShotEventStorage storage;
  late PersistenceController persistence;
  late ShotEditor editor;
  late List<Map<String, dynamic>> patches;

  setUp(() {
    storage = ShotEventStorage();
    persistence = PersistenceController(storageService: storage);
    patches = [];
    persistence.onShotUpdated = (_, patch) => patches.add(patch);
    editor = ShotEditor(persistence: persistence);
  });

  ShotReviewSession stored() {
    storage.shots['shot-1'] = eventShot();
    return ShotReviewSession.stored(
      record: storage.shots['shot-1']!,
      editor: editor,
    );
  }

  test('saves once, 600 ms after the last change', () {
    fakeAsync((async) {
      final session = stored()..edit(const ShotEdit(enjoyment: 5));
      async.elapse(const Duration(milliseconds: 500));
      session.edit(const ShotEdit(enjoyment: 8));
      async.elapse(const Duration(milliseconds: 500));
      expect(patches, isEmpty);
      expect(session.enjoyment, 8);
      expect(session.status, ShotReviewStatus.saving);
      async.elapse(const Duration(milliseconds: 200));
      expect(patches, [
        {
          'annotations': {'enjoyment': 8.0},
        },
      ]);
      expect(session.status, ShotReviewStatus.saved);
      session.finish();
      async.flushMicrotasks();
    });
  });

  test('a failed save keeps the edit and can be retried', () {
    fakeAsync((async) {
      final session = stored();
      storage.failedIds.add('shot-1');
      session.edit(const ShotEdit(enjoyment: 3));
      async.elapse(shotReviewSaveDelay);
      expect(session.status, ShotReviewStatus.failed);
      expect(session.enjoyment, 3);

      storage.failedIds.clear();
      session.retry();
      async.flushMicrotasks();
      expect(session.status, ShotReviewStatus.saved);
      expect(storage.shots['shot-1']!.annotations?.enjoyment, 3);
    });
  });

  test('leaving reports an edit that could not be saved', () {
    fakeAsync((async) {
      final session = stored();
      storage.failedIds.add('shot-1');
      session.edit(const ShotEdit(enjoyment: 3));
      bool? saved;
      session.finish().then((value) => saved = value);
      async.flushMicrotasks();
      expect(saved, isFalse);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('a shot that never appears stops accepting edits after 10 s', () {
    fakeAsync((async) {
      final session = ShotReviewSession.awaiting(
        shotId: 'missing',
        editor: editor,
      );
      async.elapse(const Duration(seconds: 9));
      expect(session.acceptsEdits, isTrue);
      async.elapse(const Duration(seconds: 1));
      expect(session.status, ShotReviewStatus.notStored);
      session.edit(const ShotEdit(enjoyment: 4));
      expect(session.enjoyment, isNull);
      session.finish();
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('leaving early with an edit gives up when the shot never appears', () {
    fakeAsync((async) {
      final session = ShotReviewSession.awaiting(
        shotId: 'missing',
        editor: editor,
      )..edit(const ShotEdit(enjoyment: 4));
      bool? saved;
      session.finish().then((value) => saved = value);
      async.elapse(const Duration(seconds: 9));
      expect(saved, isNull);
      async.elapse(const Duration(seconds: 1));
      expect(saved, isFalse);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('an untouched session ends at once', () {
    fakeAsync((async) {
      final session = ShotReviewSession.awaiting(
        shotId: 'later',
        editor: editor,
      );
      bool? saved;
      session.finish().then((value) => saved = value);
      async.flushMicrotasks();
      expect(saved, isTrue);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('later edits override earlier ones field by field', () {
    const first = ShotEdit(enjoyment: 7, espressoNotes: 'a');
    final merged = first
        .followedBy(const ShotEdit(clearEnjoyment: true))
        .followedBy(const ShotEdit(actualDoseWeight: 18));
    expect(merged.toPatch(), {
      'annotations': {
        'enjoyment': null,
        'espressoNotes': 'a',
        'actualDoseWeight': 18.0,
      },
    });
    expect(
      merged.followedBy(const ShotEdit(enjoyment: 2)).clearEnjoyment,
      isFalse,
    );
  });
}
