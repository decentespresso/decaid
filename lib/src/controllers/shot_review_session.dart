import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';

const Duration shotReviewSaveDelay = Duration(milliseconds: 600);
const Duration shotReviewStoreTimeout = Duration(seconds: 10);

enum ShotReviewStatus { idle, saving, saved, failed, notStored }

class ShotReviewSession extends ChangeNotifier {
  static final Logger _log = Logger('ShotReviewSession');

  final String shotId;
  final ShotEditor editor;
  final WorkflowContext? _initialContext;

  ShotRecord? _record;
  ShotEdit _draft = ShotEdit.none;
  ShotEdit _sending = ShotEdit.none;
  ShotReviewStatus _status = ShotReviewStatus.idle;
  StreamSubscription<void>? _shotsSubscription;
  Timer? _saveTimer;
  Timer? _storeTimer;
  Future<void>? _saving;
  Completer<bool>? _finished;
  bool _grindEdited = false;
  bool _disposed = false;

  ShotReviewSession.awaiting({
    required this.shotId,
    required this.editor,
    WorkflowContext? context,
  }) : _initialContext = context {
    _shotsSubscription = editor.persistence.shotsChanged.listen(
      (_) => unawaited(_link()),
    );
    _storeTimer = Timer(shotReviewStoreTimeout, markNotStored);
    unawaited(_link());
  }

  ShotReviewSession.stored({required ShotRecord record, required this.editor})
    : shotId = record.id,
      _record = record,
      _initialContext = null;

  ShotRecord? get record => _record;

  ShotReviewStatus get status => _status;

  bool get acceptsEdits => _status != ShotReviewStatus.notStored;

  ShotEdit get _pending => _sending.followedBy(_draft);

  ShotAnnotations? get _annotations => _record?.annotations;

  WorkflowContext? get _context =>
      _record == null ? _initialContext : _record!.workflow.context;

  double? get enjoyment {
    final pending = _pending;
    if (pending.clearEnjoyment) return null;
    return pending.enjoyment ?? _annotations?.enjoyment;
  }

  String get notes =>
      _pending.espressoNotes ?? _annotations?.espressoNotes ?? '';

  double? get dose =>
      _pending.actualDoseWeight ??
      _annotations?.actualDoseWeight ??
      _context?.targetDoseWeight;

  String? get grinderSetting =>
      _pending.grinderSetting ?? _context?.grinderSetting;

  bool get grindChanged => _grindEdited;

  String? get grinderId => _context?.grinderId;

  void edit(ShotEdit change) {
    if (!acceptsEdits || _finished != null || change.isEmpty) return;
    _draft = _draft.followedBy(change);
    if (change.grinderSetting != null) _grindEdited = true;
    _status = ShotReviewStatus.saving;
    _saveTimer?.cancel();
    _saveTimer = Timer(shotReviewSaveDelay, () => unawaited(_save()));
    _notify();
  }

  void retry() => unawaited(_save());

  void markNotStored() {
    if (_record != null) return;
    _storeTimer?.cancel();
    _status = ShotReviewStatus.notStored;
    _notify();
    _complete(saved: _draft.isEmpty);
  }

  Future<bool> finish() {
    final existing = _finished;
    if (existing != null) return existing.future;
    final finished = _finished = Completer<bool>();
    if (_pending.isEmpty || _status == ShotReviewStatus.notStored) {
      _complete(saved: _pending.isEmpty);
    } else if (_record != null) {
      unawaited(_save());
    }
    return finished.future;
  }

  Future<void> _link() async {
    if (_record != null || _disposed) return;
    final ShotRecord? stored;
    try {
      stored = await editor.persistence.storageService.getShot(shotId);
    } catch (error, stackTrace) {
      _log.warning('Could not read shot $shotId', error, stackTrace);
      return;
    }
    if (stored == null || _record != null || _disposed) return;
    _record = stored;
    _storeTimer?.cancel();
    unawaited(_shotsSubscription?.cancel());
    _shotsSubscription = null;
    if (_draft.isEmpty) {
      _status = ShotReviewStatus.idle;
      _notify();
    } else {
      _status = ShotReviewStatus.saving;
      _notify();
      await _save();
    }
  }

  Future<void> _save() async {
    _saveTimer?.cancel();
    if (_record == null || _saving != null || _disposed) return;
    final running = _saving = _saveDrafts();
    await running;
    _saving = null;
    _notify();
    if (_finished != null) {
      _complete(saved: _status != ShotReviewStatus.failed);
    }
  }

  Future<void> _saveDrafts() async {
    while (!_draft.isEmpty) {
      _sending = _draft;
      _draft = ShotEdit.none;
      _status = ShotReviewStatus.saving;
      _notify();
      try {
        _record = await editor.apply(shotId, _sending);
        _status = ShotReviewStatus.saved;
      } catch (error, stackTrace) {
        _log.warning('Could not save shot $shotId', error, stackTrace);
        _draft = _sending.followedBy(_draft);
        _status = ShotReviewStatus.failed;
      }
      _sending = ShotEdit.none;
      if (_status == ShotReviewStatus.failed) return;
    }
  }

  void _complete({required bool saved}) {
    final finished = _finished;
    if (finished == null || finished.isCompleted) return;
    finished.complete(saved);
    dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _saveTimer?.cancel();
    _storeTimer?.cancel();
    unawaited(_shotsSubscription?.cancel());
    super.dispose();
  }
}
