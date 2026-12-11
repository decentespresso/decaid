import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';

void main() {
  late WorkflowController controller;
  late List<WorkflowCommit> commits;

  setUp(() {
    controller = WorkflowController();
    commits = <WorkflowCommit>[];
    controller.addCommitListener(commits.add);
  });

  tearDown(() {
    controller.dispose();
  });

  test('commits the revision with the workflow it committed, in order', () {
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'first'));
    controller.updateWorkflow(name: 'second');
    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'third'));

    expect(commits.map((commit) => commit.revision), [1, 2, 3]);
    expect(commits.map((commit) => commit.workflow.name), [
      'first',
      'second',
      'third',
    ]);
    expect(commits.last.workflow.toJson(), controller.currentWorkflow.toJson());
  });

  test('a no-op write still commits a revision', () {
    controller.setWorkflow(controller.currentWorkflow);

    expect(commits.single.revision, 1);
    expect(
      commits.single.workflow.toJson(),
      controller.currentWorkflow.toJson(),
    );
  });

  test('a reentrant commit listener cannot mispair a revision', () {
    var reentered = false;
    controller.addCommitListener((commit) {
      if (reentered) return;
      reentered = true;
      controller.updateWorkflow(name: 'inner');
    });

    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'outer'));

    expect(commits.map((commit) => commit.revision), [1, 2]);
    expect(commits.map((commit) => commit.workflow.name), ['outer', 'inner']);
  });

  test('a reentrant change listener keeps commits in revision order', () {
    var notifications = 0;
    controller.addListener(() {
      notifications += 1;
      if (notifications == 1) controller.updateWorkflow(name: 'inner');
    });

    controller.setWorkflow(controller.currentWorkflow.copyWith(name: 'outer'));

    expect(notifications, 2);
    expect(commits.map((commit) => commit.revision), [1, 2]);
    expect(commits.map((commit) => commit.workflow.name), ['outer', 'inner']);
  });

  test('a removed commit listener stops receiving commits', () {
    final observed = <int>[];
    void listener(WorkflowCommit commit) => observed.add(commit.revision);

    controller.addCommitListener(listener);
    controller.updateWorkflow(name: 'one');
    controller.removeCommitListener(listener);
    controller.updateWorkflow(name: 'two');

    expect(observed, [1]);
    expect(commits.map((commit) => commit.revision), [1, 2]);
  });

  test('notifications and revision policy are unchanged', () {
    var notifications = 0;
    controller.addListener(() => notifications += 1);

    controller.setWorkflow(controller.currentWorkflow);
    expect(controller.revision, 1);
    expect(
      controller.setWorkflowIfRevision(controller.currentWorkflow, 0),
      isFalse,
    );
    expect(
      controller.setWorkflowIfRevision(controller.currentWorkflow, 1),
      isTrue,
    );
    expect(controller.revision, 2);
    expect(notifications, 2);
  });
}
