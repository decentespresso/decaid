import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/main.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/mock_settings_service.dart';

void main() {
  test('binding applies current value, follows updates and detaches', () async {
    final controller = SettingsController(MockSettingsService());
    addTearDown(controller.dispose);
    await controller.loadSettings();
    final applied = <bool>[];
    final binding = KeepServiceRunningBinding(controller, apply: applied.add);
    addTearDown(binding.dispose);

    expect(applied, [false]);

    await controller.setKeepServiceRunning(true);
    expect(applied, [false, true]);

    await controller.setKeepServiceRunning(false);
    expect(applied, [false, true, false]);

    binding.dispose();
    await controller.setKeepServiceRunning(true);
    expect(applied, [false, true, false]);
  });
}
