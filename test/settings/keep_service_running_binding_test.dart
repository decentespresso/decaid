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

  test('failed writes keep the stored value, listener and binding in sync and '
      'stay retryable', () async {
    final service = MockSettingsService();
    final controller = SettingsController(service);
    addTearDown(controller.dispose);
    await controller.loadSettings();
    final applied = <bool>[];
    final binding = KeepServiceRunningBinding(controller, apply: applied.add);
    addTearDown(binding.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);

    service.failKeepServiceRunningWrite = true;
    await expectLater(controller.setKeepServiceRunning(true), throwsStateError);
    expect(controller.keepServiceRunning, isFalse);
    expect(await service.keepServiceRunning(), isFalse);
    expect(applied, [false]);
    expect(notifications, 0);

    service.failKeepServiceRunningWrite = false;
    await controller.setKeepServiceRunning(true);
    expect(controller.keepServiceRunning, isTrue);
    expect(await service.keepServiceRunning(), isTrue);
    expect(applied, [false, true]);
    expect(notifications, 1);
    expect(service.keepServiceRunningWrites, 2);

    service.failKeepServiceRunningWrite = true;
    await expectLater(
      controller.setKeepServiceRunning(false),
      throwsStateError,
    );
    expect(controller.keepServiceRunning, isTrue);
    expect(await service.keepServiceRunning(), isTrue);
    expect(applied, [false, true]);
    expect(notifications, 1);

    service.failKeepServiceRunningWrite = false;
    await controller.setKeepServiceRunning(false);
    expect(controller.keepServiceRunning, isFalse);
    expect(await service.keepServiceRunning(), isFalse);
    expect(applied, [false, true, false]);
    expect(notifications, 2);
    expect(service.keepServiceRunningWrites, 4);
  });
}
