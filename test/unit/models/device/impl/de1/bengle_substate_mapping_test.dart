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

MachineStateSnapshot _idleWith(int substateByte, {bool bengle = true}) =>
    mapDe1StateInfoToMachineStateSnapshot(
      stateByte: 0x02,
      substateByte: substateByte,
      bengle: bengle,
    );

void main() {
  _substateNames.forEach((byte, name) {
    test('idle with substate $byte reports $name', () {
      final snapshot = _idleWith(byte);

      expect(snapshot.state, MachineState.idle);
      expect(snapshot.substate.name, name);
    });

    test('a DE1 keeps reporting idle for substate $byte', () {
      final snapshot = _idleWith(byte, bengle: false);

      expect(snapshot.state, MachineState.idle);
      expect(snapshot.substate, MachineSubstate.idle);
    });
  });

  test('decodes the front switch frames captured on firmware 1186', () {
    final decoded = [
      for (final (state, substate) in [
        (0x02, 0xDC),
        (0x03, 0x15),
        (0x02, 0x00),
      ])
        mapDe1StateInfoToMachineStateSnapshot(
          stateByte: state,
          substateByte: substate,
          bengle: true,
        ),
    ];

    expect(decoded.map((s) => '${s.state.name}/${s.substate.name}'), [
      'idle/errorFrontSwitchOff',
      'busy/pumpZeroing',
      'idle/idle',
    ]);
  });

  test('no AC stays separate from the front switch', () {
    for (final bengle in [true, false]) {
      expect(
        _idleWith(217, bengle: bengle).substate,
        MachineSubstate.errorNoAC,
      );
    }
  });

  test('unknown substates still report idle', () {
    expect(_idleWith(223).substate, MachineSubstate.idle);
  });
}
