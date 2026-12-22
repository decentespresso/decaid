import 'dart:async';

import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/errors.dart';

typedef WorkflowEdit = Workflow Function(Workflow current);
typedef MachineSettingWrite = Future<void> Function(De1Controller controller);

class CommitResult {
  final Object? error;

  const CommitResult.saved() : error = null;
  const CommitResult.failed(Object this.error);

  bool get isSaved => error == null;
}

class WorkflowSettingsCommitter {
  static final Logger _log = Logger('WorkflowSettingsCommitter');

  final WorkflowController workflowController;
  final De1Controller de1Controller;
  final Duration debounce;

  _CommitBatch? _pending;
  Timer? _timer;
  Future<void> _tail = Future<void>.value();

  WorkflowSettingsCommitter({
    required this.workflowController,
    required this.de1Controller,
    this.debounce = const Duration(milliseconds: 400),
  });

  Future<CommitResult> commit(WorkflowEdit edit) =>
      _schedule((batch) => batch.edits.add(edit));

  Future<CommitResult> commitMachineSetting(
    String key,
    MachineSettingWrite write,
  ) => _schedule((batch) => batch.machineWrites[key] = write);

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final batch = _pending;
    if (batch == null) return _tail;
    _pending = null;
    return _tail = _tail.then((_) => _run(batch));
  }

  Future<void> dispose() => flush();

  Future<CommitResult> _schedule(void Function(_CommitBatch batch) add) {
    final batch = _pending ??= _CommitBatch();
    add(batch);
    _timer?.cancel();
    _timer = Timer(debounce, flush);
    return batch.completer.future;
  }

  Future<void> _run(_CommitBatch batch) async {
    try {
      if (batch.edits.isNotEmpty) await _applyEdits(batch.apply);
      for (final write in batch.machineWrites.values) {
        await write(de1Controller);
      }
      batch.completer.complete(const CommitResult.saved());
    } catch (error, stackTrace) {
      _log.warning('Settings were not saved', error, stackTrace);
      batch.completer.complete(CommitResult.failed(error));
    }
  }

  Future<void> _applyEdits(WorkflowEdit edit) async {
    while (true) {
      final current = workflowController.currentWorkflow;
      final revision = workflowController.revision;
      final updated = edit(_detached(current));
      if (de1Controller.connectedDe1OrNull != null) {
        await _writeToMachine(current, updated);
      }
      if (workflowController.setWorkflowIfRevision(updated, revision)) return;
    }
  }

  Future<void> _writeToMachine(Workflow current, Workflow updated) async {
    try {
      await de1Controller.updateWorkflowSettings(current, updated);
    } on De1WriteSupersededException {
      rethrow;
    } on De1WriteQueueFullException {
      rethrow;
    } catch (_) {
      await _restoreMachine(updated);
      rethrow;
    }
  }

  Future<void> _restoreMachine(Workflow attempted) async {
    if (de1Controller.connectedDe1OrNull == null) return;
    try {
      await de1Controller.updateWorkflowSettings(
        attempted,
        workflowController.currentWorkflow,
      );
    } catch (error, stackTrace) {
      _log.warning('Previous settings were not restored', error, stackTrace);
    }
  }

  static Workflow _detached(Workflow workflow) => workflow.copyWith(
    steamSettings: workflow.steamSettings.copyWith(),
    hotWaterData: workflow.hotWaterData.copyWith(),
    rinseData: workflow.rinseData.copyWith(),
  );
}

class _CommitBatch {
  final List<WorkflowEdit> edits = [];
  final Map<String, MachineSettingWrite> machineWrites = {};
  final Completer<CommitResult> completer = Completer<CommitResult>();

  Workflow apply(Workflow workflow) =>
      edits.fold(workflow, (current, edit) => edit(current));
}
