import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.utils.dart';
import 'package:reaprime/src/models/device/machine.dart';

const _substateNames = {
  0x15: 'pumpZeroing',
  218: 'errorPumpZero',
  219: 'errorPumpNeedsCalibration',
  220: 'errorFrontSwitchOff',
  221: 'errorPumpFault',
  222: 'errorPumpSilent',
};

MachineStateSnapshot _idleWith(int substateByte) =>
    mapDe1StateInfoToMachineStateSnapshot(
      stateByte: 0x02,
      substateByte: substateByte,
      bengle: true,
    );

void main() {
  _substateNames.forEach((byte, name) {
    test('idle with substate $byte reports $name', () {
      final snapshot = _idleWith(byte);

      expect(snapshot.state, MachineState.idle);
      expect(snapshot.substate.name, name);
    });
  });

  test('no AC stays separate from the front switch', () {
    expect(_idleWith(217).substate, MachineSubstate.errorNoAC);
  });

  test('unknown substates still report idle', () {
    expect(_idleWith(223).substate, MachineSubstate.idle);
  });
}
