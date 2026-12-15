import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/home_feature/widgets/device_selection_widget.dart';
import 'package:reaprime/src/models/device/device.dart' as dev;
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'helpers/mock_device_discovery_service.dart';
import 'helpers/test_scale.dart';

Widget buildTestApp(Widget child) {
  return ShadApp(home: Scaffold(body: child));
}

Future<void> pumpConstrainedSelection(
  WidgetTester tester,
  Widget child, {
  double maxHeight = 260,
}) async {
  await tester.pumpWidget(
    buildTestApp(
      Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 460, maxHeight: maxHeight),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: child),
              const SizedBox(width: 8),
              const Expanded(child: SizedBox.shrink()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late MockDeviceDiscoveryService mockService;
  late DeviceController deviceController;

  setUp(() async {
    mockService = MockDeviceDiscoveryService();
    deviceController = DeviceController([mockService]);
    await deviceController.initialize();
  });

  tearDown(() {
    deviceController.dispose();
    mockService.dispose();
  });

  group('DeviceSelectionWidget', () {
    testWidgets('shows empty state when no machines found', (tester) async {
      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No machines found.'), findsOneWidget);
    });

    testWidgets('shows empty state when no scales found', (tester) async {
      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.scale,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No scales found.'), findsOneWidget);
    });

    testWidgets('displays discovered machines', (tester) async {
      mockService.addDevice(MockDe1());
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MockDe1'), findsOneWidget);
      expect(find.text('No machines found.'), findsNothing);
    });

    testWidgets('displays discovered scales', (tester) async {
      mockService.addDevice(TestScale());
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.scale,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mock Scale'), findsOneWidget);
      expect(find.text('No scales found.'), findsNothing);
    });

    testWidgets('filters: machine widget only shows machines', (tester) async {
      mockService.addDevice(MockDe1());
      mockService.addDevice(TestScale());
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MockDe1'), findsOneWidget);
      expect(find.text('Mock Scale'), findsNothing);
    });

    testWidgets('filters: scale widget only shows scales', (tester) async {
      mockService.addDevice(MockDe1());
      mockService.addDevice(TestScale());
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.scale,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mock Scale'), findsOneWidget);
      expect(find.text('MockDe1'), findsNothing);
    });

    testWidgets('shows the full device ID instead of a truncated suffix', (
      tester,
    ) async {
      const deviceId = 'usb-1a86-7522-unknown-1004';
      mockService.addDevice(TestScale(deviceId: deviceId, name: 'Long Id'));
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.scale,
            onDeviceTapped: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ID: $deviceId'), findsOneWidget);
    });

    testWidgets('long IDs fit scan-flow constraints and scroll to selection', (
      tester,
    ) async {
      const deviceIds = [
        'usb-1a86-7522-unknown-1004',
        'plugin:felicita-arc.reaplugin:felicita:e0:ff:f1:40:51:74',
        'plugin:bookoo-mini.reaplugin:bookoo:aa:bb:cc:dd:ee:ff',
        'usb-2e8a-a-unknown-7',
        'plugin:acaia.scale:acaia:AA:BB:CC:DD:EE:99',
      ];
      for (var index = 0; index < deviceIds.length; index++) {
        mockService.addDevice(
          TestScale(deviceId: deviceIds[index], name: 'Scale ${index + 1}'),
        );
      }
      await tester.pump();
      dev.Device? tapped;

      await pumpConstrainedSelection(
        tester,
        DeviceSelectionWidget(
          deviceController: deviceController,
          deviceType: dev.DeviceType.scale,
          showHeader: true,
          headerText: 'Scales',
          errorMessage: 'Connection failed: timeout',
          preferredDeviceId: deviceIds.first,
          onDeviceTapped: (device) => tapped = device,
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Scales'), findsOneWidget);
      expect(find.text('Connection failed: timeout'), findsOneWidget);
      expect(find.byIcon(LucideIcons.check), findsOneWidget);
      expect(find.text('ID: ${deviceIds.first}'), findsOneWidget);

      final scrollable = find.descendant(
        of: find.byType(DeviceSelectionWidget),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Scale ${deviceIds.length}'),
        80,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('ID: ${deviceIds.last}'), findsOneWidget);
      await tester.tap(find.text('Scale ${deviceIds.length}'));
      await tester.pump();

      expect(tapped?.deviceId, deviceIds.last);
      expect(tester.takeException(), isNull);
    });

    testWidgets('long plugin IDs sharing trailing characters remain distinct', (
      tester,
    ) async {
      const firstId = 'plugin:bookoo-mini.reaplugin:bookoo:00:11:22:aa:bb:cc';
      const secondId = 'plugin:bookoo-mini.reaplugin:bookoo:ff:ee:dd:aa:bb:cc';
      expect(firstId.substring(firstId.length - 8), 'aa:bb:cc');
      expect(secondId.substring(secondId.length - 8), 'aa:bb:cc');
      mockService.addDevice(TestScale(deviceId: firstId, name: 'Kitchen'));
      mockService.addDevice(TestScale(deviceId: secondId, name: 'Lab'));
      await tester.pump();
      final tappedIds = <String>[];

      await pumpConstrainedSelection(
        tester,
        DeviceSelectionWidget(
          deviceController: deviceController,
          deviceType: dev.DeviceType.scale,
          showHeader: true,
          headerText: 'Scales',
          onDeviceTapped: (device) => tappedIds.add(device.deviceId),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('ID: $firstId'), findsOneWidget);
      expect(find.text('ID: $secondId'), findsOneWidget);
      await tester.tap(find.text('Kitchen'));
      await tester.pump();
      await tester.ensureVisible(find.text('Lab'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lab'));
      await tester.pump();

      expect(tappedIds, [firstId, secondId]);
    });

    testWidgets(
      'header-disabled layout respects bounded height and scrolls to selection',
      (tester) async {
        const deviceIds = [
          'usb-1a86-7522-unknown-1004',
          'plugin:bookoo-mini.reaplugin:bookoo:aa:bb:cc:dd:ee:ff',
          'plugin:acaia.scale:acaia:AA:BB:CC:DD:EE:99',
          'usb-2e8a-a-unknown-7',
        ];
        for (var index = 0; index < deviceIds.length; index++) {
          mockService.addDevice(
            TestScale(deviceId: deviceIds[index], name: 'Scale ${index + 1}'),
          );
        }
        await tester.pump();
        dev.Device? tapped;

        await pumpConstrainedSelection(
          tester,
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.scale,
            errorMessage: 'Connection failed: timeout',
            onDeviceTapped: (device) => tapped = device,
          ),
          maxHeight: 180,
        );

        expect(tester.takeException(), isNull);
        expect(find.text('Connection failed: timeout'), findsOneWidget);
        final scrollable = find.descendant(
          of: find.byType(DeviceSelectionWidget),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('Scale ${deviceIds.length}'),
          80,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        expect(find.text('ID: ${deviceIds.last}'), findsOneWidget);
        await tester.tap(find.text('Scale ${deviceIds.length}'));
        await tester.pump();

        expect(tapped?.deviceId, deviceIds.last);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('tap callback fires with correct device', (tester) async {
      dev.Device? tappedDevice;

      final machine = MockDe1(deviceId: 'test-de1');
      mockService.addDevice(machine);
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (device) {
              tappedDevice = device;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('MockDe1'));
      await tester.pumpAndSettle();

      expect(tappedDevice, isNotNull);
      expect(tappedDevice!.deviceId, equals('test-de1'));
    });

    testWidgets('shows connecting indicator for connecting device', (
      tester,
    ) async {
      final machine = MockDe1(deviceId: 'connecting-de1');
      mockService.addDevice(machine);
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (_) {},
            connectingDeviceId: 'connecting-de1',
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('displays error message when set', (tester) async {
      mockService.addDevice(MockDe1());
      await tester.pump();

      await tester.pumpWidget(
        buildTestApp(
          DeviceSelectionWidget(
            deviceController: deviceController,
            deviceType: dev.DeviceType.machine,
            onDeviceTapped: (_) {},
            showHeader: true,
            headerText: 'Machines',
            errorMessage: 'Connection failed: timeout',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connection failed: timeout'), findsOneWidget);
    });
  });
}
