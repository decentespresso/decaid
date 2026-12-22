import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/start_policy.dart';

import '../../helpers/test_de1.dart';

class _PlaceholderDe1 extends TestDe1 {
  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '0',
    model: 'Unknown',
    serialNumber: '0',
    groupHeadControllerPresent: false,
    extra: {},
  );
}

void main() {
  test('policy follows the group head controller', () {
    expect(
      startPolicyFor(MockDe1(groupHeadControllerPresent: true)),
      StartPolicy.groupHead,
    );
    expect(
      startPolicyFor(MockDe1(groupHeadControllerPresent: false)),
      StartPolicy.tablet,
    );
  });

  test('no machine and placeholder identity are unknown', () {
    expect(startPolicyFor(null), StartPolicy.unknown);
    expect(startPolicyFor(_PlaceholderDe1()), StartPolicy.unknown);
  });

  test('only drink and flush operations start at the group head', () {
    expect(MachineState.values.where(startsAtGroupHead), [
      MachineState.espresso,
      MachineState.hotWater,
      MachineState.flush,
      MachineState.steam,
    ]);
  });
}
