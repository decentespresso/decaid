import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/main.dart' as app;
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/mock_settings_service.dart';

class _ChargerDe1 extends Fake implements De1Interface {
  _ChargerDe1(this.calls, {this.hang = false});

  final List<String> calls;
  final bool hang;

  @override
  Future<void> setUsbChargerMode(bool t) {
    calls.add('charger:$t');
    return hang ? Completer<void>().future : Future.value();
  }
}

class _FakeDe1Controller extends De1Controller {
  _FakeDe1Controller(this.device) : super(controller: DeviceController([]));

  final De1Interface? device;

  @override
  De1Interface? get connectedDe1OrNull => device;

  @override
  Future<T> runDeviceWrite<T>(
    Future<T> Function(De1Interface device) write, {
    De1ReplayPolicy replayPolicy = De1ReplayPolicy.never,
    bool firmwareDiagnostic = false,
  }) => write(device!);
}

class _FakeConnectionManager extends Fake implements ConnectionManager {
  _FakeConnectionManager(this.calls);

  final List<String> calls;

  @override
  Future<void> shutdown() async => calls.add('connections');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  BatteryController build(De1Interface? device) {
    final controller = BatteryController(
      de1Controller: _FakeDe1Controller(device),
      settingsController: SettingsController(MockSettingsService()),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('releaseCharger turns the charger on once', () async {
    final calls = <String>[];
    final controller = build(_ChargerDe1(calls));

    await controller.releaseCharger();
    await controller.releaseCharger();

    expect(calls, ['charger:true']);
  });

  test('releaseCharger does nothing without a machine', () async {
    await build(null).releaseCharger();
  });

  test('releaseCharger gives up when the write hangs', () async {
    final calls = <String>[];
    final controller = build(_ChargerDe1(calls, hang: true));

    await controller.releaseCharger(timeout: const Duration(milliseconds: 10));

    expect(calls, ['charger:true']);
  });

  test('app exit releases the charger before disconnecting', () async {
    final calls = <String>[];
    final observer = app.AppLifecycleObserver(
      batteryController: build(_ChargerDe1(calls)),
      connectionManager: _FakeConnectionManager(calls),
    );
    addTearDown(observer.dispose);

    await observer.didRequestAppExit();

    expect(calls, ['charger:true', 'connections']);
  });
}
