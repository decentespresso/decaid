import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

import 'onboarding_progress.dart';

typedef StepWidgetBuilder = Widget Function(OnboardingController controller);
typedef StepEntryHook = FutureOr<void> Function(OnboardingStep step);
typedef OnboardingReadinessGate = Future<bool> Function(
  OnboardingReadiness readiness,
);
typedef OnboardingCompletionHandler = Future<void> Function();

enum OnboardingReadiness { appStartup }

enum OnboardingStepNavigation { revisitSafe, sideEffectOnly }

enum OnboardingStepCompletion { once, always }

enum OnboardingStepStatus {
  hidden,
  eligible,
  viewed,
  completed,
  skipped,
  blocked,
  failed,
}

enum OnboardingTransition { rejected, accepted, completed }

enum OnboardingFlowError {
  emptyId,
  duplicateId,
  unknownPrerequisite,
  dependencyCycle,
  prerequisiteOrder,
  missingCapability,
}

class InvalidOnboardingFlowException implements Exception {
  InvalidOnboardingFlowException(this.reason, this.detail);

  final OnboardingFlowError reason;
  final String detail;

  @override
  String toString() =>
      'InvalidOnboardingFlowException(${reason.name}): $detail';
}

@immutable
class StepVisit {
  const StepVisit._(this.stepId, this._token);

  final String stepId;
  final int _token;

  @override
  bool operator ==(Object other) =>
      other is StepVisit && other.stepId == stepId && other._token == _token;

  @override
  int get hashCode => Object.hash(stepId, _token);

  @override
  String toString() => 'StepVisit($stepId, $_token)';
}

class OnboardingStep {
  final String id;
  final Future<bool> Function() shouldShow;
  final StepWidgetBuilder builder;
  final Set<OnboardingReadiness> readiness;
  final Set<OnboardingReadiness> grants;
  final Set<String> prerequisites;
  final bool isRequired;
  final OnboardingStepNavigation navigation;
  final OnboardingStepCompletion completion;
  final int stage;

  const OnboardingStep({
    required this.id,
    required this.shouldShow,
    required this.builder,
    this.readiness = const <OnboardingReadiness>{},
    this.grants = const <OnboardingReadiness>{},
    this.prerequisites = const <String>{},
    this.isRequired = true,
    this.navigation = OnboardingStepNavigation.revisitSafe,
    this.completion = OnboardingStepCompletion.once,
    this.stage = 0,
  });

  OnboardingStep copyWith({
    String? id,
    Future<bool> Function()? shouldShow,
    StepWidgetBuilder? builder,
    Set<OnboardingReadiness>? readiness,
    Set<OnboardingReadiness>? grants,
    Set<String>? prerequisites,
    bool? isRequired,
    OnboardingStepNavigation? navigation,
    OnboardingStepCompletion? completion,
    int? stage,
  }) => OnboardingStep(
    id: id ?? this.id,
    shouldShow: shouldShow ?? this.shouldShow,
    builder: builder ?? this.builder,
    readiness: readiness ?? this.readiness,
    grants: grants ?? this.grants,
    prerequisites: prerequisites ?? this.prerequisites,
    isRequired: isRequired ?? this.isRequired,
    navigation: navigation ?? this.navigation,
    completion: completion ?? this.completion,
    stage: stage ?? this.stage,
  );

  @override
  String toString() => 'OnboardingStep($id)';
}

void validateOnboardingFlow(List<OnboardingStep> steps) {
  final byId = <String, OnboardingStep>{};
  final index = <String, int>{};
  for (var i = 0; i < steps.length; i++) {
    final step = steps[i];
    if (step.id.trim().isEmpty) {
      throw InvalidOnboardingFlowException(
        OnboardingFlowError.emptyId,
        'Step at position $i has a blank id',
      );
    }
    if (byId.containsKey(step.id)) {
      throw InvalidOnboardingFlowException(
        OnboardingFlowError.duplicateId,
        'Duplicate step id "${step.id}"',
      );
    }
    byId[step.id] = step;
    index[step.id] = i;
  }

  for (final step in steps) {
    for (final prerequisite in step.prerequisites) {
      if (!byId.containsKey(prerequisite)) {
        throw InvalidOnboardingFlowException(
          OnboardingFlowError.unknownPrerequisite,
          'Step "${step.id}" requires unknown step "$prerequisite"',
        );
      }
    }
  }

  _rejectCycles(steps, byId);

  for (final step in steps) {
    for (final prerequisite in step.prerequisites) {
      if (index[prerequisite]! > index[step.id]!) {
        throw InvalidOnboardingFlowException(
          OnboardingFlowError.prerequisiteOrder,
          'Step "${step.id}" requires "$prerequisite", which must be '
          'registered earlier',
        );
      }
    }
  }

  final granted = <OnboardingReadiness>{};
  for (final step in steps) {
    for (final readiness in step.readiness) {
      if (!granted.contains(readiness)) {
        throw InvalidOnboardingFlowException(
          OnboardingFlowError.missingCapability,
          'Step "${step.id}" needs ${readiness.name} before any earlier step '
          'provides it',
        );
      }
    }
    granted.addAll(step.grants);
  }
}

void _rejectCycles(
  List<OnboardingStep> steps,
  Map<String, OnboardingStep> byId,
) {
  final state = <String, int>{};
  void visit(OnboardingStep step, List<String> path) {
    switch (state[step.id]) {
      case 2:
        return;
      case 1:
        throw InvalidOnboardingFlowException(
          OnboardingFlowError.dependencyCycle,
          'Dependency cycle: ${[...path, step.id].join(' -> ')}',
        );
    }
    state[step.id] = 1;
    for (final prerequisite in step.prerequisites) {
      visit(byId[prerequisite]!, [...path, step.id]);
    }
    state[step.id] = 2;
  }

  for (final step in steps) {
    visit(step, const []);
  }
}

class _StepVisibility {
  const _StepVisibility.visible() : shown = true, failedId = null;
  const _StepVisibility.hidden() : shown = false, failedId = null;
  const _StepVisibility.failed(this.failedId) : shown = false;

  final bool shown;
  final String? failedId;
}

class OnboardingController {
  static final Logger _log = Logger('OnboardingController');

  final List<OnboardingStep> _allSteps;
  final StepEntryHook? onStepEntered;
  final OnboardingProgressStore? progressStore;
  final OnboardingCompletionHandler? onCompleteHandler;
  final OnboardingReadinessGate? readinessGate;

  List<OnboardingStep> _activeSteps = const <OnboardingStep>[];
  final Set<String> _viewed = <String>{};
  final Set<String> _completed = <String>{};
  final Set<String> _skipped = <String>{};
  final Set<String> _performed = <String>{};
  int _currentIndex = 0;
  int _visitToken = 0;
  bool _disposed = false;
  bool _initialized = false;
  bool _transitioning = false;
  bool _completionStarted = false;
  bool _completionPublished = false;
  Object? _progressError;
  String? _blockedStepId;
  String? _failedStepId;
  StepVisit? _actionLease;
  String? _storedStepId;
  Set<String>? _completionCompleted;
  Set<String>? _completionSkipped;
  Set<String>? _completionViewed;
  VoidCallback? _completionAccepted;
  Future<void> Function()? _retry;
  Future<void>? _retryAttempt;
  Future<void> _pending = Future<void>.value();

  final _currentStepSubject = BehaviorSubject<OnboardingStep>();
  final _completedSubject = PublishSubject<bool>();
  final _stateSubject = PublishSubject<void>();

  OnboardingController({
    required List<OnboardingStep> steps,
    this.onStepEntered,
    this.progressStore,
    this.onCompleteHandler,
    this.readinessGate,
  }) : _allSteps = List<OnboardingStep>.unmodifiable(steps) {
    validateOnboardingFlow(_allSteps);
  }

  Stream<OnboardingStep> get currentStepStream => _currentStepSubject.stream;
  Stream<bool> get completedStream => _completedSubject.stream;

  /// Emits whenever the recovery state or the navigation lease changes.
  Stream<void> get stateStream => _stateSubject.stream;

  OnboardingStep get currentStep => _activeSteps[_currentIndex];
  List<OnboardingStep> get activeSteps => List.unmodifiable(_activeSteps);
  List<OnboardingStep> get allSteps => _allSteps;
  List<String> get activeStepIds =>
      List<String>.unmodifiable(_activeSteps.map((step) => step.id));

  String? get currentStepId =>
      _activeSteps.isEmpty ? null : _activeSteps[_currentIndex].id;

  Set<String> get completedStepIds => Set<String>.unmodifiable(_completed);
  Set<String> get skippedStepIds => Set<String>.unmodifiable(_skipped);
  Set<String> get viewedStepIds => Set<String>.unmodifiable(_viewed);

  /// Last failed persistence. The transition it belonged to was not published.
  Object? get progressError => _progressError;

  String? get blockedStepId => _blockedStepId;

  String? get failedStepId => _failedStepId;

  bool get hasRecoverableError =>
      _retryAttempt != null ||
      _progressError != null ||
      _failedStepId != null ||
      _blockedStepId != null;

  bool get isCompleted => _completionPublished;

  bool get isActionPending => _actionLease != null;

  Future<void> get whenIdle => _pending;

  bool get canGoBack => !isActionPending && _backTargetId() != null;

  StepVisit get currentVisit => StepVisit._(currentStepId ?? '', _visitToken);

  bool isCurrentVisit(StepVisit visit) =>
      !_disposed &&
      visit._token == _visitToken &&
      visit.stepId == currentStepId;

  OnboardingStepStatus statusOf(String id) {
    if (_failedStepId == id) return OnboardingStepStatus.failed;
    if (!_activeSteps.any((step) => step.id == id)) {
      return OnboardingStepStatus.hidden;
    }
    if (_blockedStepId == id) return OnboardingStepStatus.blocked;
    if (_completed.contains(id)) return OnboardingStepStatus.completed;
    if (_skipped.contains(id)) return OnboardingStepStatus.skipped;
    if (_viewed.contains(id)) return OnboardingStepStatus.viewed;
    return OnboardingStepStatus.eligible;
  }

  Map<String, OnboardingStepStatus> get stepStatuses => {
    for (final step in _allSteps) step.id: statusOf(step.id),
  };

  Future<void> initialize() async {
    if (_disposed || _initialized) return;
    _initialized = true;
    await _runInitialize();
  }

  /// Claims the current visit for an accepted write, which blocks navigation
  /// until [endStepAction]. Returns false when the visit is stale or while a
  /// transition or the terminal completion owns the controller.
  bool beginStepAction(StepVisit visit) {
    if (!isCurrentVisit(visit) || _actionLease != null) return false;
    if (_transitioning || _completionStarted || _completionPublished) {
      return false;
    }
    _actionLease = visit;
    _publishState();
    return true;
  }

  void endStepAction(StepVisit visit) {
    if (_actionLease != visit) return;
    _actionLease = null;
    _publishState();
  }

  void failStepAction(
    StepVisit visit,
    Object error, {
    Future<void> Function()? retry,
  }) {
    if (!isCurrentVisit(visit)) return;
    _progressError = error;
    _failedStepId = visit.stepId;
    _retry = retry;
    _log.warning('Onboarding step ${visit.stepId} did not commit', error);
    _publishState();
  }

  Future<OnboardingTransition> advance({StepVisit? visit}) =>
      _run(_advanceTransition, visit);

  Future<OnboardingTransition> back() => _run(_backTransition, null);

  Future<OnboardingTransition> goToStepId(String id) =>
      _run(() => _goToTransition(id), null);

  bool canGoToStepId(String id) =>
      !isActionPending && _goToTargetId(_activeSteps, id) != null;

  Future<OnboardingTransition> skipCurrent({
    StepVisit? visit,
    VoidCallback? onAccepted,
  }) => _run(() => _skipTransition(onAccepted), visit);

  Future<void> retryCompletion() => _complete();

  Future<void> retry() async {
    if (_disposed) return;
    final inFlight = _retryAttempt;
    if (inFlight != null) return inFlight;
    final action = _retry;
    if (action == null) {
      _progressError = null;
      _failedStepId = null;
      _blockedStepId = null;
      _publishState();
      return;
    }
    final attempt = _settle(action());
    _retryAttempt = attempt;
    _pending = attempt;
    try {
      await attempt;
    } finally {
      if (identical(_retryAttempt, attempt)) _retryAttempt = null;
      _publishState();
    }
  }

  void dispose() {
    _disposed = true;
    _currentStepSubject.close();
    _completedSubject.close();
    _stateSubject.close();
  }

  Future<OnboardingTransition> _run(
    Future<OnboardingTransition> Function() transition,
    StepVisit? visit,
  ) {
    if (!_accepts(visit)) return Future.value(OnboardingTransition.rejected);
    _retry = transition;
    final pending = _settleTransition(transition());
    _pending = pending;
    return pending;
  }

  bool _accepts(StepVisit? visit) {
    if (_disposed || _transitioning || _completionStarted) return false;
    final lease = _actionLease;
    if (lease != null && lease != visit) return false;
    if (visit == null) return true;
    if (isCurrentVisit(visit)) return true;
    _log.fine('Ignoring stale transition from ${visit.stepId}');
    return false;
  }

  Future<void> _settle(Future<void> transition) async {
    try {
      await transition;
    } catch (error, stack) {
      _log.warning('Onboarding transition failed', error, stack);
    }
  }

  Future<OnboardingTransition> _settleTransition(
    Future<OnboardingTransition> transition,
  ) async {
    try {
      return await transition;
    } catch (error, stack) {
      _log.warning('Onboarding transition failed', error, stack);
      return OnboardingTransition.rejected;
    }
  }

  void _publishState() {
    if (_disposed || _stateSubject.isClosed) return;
    _stateSubject.add(null);
  }

  Future<void> _runInitialize() async {
    final reconciled = (await _loadProgress())?.reconcile(
      _allSteps.map((step) => step.id),
    );
    if (_disposed) return;
    if (reconciled != null) {
      _completed.addAll(reconciled.completedStepIds);
      _skipped.addAll(reconciled.skippedStepIds);
      _viewed.addAll(reconciled.viewedStepIds);
      _storedStepId = reconciled.currentStepId;
    }
    await _enterInitialPosition();
  }

  Future<void> _enterInitialPosition() async {
    final active = await _evaluateActive(_enterInitialPosition);
    if (active == null || _disposed) return;
    if (active.isEmpty) {
      await _complete();
      return;
    }
    final target = _resumeTargetIndex(active);
    if (target < 0) {
      await _complete();
      return;
    }
    await _enterInitialStep(active, _entryIndex(active, target));
  }

  Future<List<OnboardingStep>?> _evaluateActive(
    Future<void> Function() retry,
  ) async {
    final results = await Future.wait(
      _allSteps.map((step) async {
        try {
          return (await step.shouldShow())
              ? const _StepVisibility.visible()
              : const _StepVisibility.hidden();
        } catch (error, stack) {
          _log.warning('shouldShow failed for ${step.id}', error, stack);
          return _StepVisibility.failed(step.id);
        }
      }),
    );
    if (_disposed) return null;

    String? failedId;
    for (final result in results) {
      failedId ??= result.failedId;
    }
    _failedStepId = failedId;
    if (failedId != null) {
      _retry = retry;
      _publishState();
      return null;
    }

    final active = <OnboardingStep>[];
    for (var i = 0; i < results.length; i++) {
      if (results[i].shown) active.add(_allSteps[i]);
    }
    return active;
  }

  Future<OnboardingProgressRecord?> _loadProgress() async {
    final store = progressStore;
    if (store == null) return null;
    try {
      return await store.load();
    } catch (error, stack) {
      _log.warning(
        'Wizard progress unreadable; continuing conservatively',
        error,
        stack,
      );
      return null;
    }
  }

  int _resumeTargetIndex(List<OnboardingStep> active) {
    final stored = _storedStepId;
    if (stored != null) {
      final index = active.indexWhere((step) => step.id == stored);
      if (index >= 0 && !_closedForResume(active[index])) return index;
    }
    return active.indexWhere((step) => !_closedForResume(step));
  }

  int _entryIndex(List<OnboardingStep> active, int target) {
    for (var i = 0; i <= target; i++) {
      final step = active[i];
      if (_closedForResume(step)) continue;
      if (step.completion == OnboardingStepCompletion.always ||
          step.grants.isNotEmpty) {
        return i;
      }
    }
    return target;
  }

  bool _closedForResume(OnboardingStep step) =>
      step.completion == OnboardingStepCompletion.once &&
      (_completed.contains(step.id) || _skipped.contains(step.id));

  bool _wasVisited(String id) =>
      _viewed.contains(id) || _completed.contains(id) || _skipped.contains(id);

  bool _performedThisSession(OnboardingStep step) =>
      step.navigation == OnboardingStepNavigation.sideEffectOnly &&
      _performed.contains(step.id);

  OnboardingStep _stepIn(List<OnboardingStep> active, String id) =>
      active.firstWhere((step) => step.id == id);

  int _registrationIndex(OnboardingStep step) =>
      _allSteps.indexWhere((candidate) => candidate.id == step.id);

  String? _backTargetId() => _findBackTarget(_activeSteps, _currentIndex);

  String? _findBackTarget(List<OnboardingStep> active, int fromIndex) {
    if (fromIndex <= 0 || fromIndex > active.length) return null;
    for (var i = fromIndex - 1; i >= 0; i--) {
      final step = active[i];
      if (step.navigation != OnboardingStepNavigation.revisitSafe) continue;
      if (!_wasVisited(step.id)) continue;
      return step.id;
    }
    return null;
  }

  String? _goToTargetId(List<OnboardingStep> active, String id) {
    if (id == currentStepId) return null;
    if (!active.any((step) => step.id == id)) return null;
    final step = _stepIn(active, id);
    if (step.navigation != OnboardingStepNavigation.revisitSafe) return null;
    if (!_wasVisited(id)) return null;
    return id;
  }

  String? _nextForwardId(List<OnboardingStep> active, String? leavingId) {
    var start = 0;
    if (leavingId != null) {
      final index = active.indexWhere((step) => step.id == leavingId);
      start = index >= 0 ? index + 1 : _firstIndexAfter(active, leavingId);
    }
    for (var i = start; i < active.length; i++) {
      final step = active[i];
      if (_closedForResume(step)) continue;
      if (_performedThisSession(step)) continue;
      return step.id;
    }
    return null;
  }

  int _firstIndexAfter(List<OnboardingStep> active, String id) {
    final leftIndex = _allSteps.indexWhere((step) => step.id == id);
    for (var i = 0; i < active.length; i++) {
      if (_registrationIndex(active[i]) > leftIndex) return i;
    }
    return active.length;
  }

  Future<OnboardingTransition> _advanceTransition() async {
    if (_disposed || _transitioning) return OnboardingTransition.rejected;
    _transitioning = true;
    try {
      final leaving = _activeSteps.isEmpty ? null : currentStep;
      final leavingId = leaving?.id;
      final active = await _evaluateActive(_advanceTransition);
      if (active == null || _disposed) return OnboardingTransition.rejected;
      final completed = <String>{..._completed};
      if (leavingId != null) completed.add(leavingId);
      final nextId = _nextForwardId(active, leavingId);
      final outcome = nextId == null
          ? await _complete(completed: completed)
          : await _enterTarget(
              active: active,
              targetId: nextId,
              completed: completed,
              skipped: _skipped,
            )
          ? OnboardingTransition.accepted
          : OnboardingTransition.rejected;
      _markPerformed(leaving, outcome);
      return outcome;
    } finally {
      _transitioning = false;
    }
  }

  Future<OnboardingTransition> _backTransition() async {
    if (_disposed || _transitioning) return OnboardingTransition.rejected;
    _transitioning = true;
    try {
      final active = await _evaluateActive(_backTransition);
      if (active == null || _disposed) return OnboardingTransition.rejected;
      final currentIndex = active.indexWhere(
        (step) => step.id == currentStepId,
      );
      final targetId = _findBackTarget(
        active,
        currentIndex < 0 ? active.length : currentIndex,
      );
      if (targetId == null) return OnboardingTransition.rejected;
      final entered = await _enterTarget(
        active: active,
        targetId: targetId,
        completed: _completed,
        skipped: _skipped,
      );
      return entered
          ? OnboardingTransition.accepted
          : OnboardingTransition.rejected;
    } finally {
      _transitioning = false;
    }
  }

  Future<OnboardingTransition> _goToTransition(String id) async {
    if (_disposed || _transitioning) return OnboardingTransition.rejected;
    _transitioning = true;
    try {
      final active = await _evaluateActive(() => _goToTransition(id));
      if (active == null || _disposed) return OnboardingTransition.rejected;
      if (_goToTargetId(active, id) == null) {
        return OnboardingTransition.rejected;
      }
      final entered = await _enterTarget(
        active: active,
        targetId: id,
        completed: _completed,
        skipped: _skipped,
      );
      return entered
          ? OnboardingTransition.accepted
          : OnboardingTransition.rejected;
    } finally {
      _transitioning = false;
    }
  }

  Future<OnboardingTransition> _skipTransition(VoidCallback? onAccepted) async {
    if (_disposed || _transitioning) return OnboardingTransition.rejected;
    _transitioning = true;
    try {
      final step = _activeSteps.isEmpty ? null : currentStep;
      if (step == null || step.isRequired) {
        return OnboardingTransition.rejected;
      }
      final active = await _evaluateActive(() => _skipTransition(onAccepted));
      if (active == null || _disposed) return OnboardingTransition.rejected;
      final skipped = <String>{..._skipped, step.id};
      final nextId = _nextForwardId(active, step.id);
      final outcome = nextId == null
          ? await _complete(skipped: skipped, onAccepted: onAccepted)
          : await _enterTarget(
              active: active,
              targetId: nextId,
              completed: _completed,
              skipped: skipped,
              onAccepted: onAccepted,
            )
          ? OnboardingTransition.accepted
          : OnboardingTransition.rejected;
      _markPerformed(step, outcome);
      return outcome;
    } finally {
      _transitioning = false;
    }
  }

  void _markPerformed(OnboardingStep? step, OnboardingTransition outcome) {
    if (step == null || outcome == OnboardingTransition.rejected) return;
    if (step.navigation != OnboardingStepNavigation.sideEffectOnly) return;
    _performed.add(step.id);
  }

  Future<bool> _enterTarget({
    required List<OnboardingStep> active,
    required String targetId,
    required Set<String> completed,
    required Set<String> skipped,
    bool persist = true,
    VoidCallback? onAccepted,
  }) async {
    final step = _stepIn(active, targetId);
    if (!await _readinessSatisfied(step)) {
      _blockedStepId = step.id;
      _publishState();
      return false;
    }
    _blockedStepId = null;

    final nextCompleted = <String>{...completed};
    final nextSkipped = <String>{...skipped};
    final viewed = <String>{..._viewed, step.id};
    if (persist && progressStore != null) {
      final saved = await _saveProgress(
        _buildRecord(
          currentStepId: step.id,
          completed: nextCompleted,
          skipped: nextSkipped,
          viewed: viewed,
          flowCompleted: false,
        ),
      );
      if (!saved || _disposed) return false;
    }
    onAccepted?.call();

    final hook = onStepEntered;
    if (hook != null) {
      final entry = hook(step);
      if (entry is Future) await entry;
    }
    if (_disposed) return false;

    _activeSteps = active;
    _currentIndex = active.indexOf(step);
    _completed
      ..clear()
      ..addAll(nextCompleted);
    _skipped
      ..clear()
      ..addAll(nextSkipped);
    _viewed
      ..clear()
      ..addAll(viewed);
    _visitToken++;
    _progressError = null;
    _failedStepId = null;
    _retry = null;
    _currentStepSubject.add(step);
    return true;
  }

  Future<void> _enterInitialStep(List<OnboardingStep> active, int index) async {
    if (_disposed || active.isEmpty) return;
    _transitioning = true;
    try {
      final target = index.clamp(0, active.length - 1);
      final step = active[target];
      var targetId = step.id;
      final unmet = await _unmetReadiness(step);
      if (unmet.isNotEmpty) {
        final provider = _readinessProvider(active, target, unmet);
        if (provider == null) {
          _blockedStepId = step.id;
          _failedStepId = step.id;
          _retry = _enterInitialPosition;
          _publishState();
          return;
        }
        targetId = provider;
      }
      await _enterTarget(
        active: active,
        targetId: targetId,
        completed: _completed,
        skipped: _skipped,
        persist: false,
      );
    } finally {
      _transitioning = false;
    }
  }

  String? _readinessProvider(
    List<OnboardingStep> active,
    int beforeIndex,
    Set<OnboardingReadiness> unmet,
  ) {
    for (var i = beforeIndex - 1; i >= 0; i--) {
      if (active[i].grants.containsAll(unmet)) return active[i].id;
    }
    return null;
  }

  Future<Set<OnboardingReadiness>> _unmetReadiness(OnboardingStep step) async {
    final gate = readinessGate;
    if (gate == null) return const <OnboardingReadiness>{};
    final unmet = <OnboardingReadiness>{};
    for (final readiness in step.readiness) {
      bool ready;
      try {
        ready = await gate(readiness);
      } catch (error, stack) {
        _log.warning('Readiness gate failed for ${step.id}', error, stack);
        ready = false;
      }
      if (_disposed) return unmet;
      if (!ready) unmet.add(readiness);
    }
    return unmet;
  }

  Future<bool> _readinessSatisfied(OnboardingStep step) async =>
      (await _unmetReadiness(step)).isEmpty;

  OnboardingProgressRecord _buildRecord({
    required String? currentStepId,
    required Set<String> completed,
    required Set<String> skipped,
    required Set<String> viewed,
    required bool flowCompleted,
  }) => OnboardingProgressRecord(
    currentStepId: currentStepId,
    completedStepIds: List<String>.unmodifiable(completed),
    skippedStepIds: List<String>.unmodifiable(skipped),
    viewedStepIds: List<String>.unmodifiable(viewed),
    flowCompleted: flowCompleted,
  );

  Future<bool> _saveProgress(OnboardingProgressRecord record) async {
    final store = progressStore;
    if (store == null) return true;
    try {
      await store.save(record);
      _progressError = null;
      return true;
    } catch (error, stack) {
      _progressError = error;
      _log.warning(
        'Wizard progress not saved; transition not published',
        error,
        stack,
      );
      _publishState();
      return false;
    }
  }

  void _invokeCompletionAccepted() {
    final accepted = _completionAccepted;
    _completionAccepted = null;
    accepted?.call();
  }

  Future<OnboardingTransition> _complete({
    Set<String>? completed,
    Set<String>? skipped,
    Set<String>? viewed,
    VoidCallback? onAccepted,
  }) async {
    if (_disposed || _completionStarted || _completionPublished) {
      return OnboardingTransition.rejected;
    }
    _completionStarted = true;
    if (completed != null) _completionCompleted = <String>{...completed};
    if (skipped != null) _completionSkipped = <String>{...skipped};
    if (viewed != null) _completionViewed = <String>{...viewed};
    _completionAccepted ??= onAccepted;
    final nextCompleted = _completionCompleted ?? <String>{..._completed};
    final nextSkipped = _completionSkipped ?? <String>{..._skipped};
    final nextViewed = _completionViewed ?? <String>{..._viewed};
    try {
      if (progressStore != null) {
        final saved = await _saveProgress(
          _buildRecord(
            currentStepId: currentStepId,
            completed: nextCompleted,
            skipped: nextSkipped,
            viewed: nextViewed,
            flowCompleted: true,
          ),
        );
        if (!saved) {
          _completionStarted = false;
          _retry = () => _complete();
          return OnboardingTransition.rejected;
        }
      }
      if (_disposed) return OnboardingTransition.rejected;
      _invokeCompletionAccepted();
      await onCompleteHandler?.call();
      if (_disposed) return OnboardingTransition.rejected;
      _completed
        ..clear()
        ..addAll(nextCompleted);
      _skipped
        ..clear()
        ..addAll(nextSkipped);
      _viewed
        ..clear()
        ..addAll(nextViewed);
      _completionPublished = true;
      _progressError = null;
      _retry = null;
      _completedSubject.add(true);
      return OnboardingTransition.completed;
    } catch (error, stack) {
      _completionStarted = false;
      _progressError = error;
      _retry = () => _complete();
      _log.warning(
        'Onboarding completion not saved; not published',
        error,
        stack,
      );
      _publishState();
      return OnboardingTransition.rejected;
    }
  }
}
