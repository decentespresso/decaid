import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/realtime_steam_feature/realtime_steam_feature.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/test_de1.dart';

final class _RecordingDe1 extends TestDe1 {
  final List<double> steamFlows = [];
  final List<De1ShotSettings> writtenShotSettings = [];

  @override
  Future<void> setSteamFlow(double newFlow) async {
    steamFlows.add(newFlow);
  }

  @override
  Future<void> updateShotSettings(De1ShotSettings newSettings) async {
    writtenShotSettings.add(newSettings);
  }
}

De1ShotSettings _shotSettings({required int steamDuration}) => De1ShotSettings(
  steamSetting: 0,
  targetSteamTemp: 150,
  targetSteamDuration: steamDuration,
  targetHotWaterTemp: 75,
  targetHotWaterVolume: 50,
  targetHotWaterDuration: 30,
  targetShotVolume: 36,
  groupTemp: 94,
);

void main() {
  late DeviceController devices;
  late De1Controller controller;
  late _RecordingDe1 machine;

  setUp(() async {
    devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    controller = De1Controller(controller: devices);
    machine = _RecordingDe1();
    await controller.connectToDe1(machine);
    machine.emitShotSettings(_shotSettings(steamDuration: 255));
    await controller.initSettled.firstWhere((generation) => generation != null);
  });

  tearDown(() async {
    await controller.dispose();
  });

  Future<void> pumpSteam(WidgetTester tester, SteamSettings settings) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ShadApp(
        home: RealtimeSteamFeature(
          de1Controller: controller,
          initialSteamSettings: settings,
          gatewayMode: GatewayMode.disabled,
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
  }

  ShadSlider flowSlider(WidgetTester tester) =>
      tester.widget<ShadSlider>(find.byType(ShadSlider));

  for (final flow in [0.4, 2.0, 2.5]) {
    testWidgets('shows imported flow $flow ml/s within the slider range', (
      tester,
    ) async {
      await pumpSteam(
        tester,
        SteamSettings(targetTemperature: 160, duration: 255, flow: flow),
      );

      expect(tester.takeException(), isNull);
      final slider = flowSlider(tester);
      expect(slider.initialValue, flow);
      expect(slider.min, lessThanOrEqualTo(flow));
      expect(slider.max, greaterThanOrEqualTo(flow));
      expect(
        find.text('Steam Flow: ${flow.toStringAsFixed(1)} ml/s'),
        findsOneWidget,
      );
      expect(find.text('Remaining: 255 seconds'), findsOneWidget);
      expect(machine.steamFlows, isEmpty);
      expect(machine.writtenShotSettings, isEmpty);

      await unmount(tester);
    });
  }

  testWidgets('+10s at 255 seconds keeps the machine duration at 255', (
    tester,
  ) async {
    await pumpSteam(
      tester,
      SteamSettings(targetTemperature: 160, duration: 255, flow: 2.5),
    );
    machine.snapshotSubject.add(
      machine.snapshotSubject.value.copyWith(
        state: const MachineStateSnapshot(
          state: MachineState.steam,
          substate: MachineSubstate.pouring,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('+10s'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(machine.writtenShotSettings.single.targetSteamDuration, 255);
    expect(machine.steamFlows, isEmpty);

    await unmount(tester);
  });
}
