import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:uuid/uuid.dart';

@immutable
class WorkflowCommit {
  const WorkflowCommit({required this.revision, required this.workflow});

  final int revision;
  final Workflow workflow;
}

typedef WorkflowCommitListener = void Function(WorkflowCommit commit);

@immutable
class WorkflowImportCommit {
  const WorkflowImportCommit({
    required this.previousWorkflow,
    required this.workflow,
    required this.revision,
  });

  final Workflow previousWorkflow;
  final Workflow workflow;
  final int revision;
}

typedef WorkflowImportListener = void Function(WorkflowImportCommit commit);

class WorkflowController extends ChangeNotifier {
  WorkflowController();

  final Logger _log = Logger('WorkflowController');
  final List<WorkflowCommitListener> _commitListeners = [];
  final List<WorkflowImportListener> _importListeners = [];
  final List<WorkflowCommit> _pendingCommits = [];
  bool _dispatchingCommits = false;

  Workflow _currentWorkflow = Workflow(
    id: Uuid().v4(),
    name: "Workflow",
    description: "Description",
    profile: Defaults.createDefaultProfile(),
    context: WorkflowContext(targetDoseWeight: 18.0, targetYield: 36.0),
    steamSettings: SteamSettings.defaults(),
    hotWaterData: HotWaterData.defaults(),
    rinseData: RinseData.defaults(),
  );
  int _revision = 0;

  void addCommitListener(WorkflowCommitListener listener) {
    if (_commitListeners.contains(listener)) return;
    _commitListeners.add(listener);
  }

  void removeCommitListener(WorkflowCommitListener listener) {
    _commitListeners.remove(listener);
  }

  void addImportListener(WorkflowImportListener listener) {
    if (_importListeners.contains(listener)) return;
    _importListeners.add(listener);
  }

  void removeImportListener(WorkflowImportListener listener) {
    _importListeners.remove(listener);
  }

  void _dispatchImportCommit(WorkflowImportCommit commit) {
    if (_importListeners.isEmpty) return;
    for (final listener in List<WorkflowImportListener>.of(_importListeners)) {
      try {
        listener(commit);
      } catch (error, stackTrace) {
        _log.warning('Workflow import listener failed', error, stackTrace);
      }
    }
  }

  void _commitWorkflow() {
    if (_commitListeners.isEmpty) return;
    _pendingCommits.add(
      WorkflowCommit(revision: _revision, workflow: _currentWorkflow),
    );
    if (_dispatchingCommits) return;
    _dispatchingCommits = true;
    try {
      while (_pendingCommits.isNotEmpty) {
        final commit = _pendingCommits.removeAt(0);
        for (final listener in List<WorkflowCommitListener>.of(
          _commitListeners,
        )) {
          try {
            listener(commit);
          } catch (error, stackTrace) {
            _log.warning('Workflow commit listener failed', error, stackTrace);
          }
        }
      }
    } finally {
      _dispatchingCommits = false;
    }
  }

  Workflow newWorkflow() {
    return Workflow(
      id: Uuid().v4(),
      name: "Workflow",
      description: "Description",
      profile: Defaults.createDefaultProfile(),
      context: WorkflowContext(targetDoseWeight: 18.0, targetYield: 36.0),
      steamSettings: SteamSettings.defaults(),
      hotWaterData: HotWaterData.defaults(),
      rinseData: RinseData.defaults(),
    );
  }

  Workflow get currentWorkflow => _currentWorkflow;

  int get revision => _revision;

  void setWorkflow(Workflow newWorkflow) {
    _currentWorkflow = newWorkflow;
    _revision++;
    _commitWorkflow();
    notifyListeners();
  }

  bool setWorkflowIfRevision(Workflow newWorkflow, int expectedRevision) {
    if (_revision != expectedRevision) return false;
    setWorkflow(newWorkflow);
    return true;
  }

  void setWorkflowFromImport(Workflow newWorkflow) {
    final previous = _currentWorkflow;
    _currentWorkflow = newWorkflow;
    _revision++;
    _commitWorkflow();
    notifyListeners();
    _dispatchImportCommit(
      WorkflowImportCommit(
        previousWorkflow: previous,
        workflow: newWorkflow,
        revision: _revision,
      ),
    );
  }

  bool setWorkflowFromImportIfRevision(
    Workflow newWorkflow,
    int expectedRevision,
  ) {
    if (_revision != expectedRevision) return false;
    setWorkflowFromImport(newWorkflow);
    return true;
  }

  void updateWorkflow({
    String? name,
    String? description,
    Profile? profile,
    WorkflowContext? context,
    SteamSettings? steamSettings,
    HotWaterData? hotWaterData,
    RinseData? rinseData,
  }) {
    _currentWorkflow = _currentWorkflow.copyWith(
      name: name,
      description: description,
      profile: profile,
      context: context,
      steamSettings: steamSettings,
      hotWaterData: hotWaterData,
      rinseData: rinseData,
    );
    _revision++;
    _commitWorkflow();
    notifyListeners();
  }
}

extension Defaults on Profile {
  static Profile createDefaultProfile() {
    return Profile(
      version: "1.0",
      title: "Default",
      notes: "Default notes",
      author: "Decent",
      beverageType: BeverageType.espresso,
      steps: [
        ProfileStepPressure(
          name: "Free flow",
          transition: TransitionType.fast,
          volume: 0.0,
          seconds: 120,
          temperature: 90.0,
          sensor: TemperatureSensor.coffee,
          pressure: 7.5,
        ),
      ],
      targetVolumeCountStart: 0,
      tankTemperature: 0,
    );
  }
}
