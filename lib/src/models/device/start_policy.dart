import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';

enum StartPolicy { tablet, groupHead, unknown }

StartPolicy startPolicyFor(De1Interface? machine) {
  if (machine == null) return StartPolicy.unknown;
  final info = machine.machineInfo;
  if (info.groupHeadControllerPresent) return StartPolicy.groupHead;
  final placeholder = info.version == '0' && info.model == 'Unknown';
  return placeholder ? StartPolicy.unknown : StartPolicy.tablet;
}

bool startsAtGroupHead(MachineState state) => switch (state) {
  MachineState.espresso ||
  MachineState.steam ||
  MachineState.hotWater ||
  MachineState.flush => true,
  _ => false,
};
