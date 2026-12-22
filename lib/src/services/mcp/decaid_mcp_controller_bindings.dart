import 'dart:async';

import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile_record.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/models/wake_schedule.dart';
import 'package:reaprime/src/services/mcp/decaid_mcp_tools.dart';
import 'package:reaprime/src/services/mcp/mcp_models.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';

const String groupHeadStartRefusedMessage =
    'This machine has a group head controller, so espresso, steam, hot water '
    'and flush must be started at the group head. Nothing was started.';

class DecaidControllerMcpBindings {
  final De1Controller de1Controller;
  final WorkflowController workflowController;
  final ProfileController profileController;
  final StorageService storage;
  final ScaleController? scaleController;
  final String Function()? wakeSchedulesJson;
  final DecaidOptionalJsonLoader? weather;
  final Future<void> Function(DecaidDisplayAction, DecaidDisplayTheme?)?
  controlDisplay;
  final String Function()? displayMode;

  StreamSubscription<De1Interface?>? _de1Subscription;
  StreamSubscription<MachineSnapshot>? _snapshotSubscription;
  StreamSubscription<De1WaterLevels>? _waterSubscription;
  De1Interface? _machine;
  MachineSnapshot? _latestSnapshot;
  De1WaterLevels? _latestWaterLevels;

  DecaidControllerMcpBindings({
    required this.de1Controller,
    required this.workflowController,
    required this.profileController,
    required this.storage,
    this.scaleController,
    this.wakeSchedulesJson,
    this.weather,
    this.controlDisplay,
    this.displayMode,
  }) {
    _de1Subscription = de1Controller.de1.listen(_attachMachine);
  }

  DecaidMcpBindings toBindings() => DecaidMcpBindings(
    getMachineStatus: machineStatus,
    controlMachine: controlMachine,
    setTargetYield: setTargetYield,
    listProfiles: listProfiles,
    selectProfile: selectProfile,
    listRecentShots: listRecentShots,
    getShotDetails: shotDetails,
    getWeather: weather,
    controlDisplay: controlDisplay,
    getWakeSchedules: wakeSchedulesJson == null ? null : wakeSchedules,
    getWorkflow: workflow,
  );

  Future<void> dispose() async {
    await _de1Subscription?.cancel();
    await _snapshotSubscription?.cancel();
    await _waterSubscription?.cancel();
  }

  void _attachMachine(De1Interface? machine) {
    if (identical(machine, _machine)) return;
    _machine = machine;
    _latestSnapshot = null;
    _latestWaterLevels = null;
    unawaited(_snapshotSubscription?.cancel());
    unawaited(_waterSubscription?.cancel());
    _snapshotSubscription = machine?.currentSnapshot.listen(
      (snapshot) => _latestSnapshot = snapshot,
      onError: (Object _) {},
    );
    _waterSubscription = machine?.waterLevels.listen(
      (levels) => _latestWaterLevels = levels,
      onError: (Object _) {},
    );
  }

  Future<Map<String, dynamic>> machineStatus() async {
    final snapshot = _latestSnapshot;
    final current = workflowController.currentWorkflow;
    final weight = scaleController?.currentWeightSnapshot;
    return {
      'connected': _machine != null,
      if (snapshot != null) ...machineSnapshotStatusJson(snapshot),
      if (_latestWaterLevels case final water?) 'waterLevel': water.toJson(),
      'recipe': {
        'profileTitle': current.profile.title,
        'targetDose': current.context?.targetDoseWeight,
        'targetYield': current.context?.targetYield,
      },
      'scale': {
        'connectionState': scaleController?.currentConnectionState.name,
        if (weight != null) 'weight': weight.weight,
        if (weight != null) 'weightFlow': weight.weightFlow,
        if (weight?.battery != null) 'battery': weight!.battery,
      },
      if (displayMode != null) 'displayMode': displayMode!(),
    };
  }

  Future<void> controlMachine(DecaidMachineAction action) async {
    switch (action) {
      case DecaidMachineAction.skipStep:
        await de1Controller.requestShotStepSkip(() => true);
      case _:
        final state = machineStateFor(action);
        if (startsAtGroupHead(state) &&
            startPolicyFor(_machine) == StartPolicy.groupHead) {
          throw const McpToolException(groupHeadStartRefusedMessage);
        }
        await de1Controller.requestMachineState(state);
    }
  }

  Future<void> setTargetYield(double grams) async {
    final context =
        workflowController.currentWorkflow.context ?? const WorkflowContext();
    workflowController.updateWorkflow(
      context: context.copyWith(targetYield: grams),
    );
  }

  Future<List<Map<String, dynamic>>> listProfiles({
    String? query,
    required int limit,
  }) async {
    final needle = query?.toLowerCase();
    final records = await profileController.getAll();
    return records
        .where(
          (record) =>
              needle == null ||
              record.profile.title.toLowerCase().contains(needle),
        )
        .take(limit)
        .map(profileSummaryJson)
        .toList();
  }

  Future<Map<String, dynamic>?> selectProfile({
    String? profileId,
    String? title,
  }) async {
    final record = await _findProfile(profileId: profileId, title: title);
    if (record == null) return null;
    workflowController.updateWorkflow(profile: record.profile);
    return profileSummaryJson(record);
  }

  Future<ProfileRecord?> _findProfile({
    String? profileId,
    String? title,
  }) async {
    if (profileId != null) return profileController.get(profileId);
    final wanted = title!.toLowerCase();
    final records = await profileController.getAll();
    return records
        .where((record) => record.profile.title.toLowerCase() == wanted)
        .firstOrNull;
  }

  Future<List<Map<String, dynamic>>> listRecentShots(int limit) async {
    final Object store = storage;
    final shots = store is PaginatedShotMetaStorage
        ? await store.getShotsPaginatedMeta(limit: limit)
        : await storage.getShotsPaginated(limit: limit);
    return shots.map(shotSummaryJson).toList();
  }

  Future<Map<String, dynamic>?> shotDetails(String shotId) async {
    final shot = await storage.getShot(shotId);
    return shot == null ? null : shotDetailJson(shot);
  }

  Future<List<Map<String, dynamic>>> wakeSchedules() async {
    final json = wakeSchedulesJson?.call() ?? '[]';
    try {
      return WakeSchedule.deserializeList(json)
          .map((schedule) => schedule.toJson())
          .toList();
    } on FormatException {
      return const [];
    }
  }

  Future<Map<String, dynamic>> workflow() async =>
      workflowController.currentWorkflow.toJson();
}

MachineState machineStateFor(DecaidMachineAction action) => switch (action) {
  DecaidMachineAction.wake => MachineState.idle,
  DecaidMachineAction.sleep => MachineState.sleeping,
  DecaidMachineAction.espresso => MachineState.espresso,
  DecaidMachineAction.steam => MachineState.steam,
  DecaidMachineAction.hotWater => MachineState.hotWater,
  DecaidMachineAction.flush => MachineState.flush,
  DecaidMachineAction.stop => MachineState.idle,
  DecaidMachineAction.skipStep => MachineState.skipStep,
};

Map<String, dynamic> machineSnapshotStatusJson(MachineSnapshot snapshot) => {
  'state': snapshot.state.state.name,
  'substate': snapshot.state.substate.name,
  'timestamp': snapshot.timestamp.toIso8601String(),
  'groupTemperature': snapshot.groupTemperature,
  'targetGroupTemperature': snapshot.targetGroupTemperature,
  'mixTemperature': snapshot.mixTemperature,
  'targetMixTemperature': snapshot.targetMixTemperature,
  'steamTemperature': snapshot.steamTemperature,
  'pressure': snapshot.pressure,
  'targetPressure': snapshot.targetPressure,
  'flow': snapshot.flow,
  'targetFlow': snapshot.targetFlow,
};

Map<String, dynamic> profileSummaryJson(ProfileRecord record) => {
  'id': record.id,
  'title': record.profile.title,
  'author': record.profile.author,
  'beverageType': record.profile.beverageType.name,
  'targetWeight': record.profile.targetWeight,
  'isDefault': record.isDefault,
};

Map<String, dynamic> shotSummaryJson(ShotRecord shot) {
  final workflow = shot.workflow;
  return {
    'id': shot.id,
    'timestamp': shot.timestamp.toIso8601String(),
    'profileTitle': workflow.profile.title,
    'targetDose': workflow.context?.targetDoseWeight,
    'targetYield': workflow.context?.targetYield,
    'coffeeName': workflow.context?.coffeeName,
    'enjoyment': shot.annotations?.enjoyment,
  };
}

Map<String, dynamic> shotDetailJson(ShotRecord shot) {
  final measurements = shot.measurements;
  final first = measurements.firstOrNull;
  final last = measurements.lastOrNull;
  return {
    ...shot.toJsonWithoutMeasurements(),
    'measurementCount': measurements.length,
    if (first != null && last != null)
      'durationSeconds':
          last.machine.timestamp
              .difference(first.machine.timestamp)
              .inMilliseconds /
          1000,
    if (last?.scale != null) 'finalWeight': last!.scale!.weight,
    if (measurements.isNotEmpty)
      'peakPressure': measurements
          .map((m) => m.machine.pressure)
          .reduce((a, b) => a > b ? a : b),
  };
}
