import 'package:reaprime/src/models/device/device.dart';

abstract class Machine extends Device {
  Stream<MachineSnapshot> get currentSnapshot;

  MachineInfo get machineInfo;

  Future<void> requestState(MachineState newState);
}

class MachineInfo {
  final String version;
  final String model;
  final String serialNumber;
  final bool groupHeadControllerPresent;
  final Map<String, dynamic> extra;

  MachineInfo({
    required this.version,
    required this.model,
    required this.serialNumber,
    required this.groupHeadControllerPresent,
    required this.extra,
  });

  Map<String, dynamic> toJson() {
    return {
      'version': version,
      'model': model,
      'serialNumber': serialNumber,
      'GHC': groupHeadControllerPresent,
      'extra': extra,
    };
  }
}

class MachineSnapshot {
  final DateTime timestamp;
  final MachineStateSnapshot state;
  final double flow;
  final double pressure;
  final double targetFlow;
  final double targetPressure;
  final double mixTemperature;
  final double groupTemperature;
  final double targetMixTemperature;
  final double targetGroupTemperature;
  final int profileFrame;
  final int steamTemperature;
  final bool? pumpPurgeRequired;

  static const Object _pumpPurgeRequiredUnset = Object();

  MachineSnapshot({
    required this.timestamp,
    required this.state,
    required this.flow,
    required this.pressure,
    required this.targetFlow,
    required this.targetPressure,
    required this.mixTemperature,
    required this.groupTemperature,
    required this.targetMixTemperature,
    required this.targetGroupTemperature,
    required this.profileFrame,
    required this.steamTemperature,
    this.pumpPurgeRequired,
  });

  MachineSnapshot copyWith({
    DateTime? timestamp,
    MachineStateSnapshot? state,
    double? flow,
    double? pressure,
    double? targetFlow,
    double? targetPressure,
    double? mixTemperature,
    double? groupTemperature,
    double? targetMixTemperature,
    double? targetGroupTemperature,
    int? profileFrame,
    int? steamTemperature,
    Object? pumpPurgeRequired = _pumpPurgeRequiredUnset,
  }) {
    return MachineSnapshot(
      timestamp: timestamp ?? this.timestamp,
      state: state ?? this.state,
      flow: flow ?? this.flow,
      pressure: pressure ?? this.pressure,
      targetFlow: targetFlow ?? this.targetFlow,
      targetPressure: targetPressure ?? this.targetPressure,
      mixTemperature: mixTemperature ?? this.mixTemperature,
      groupTemperature: groupTemperature ?? this.groupTemperature,
      targetMixTemperature: targetMixTemperature ?? this.targetMixTemperature,
      targetGroupTemperature:
          targetGroupTemperature ?? this.targetGroupTemperature,
      profileFrame: profileFrame ?? this.profileFrame,
      steamTemperature: steamTemperature ?? this.steamTemperature,
      pumpPurgeRequired: identical(pumpPurgeRequired, _pumpPurgeRequiredUnset)
          ? this.pumpPurgeRequired
          : pumpPurgeRequired as bool?,
    );
  }

  Map<String, dynamic> toJson({bool includeUnknownPumpPurgeRequired = false}) {
    return {
      'timestamp': timestamp.toIso8601String(),
      'state': {'state': state.state.name, 'substate': state.substate.name},
      'flow': flow,
      'pressure': pressure,
      'targetFlow': targetFlow,
      'targetPressure': targetPressure,
      'mixTemperature': mixTemperature,
      'groupTemperature': groupTemperature,
      'targetMixTemperature': targetMixTemperature,
      'targetGroupTemperature': targetGroupTemperature,
      'profileFrame': profileFrame,
      'steamTemperature': steamTemperature,
      if (pumpPurgeRequired != null || includeUnknownPumpPurgeRequired)
        'pumpPurgeRequired': pumpPurgeRequired,
    };
  }

  Map<String, dynamic> toRecordedJson() {
    if (!benglePumpAndSwitchSubstates.contains(state.substate)) return toJson();
    return copyWith(
      state: MachineStateSnapshot(
        state: state.state,
        substate: MachineSubstate.idle,
      ),
    ).toJson();
  }

  factory MachineSnapshot.fromJson(Map<String, dynamic> json) {
    return MachineSnapshot(
      timestamp: DateTime.parse(json["timestamp"]),
      state: MachineStateSnapshot(
        state: MachineState.values.firstWhere(
          (e) => e.name == json["state"]["state"],
        ),
        substate: MachineSubstate.values.firstWhere(
          (e) => e.name == json["state"]["substate"],
          orElse: () => MachineSubstate.idle,
        ),
      ),
      flow: json["flow"],
      pressure: json["pressure"],
      targetFlow: json["targetFlow"],
      targetPressure: json["targetPressure"],
      mixTemperature: json["mixTemperature"],
      groupTemperature: json["groupTemperature"],
      targetMixTemperature: json["targetMixTemperature"],
      targetGroupTemperature: json["targetGroupTemperature"],
      profileFrame: json["profileFrame"],
      steamTemperature: json["steamTemperature"],
      pumpPurgeRequired: json["pumpPurgeRequired"] as bool?,
    );
  }
}

enum MachineState {
  booting,
  busy,
  idle,
  schedIdle,
  sleeping,
  heating,
  preheating,
  espresso,
  hotWater,
  flush,
  steam,
  steamRinse,
  skipStep,
  cleaning,
  descaling,
  calibration,
  selfTest,
  airPurge,
  needsWater,
  error,
  fwUpgrade,
  pistonPurge,
}

enum MachineSubstate {
  idle,
  preparingForShot,
  preinfusion,
  pouring,
  pouringDone,
  cleaningStart,
  cleaningGroup,
  cleanSoaking,
  cleaningSteam,

  /// Steam is paused between pours; the session is not over.
  pausedSteam,

  /// The purge after steam stops on time or on milk temperature.
  puffing,
  refillStopped,
  pumpZeroing,

  errorNaN,
  errorInf,
  errorGeneric,
  errorAcc,
  errorTSensor,
  errorPSensor,
  errorWLevel,
  errorDip,
  errorAssertion,
  errorUnsafe,
  errorInvalidParam,
  errorFlash,
  errorOOM,
  errorDeadline,
  errorHiCurrent,
  errorLoCurrent,
  errorBootFill,
  errorNoAC,
  errorPumpZero,
  errorPumpNeedsCalibration,
  errorFrontSwitchOff,
  errorPumpFault,
  errorPumpSilent,
  pumpPurgeNeeded,
  purgeCheck,
  purgeOpen,
  purgeFill,
  purgeFast,
  purgeBottom,
  purgeRetractM1,
  purgeWalkM1,
  purgeSeatM1,
  purgeRetractM2,
  purgeWalkM2,
  purgeSeatM2,
  purgeRetractSlow,
  purgeFlush,
  purgeDone,
  purgeUnknown,
}

const benglePumpAndSwitchSubstates = {
  MachineSubstate.pumpZeroing,
  MachineSubstate.errorPumpZero,
  MachineSubstate.errorPumpNeedsCalibration,
  MachineSubstate.errorFrontSwitchOff,
  MachineSubstate.errorPumpFault,
  MachineSubstate.errorPumpSilent,
};

class MachineStateSnapshot {
  const MachineStateSnapshot({required this.state, required this.substate});
  final MachineState state;
  final MachineSubstate substate;
}
