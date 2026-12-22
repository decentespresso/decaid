import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/database/database.dart'
    hide ShotRecord, Workflow;
import 'package:reaprime/src/services/storage/drift_storage_service.dart';

import '../helpers/dial_harness.dart';

final DateTime _editedAt = DateTime.utc(2026, 12, 21, 16);

void main() {
  late AppDatabase db;
  late DriftStorageService storage;
  late PersistenceController persistence;
  late ShotEditor editor;
  late List<(ShotRecord, Map<String, dynamic>)> updates;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    storage = DriftStorageService(db);
    persistence = PersistenceController(storageService: storage);
    updates = [];
    persistence.onShotUpdated = (record, patch) => updates.add((record, patch));
    editor = ShotEditor(persistence: persistence, clock: () => _editedAt);
  });

  tearDown(() async {
    persistence.dispose();
    await db.close();
  });

  Future<ShotRecord> store(String id, {ShotAnnotations? annotations}) async {
    final workflow = WorkflowController().currentWorkflow;
    await storage.storeShot(
      ShotRecord(
        id: id,
        timestamp: DateTime.utc(2026, 12, 21, 7),
        measurements: sampleShot(),
        workflow: workflow.copyWith(
          context: const WorkflowContext(
            targetDoseWeight: 18,
            targetYield: 36,
            grinderSetting: '2.4',
            coffeeName: 'Monarch',
          ),
        ),
        annotations: annotations,
      ),
    );
    return (await storage.getShot(id))!;
  }

  List<Map<String, dynamic>> curve(ShotRecord shot) => [
    for (final sample in shot.measurements) sample.toJson(),
  ];

  test(
    'editing a shot opened from the paginated list keeps its curve',
    () async {
      final original = await store('listed');
      final listed = (await storage.getShotsPaginatedMeta()).single;
      expect(listed.measurements, isEmpty);

      final session = ShotReviewSession.stored(record: listed, editor: editor)
        ..edit(const ShotEdit(enjoyment: 8, espressoNotes: 'Sweet'))
        ..edit(const ShotEdit(actualDoseWeight: 18.4, grinderSetting: '2.5'));
      expect(await session.finish(), isTrue);

      final stored = (await storage.getShot('listed'))!;
      expect(stored.measurements, hasLength(120));
      expect(curve(stored), curve(original));
      expect(stored.annotations?.enjoyment, 8);
      expect(stored.annotations?.espressoNotes, 'Sweet');
      expect(stored.annotations?.actualDoseWeight, 18.4);
      expect(stored.workflow.context?.grinderSetting, '2.5');
      expect(stored.workflow.context?.coffeeName, 'Monarch');
      expect(stored.workflow.id, original.workflow.id);
      expect(stored.updatedAt, _editedAt);
    },
  );

  test('a rating emits shotUpdated with only the changed field', () async {
    await store('rated');
    final changed = expectLater(persistence.shotsChanged, emits(null));
    await editor.apply('rated', const ShotEdit(enjoyment: 9));
    await changed;
    final (record, patch) = updates.single;
    expect(record.id, 'rated');
    expect(record.measurements, hasLength(120));
    expect(patch, {
      'annotations': {'enjoyment': 9.0},
    });
  });

  test('clearing a rating and a note uses the REST shapes', () async {
    await store(
      'cleared',
      annotations: const ShotAnnotations(
        enjoyment: 7,
        espressoNotes: 'Sour',
        extras: {'visualizerId': 'abc'},
      ),
    );
    await editor.apply(
      'cleared',
      const ShotEdit(clearEnjoyment: true, espressoNotes: ''),
    );
    expect(updates.single.$2, {
      'annotations': {'enjoyment': null, 'espressoNotes': ''},
    });
    final stored = (await storage.getShot('cleared'))!;
    expect(stored.annotations?.enjoyment, isNull);
    expect(stored.annotations?.espressoNotes, '');
    expect(stored.annotations?.extras, {'visualizerId': 'abc'});
  });

  test('an edit that changes nothing does not write or notify', () async {
    final original = await store(
      'same',
      annotations: const ShotAnnotations(enjoyment: 7),
    );
    final result = await editor.apply('same', const ShotEdit(enjoyment: 7));
    expect(updates, isEmpty);
    expect(result.updatedAt, original.updatedAt);
  });

  test('concurrent edits to one shot are both kept', () async {
    await store('busy');
    await Future.wait([
      editor.apply('busy', const ShotEdit(enjoyment: 6)),
      editor.apply('busy', const ShotEdit(espressoNotes: 'Fast')),
      editor.apply('busy', const ShotEdit(grinderSetting: '2.2')),
    ]);
    final stored = (await storage.getShot('busy'))!;
    expect(stored.annotations?.enjoyment, 6);
    expect(stored.annotations?.espressoNotes, 'Fast');
    expect(stored.workflow.context?.grinderSetting, '2.2');
  });

  test('a missing shot fails without blocking later edits', () async {
    await expectLater(
      editor.apply('ghost', const ShotEdit(enjoyment: 5)),
      throwsA(isA<ShotNotFoundException>()),
    );
    await store('ghost');
    await editor.apply('ghost', const ShotEdit(enjoyment: 5));
    expect((await storage.getShot('ghost'))!.annotations?.enjoyment, 5);
  });

  test('delete removes the shot and announces it', () async {
    await store('gone');
    final changed = expectLater(persistence.shotsChanged, emits(null));
    await editor.delete('gone');
    await changed;
    expect(await storage.getShot('gone'), isNull);
  });

  test('an edit made before storage reaches the right shot', () async {
    await store('earlier');
    final session = ShotReviewSession.awaiting(shotId: 'mine', editor: editor)
      ..edit(const ShotEdit(enjoyment: 9, espressoNotes: 'Balanced'));
    final finished = session.finish();

    await persistence.storeShot(
      ShotRecord(
        id: 'another',
        timestamp: DateTime.utc(2026, 12, 21, 8),
        measurements: sampleShot(count: 20),
        workflow: WorkflowController().currentWorkflow,
      ),
    );
    await persistence.persistShot(
      ShotRecord(
        id: 'mine',
        timestamp: DateTime.utc(2026, 12, 21, 7, 30),
        measurements: sampleShot(),
        workflow: WorkflowController().currentWorkflow,
      ),
    );

    expect(await finished, isTrue);
    final mine = (await storage.getShot('mine'))!;
    expect(mine.annotations?.enjoyment, 9);
    expect(mine.annotations?.espressoNotes, 'Balanced');
    expect(mine.measurements, hasLength(120));
    expect((await storage.getShot('another'))!.annotations, isNull);
    expect((await storage.getShot('earlier'))!.annotations, isNull);
    expect(updates.single.$1.id, 'mine');
  });
}
