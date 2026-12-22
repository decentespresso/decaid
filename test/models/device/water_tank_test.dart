import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/water_tank.dart';

void main() {
  test('applies the 5 mm sensor offset to the de1app table', () {
    expect(waterTankMilliliters(0), 124);
    expect(waterTankMilliliters(5), 261);
    expect(waterTankMilliliters(38), 1207);
    expect(waterTankMilliliters(38.9), 1207);
  });

  test('clamps readings outside the table', () {
    expect(waterTankMilliliters(-20), 0);
    expect(waterTankMilliliters(62), 2058);
    expect(waterTankMilliliters(500), 2058);
    expect(waterTankFraction(500), 1);
  });
}
