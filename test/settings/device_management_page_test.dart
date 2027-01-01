import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Router;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/plugins/plugin_device_service.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_scale.dart';
import 'package:reaprime/src/settings/device_management_page.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shelf_plus/shelf_plus.dart' hide Response;
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_scale.dart';
import '../helpers/test_usb_hds.dart';
import '../plugins/plugin_test_helpers.dart';

class _UnusedPluginLoaderService extends Fake implements PluginLoaderService {}

class _InformationPluginScale extends PluginScale {
  _InformationPluginScale({
    required super.deviceId,
    required super.name,
    required super.pluginId,
    super.surfaces,
    required String firmwareVersion,
    int? batteryLevel,
  }) : _information = BehaviorSubject<DeviceInformation?>.seeded(
         DeviceInformation(
           firmwareVersion: firmwareVersion,
           batteryLevel: batteryLevel,
         ),
       ),
       super(capabilities: const {}, invoke: (_, _) async => const {});

  final BehaviorSubject<DeviceInformation?> _information;

  @override
  DeviceInformation? get currentDeviceInformation => _information.value;

  @override
  Stream<DeviceInformation?> get deviceInformation => _information.stream;

  @override
  void publishInfo(Map<String, dynamic> info, {String? session}) {}

  @override
  Future<void> dispose() async {
    await _information.close();
    await super.dispose();
  }
}

class _InformationScale extends TestScale implements DeviceInformationCapable {
  _InformationScale({
    required super.deviceId,
    required String firmwareVersion,
    int? batteryLevel,
  }) : _information = DeviceInformation(
         firmwareVersion: firmwareVersion,
         batteryLevel: batteryLevel,
       ),
       _informationSubject = BehaviorSubject<DeviceInformation?>.seeded(
         DeviceInformation(
           firmwareVersion: firmwareVersion,
           batteryLevel: batteryLevel,
         ),
       );

  DeviceInformation? _information;
  final BehaviorSubject<DeviceInformation?> _informationSubject;

  @override
  DeviceInformation? get currentDeviceInformation => _information;

  @override
  Stream<DeviceInformation?> get deviceInformation =>
      _informationSubject.stream;

  void emitFirmware(String firmwareVersion) {
    _information = DeviceInformation(firmwareVersion: firmwareVersion);
    _informationSubject.add(_information);
  }
}

Future<void> registerSettingsDevice(
  PluginDeviceService service, {
  required String handle,
  required PluginDriverType type,
  String? role = 'settings',
}) => service.register(
  pluginId: 'test.plugin',
  generation: 1,
  registrationHandle: handle,
  definition: {
    'driverId': type.name,
    'instanceId': handle,
    'name': '$handle name',
    'vendor': 'Test',
    'dataChannels': [
      {'key': 'value', 'type': 'number'},
    ],
    'commands': <dynamic>[],
  },
  driver: PluginDriverDeclaration(
    id: type.name,
    type: type,
    surfaces: role == null
        ? const []
        : [
            PluginDeviceSurface(
              id: 'panel',
              role: role,
              endpoint: 'device-settings',
            ),
          ],
  ),
  invoke: (_, _) async => const {},
);

void main() {
  testWidgets('USB HDS family preference remains selected after reattachment', (
    tester,
  ) async {
    final discovery = MockDeviceDiscoveryService();
    final devices = DeviceController([discovery]);
    await devices.initialize();
    final store = MockSettingsService();
    final settings = SettingsController(store);
    await settings.loadSettings();
    final first = TestUsbHds(deviceId: 'usb-1a86-7522-unknown-1004');
    final second = TestUsbHds(deviceId: 'usb-1a86-7522-unknown-1005');
    discovery.addDevice(first);
    discovery.addDevice(second);

    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: devices,
            isPluginRuntimeActive: (_) => false,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Half Decent Scale (USB)'), findsOneWidget);
    await tester.ensureVisible(find.text('Half Decent Scale (USB)'));
    await tester.tap(find.text('Half Decent Scale (USB)'));
    await tester.pumpAndSettle();

    expect(settings.preferredScaleId, 'usb-hds:any');
    expect(await store.preferredScaleId(), 'usb-hds:any');
    final scaleSection = find.ancestor(
      of: find.text('Auto-connect Scale'),
      matching: find.byType(ShadCard),
    );
    expect(
      find.descendant(
        of: scaleSection,
        matching: find.byIcon(Icons.radio_button_checked),
      ),
      findsOneWidget,
    );

    discovery.clear();
    final replacement = TestUsbHds(deviceId: 'usb-1a86-7522-unknown-1006');
    discovery.addDevice(replacement);
    await tester.pump();
    await tester.pump();
    expect(find.text('Half Decent Scale (USB)'), findsOneWidget);
    expect(
      find.descendant(
        of: scaleSection,
        matching: find.byIcon(Icons.radio_button_checked),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
    devices.dispose();
    discovery.dispose();
    first.dispose();
    second.dispose();
    replacement.dispose();
  });

  testWidgets('shows the full device ID instead of a truncated suffix', (
    tester,
  ) async {
    final discovery = MockDeviceDiscoveryService();
    final devices = DeviceController([discovery]);
    await devices.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    const deviceId = 'usb-1a86-7522-unknown-1004';
    final scale = TestScale(deviceId: deviceId);
    discovery.addDevice(scale);

    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: devices,
            isPluginRuntimeActive: (_) => false,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('ID: $deviceId'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
    devices.dispose();
    discovery.dispose();
    scale.dispose();
  });

  testWidgets(
    'long plugin IDs keep firmware battery and settings action usable',
    (tester) async {
      const deviceId =
          'plugin:felicita-arc.reaplugin:felicita:e0:ff:f1:40:51:74';
      final discovery = MockDeviceDiscoveryService();
      final devices = DeviceController([discovery]);
      await devices.initialize();
      final settings = SettingsController(MockSettingsService());
      await settings.loadSettings();
      final scale = _InformationPluginScale(
        deviceId: deviceId,
        name: 'Bench Scale',
        pluginId: 'felicita-arc.reaplugin',
        surfaces: const [
          PluginDeviceSurface(
            id: 'panel',
            role: 'settings',
            endpoint: 'device-settings',
          ),
        ],
        firmwareVersion: 'R029',
        batteryLevel: 82,
      );
      discovery.addDevice(scale);
      final launched = <Uri>[];

      await tester.pumpWidget(
        ShadApp(
          home: ScaffoldMessenger(
            child: DeviceManagementPage(
              settingsController: settings,
              deviceController: devices,
              isPluginRuntimeActive: (_) => true,
              settingsLauncher: (uri) async {
                launched.add(uri);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.text(
          'ID: $deviceId · Firmware: R029 · Battery: 82% (device-reported)',
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Device settings'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Device settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Device settings'));
      await tester.pump();
      expect(launched.single.queryParameters['deviceId'], deviceId);

      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
      devices.dispose();
      discovery.dispose();
      await scale.dispose();
    },
  );

  testWidgets('launches the authority href with opaque IDs encoded once', (
    tester,
  ) async {
    final discovery = MockDeviceDiscoveryService();
    final controller = DeviceController([discovery]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    const deviceId = 'not-the-owner:%2F +?&/設定';
    const endpoint = 'panel%2F +設定';
    const deviceName = 'Opaque:%2F +?&/設定';
    final device = PluginScale(
      deviceId: deviceId,
      name: deviceName,
      pluginId: 'explicit.owner',
      capabilities: const {},
      surfaces: const [
        PluginDeviceSurface(id: 'panel', role: 'settings', endpoint: endpoint),
      ],
      invoke: (_, _) async => const {},
    );
    discovery.addDevice(device);
    final launched = <Uri>[];
    await tester.pumpWidget(
      ShadApp(
        home: DeviceManagementPage(
          settingsController: settings,
          deviceController: controller,
          isPluginRuntimeActive: (id) => id == 'explicit.owner',
          settingsLauncher: (uri) async {
            launched.add(uri);
            return true;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Device settings'));
    await tester.pump();
    expect(
      launched.single.toString(),
      'http://localhost:8080/api/v1/plugins/explicit.owner/panel%252F%20+%E8%A8%AD%E5%AE%9A'
      '?ui=1&deviceId=not-the-owner%3A%252F+%2B%3F%26%2F%E8%A8%AD%E5%AE%9A'
      '&deviceName=Opaque%3A%252F+%2B%3F%26%2F%E8%A8%AD%E5%AE%9A',
    );
    expect(launched.single.queryParameters, {
      'ui': '1',
      'deviceId': deviceId,
      'deviceName': deviceName,
    });
    expect(
      launched.single.toString(),
      Uri.parse('http://localhost:8080')
          .resolve(
            device.surfaceAuthority!
                .resolve(deviceId, deviceName: deviceName)
                .single['href']!,
          )
          .toString(),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    discovery.dispose();
    await device.dispose();
  });

  testWidgets('opens independent Scale, Sensor and Grinder settings', (
    tester,
  ) async {
    final service = PluginDeviceService();
    final nativeDiscovery = MockDeviceDiscoveryService();
    final controller = DeviceController([service, nativeDiscovery]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    for (final (handle, type) in [
      ('one', PluginDriverType.scale),
      ('two', PluginDriverType.scale),
      ('sensor', PluginDriverType.sensor),
      ('grinder', PluginDriverType.grinder),
    ]) {
      await registerSettingsDevice(service, handle: handle, type: type);
    }
    await registerSettingsDevice(
      service,
      handle: 'plain',
      type: PluginDriverType.grinder,
      role: null,
    );
    await registerSettingsDevice(
      service,
      handle: 'diagnostics',
      type: PluginDriverType.sensor,
      role: 'diagnostics',
    );
    nativeDiscovery.addDevice(TestScale(deviceId: 'native'));
    final launched = <Uri>[];
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: controller,
            isPluginRuntimeActive: (id) => id == 'test.plugin',
            settingsLauncher: (uri) async {
              launched.add(uri);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Device settings'), findsNWidgets(4));
    for (var index = 0; index < 4; index++) {
      final action = find.byTooltip('Device settings').at(index);
      await tester.ensureVisible(action);
      await tester.pump();
      await tester.tap(action);
      await tester.pump();
    }
    expect(launched.map((uri) => uri.queryParameters['deviceId']).toSet(), {
      'plugin:test.plugin:scale:one',
      'plugin:test.plugin:scale:two',
      'plugin:test.plugin:sensor:sensor',
      'plugin:test.plugin:grinder:grinder',
    });
    expect(find.byTooltip('Device diagnostics'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Device diagnostics'));
    await tester.pump();
    await tester.tap(find.byTooltip('Device diagnostics'));
    await tester.pump();
    expect(
      launched.removeLast().queryParameters['deviceId'],
      'plugin:test.plugin:sensor:diagnostics',
    );
    expect(find.text('Auto-connect Grinder'), findsOneWidget);
    await tester.ensureVisible(find.text('grinder name'));
    await tester.tap(find.text('grinder name'));
    await tester.pumpAndSettle();
    expect(
      settings.preferredGrinderDeviceId,
      'plugin:test.plugin:grinder:grinder',
    );
    final grinderSection = find.ancestor(
      of: find.text('Auto-connect Grinder'),
      matching: find.byType(ShadCard),
    );
    final clearGrinder = find.descendant(
      of: grinderSection,
      matching: find.text('None'),
    );
    await tester.ensureVisible(clearGrinder);
    await tester.tap(clearGrinder);
    await tester.pumpAndSettle();
    expect(settings.preferredGrinderDeviceId, isNull);
    for (final uri in launched) {
      final deviceId = uri.queryParameters['deviceId']!;
      final deviceName = controller.devices
          .singleWhere((device) => device.deviceId == deviceId)
          .name;
      expect(uri.queryParameters['deviceName'], deviceName);
      expect(
        uri.toString(),
        'http://localhost:8080/api/v1/plugins/test.plugin/device-settings'
        '?ui=1&deviceId=${Uri.encodeQueryComponent(deviceId)}'
        '&deviceName=${Uri.encodeQueryComponent(deviceName)}',
      );
      expect(
        uri.queryParameters.keys,
        unorderedEquals(['ui', 'deviceId', 'deviceName']),
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    service.dispose();
    nativeDiscovery.dispose();
  });

  testWidgets('scale offers settings and diagnostics surfaces side by side', (
    tester,
  ) async {
    final discovery = MockDeviceDiscoveryService();
    final controller = DeviceController([discovery]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    final device = PluginScale(
      deviceId: 'plugin:skale:skale:one',
      name: 'Skale',
      pluginId: 'skale',
      capabilities: const {},
      surfaces: const [
        PluginDeviceSurface(
          id: 'diag',
          role: 'diagnostics',
          endpoint: 'device-diagnostics',
        ),
        PluginDeviceSurface(
          id: 'settings',
          role: 'settings',
          endpoint: 'device-settings',
        ),
      ],
      invoke: (_, _) async => const {},
    );
    discovery.addDevice(device);
    var runtimeActive = true;
    final launched = <Uri>[];
    await tester.pumpWidget(
      ShadApp(
        home: DeviceManagementPage(
          settingsController: settings,
          deviceController: controller,
          isPluginRuntimeActive: (_) => runtimeActive,
          settingsLauncher: (uri) async {
            launched.add(uri);
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Device settings'));
    await tester.pump();
    await tester.tap(find.byTooltip('Device diagnostics'));
    await tester.pump();
    expect(launched.map((uri) => uri.path), [
      '/api/v1/plugins/skale/device-settings',
      '/api/v1/plugins/skale/device-diagnostics',
    ]);

    runtimeActive = false;
    await tester.pumpWidget(
      ShadApp(
        home: DeviceManagementPage(
          settingsController: settings,
          deviceController: controller,
          isPluginRuntimeActive: (_) => runtimeActive,
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Device settings'), findsNothing);
    expect(find.byTooltip('Device diagnostics'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
    controller.dispose();
    discovery.dispose();
    await device.dispose();
  });

  testWidgets('retired and unloaded device callbacks refuse launch', (
    tester,
  ) async {
    final service = PluginDeviceService();
    final controller = DeviceController([service]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    await registerSettingsDevice(
      service,
      handle: 'one',
      type: PluginDriverType.scale,
    );
    var launchCount = 0;
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: controller,
            isPluginRuntimeActive: (id) => id == 'test.plugin',
            settingsLauncher: (_) async {
              launchCount++;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    final retiredAction = tester
        .widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.settings_outlined),
        )
        .onPressed!;
    await service.unregister(
      pluginId: 'test.plugin',
      generation: 1,
      registrationHandle: 'one',
    );
    await tester.pump();
    expect(controller.devices, isEmpty);
    await registerSettingsDevice(
      service,
      handle: 'one',
      type: PluginDriverType.scale,
    );
    await tester.pump();
    retiredAction();
    await tester.pump();
    expect(launchCount, 0);
    expect(find.text('Unable to open device settings.'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(DeviceManagementPage)))
        .removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('Unable to open device settings.'), findsNothing);
    await service.unregister(
      pluginId: 'test.plugin',
      generation: 1,
      registrationHandle: 'one',
    );
    await registerSettingsDevice(
      service,
      handle: 'two',
      type: PluginDriverType.grinder,
    );
    await tester.pump();
    final unloadedAction = tester
        .widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.settings_outlined),
        )
        .onPressed!;
    await service.removeAllForPlugin('test.plugin', 1);
    await tester.pump();
    expect(controller.devices, isEmpty);
    unloadedAction();
    await tester.pump();
    expect(launchCount, 0);
    expect(find.text('Unable to open device settings.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    service.dispose();
  });

  testWidgets('refuses settings while plugin unload awaits disconnect', (
    tester,
  ) async {
    const fixture = 'test/fixtures/plugins/plugin-device-settings.reaplugin';
    final manifest = PluginManifest.fromJson(
      jsonDecode(File('$fixture/manifest.json').readAsStringSync()),
    );
    final manager = PluginManager(kvStore: FakeKeyValueStoreService());
    final controller = DeviceController([manager.deviceService]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    await manager.loadPlugin(
      id: manifest.id,
      manifest: manifest,
      settings: {},
      jsCode: File('$fixture/plugin.js').readAsStringSync(),
    );
    final disconnect = Completer<void>();
    var disconnectStarted = false;
    await manager.deviceService.register(
      pluginId: manifest.id,
      generation: 1,
      registrationHandle: 'one',
      definition: {
        'driverId': manifest.drivers.single.id,
        'instanceId': 'one',
        'name': 'Delayed sensor',
        'vendor': 'Mock',
        'dataChannels': [
          {'key': 'value', 'type': 'number'},
        ],
      },
      driver: manifest.drivers.single,
      invoke: (operation, _) async {
        if (operation == PluginDeviceOperation.disconnect) {
          disconnectStarted = true;
          await disconnect.future;
        }
        return const {};
      },
    );
    final app = Router().plus;
    PluginsHandler(
      pluginManager: manager,
      pluginService: _UnusedPluginLoaderService(),
    ).addRoutes(app);
    var launchCount = 0;
    var httpRequestCount = 0;
    int? httpStatus;
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: controller,
            isPluginRuntimeActive: manager.isPluginRuntimeActive,
            settingsLauncher: (uri) async {
              launchCount++;
              httpRequestCount++;
              final response = await app.call(Request('GET', uri));
              httpStatus = response.statusCode;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Device settings'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Device settings'));
    await tester.pumpAndSettle();
    var unloadComplete = false;
    final unload = manager.unloadPlugin(manifest.id).then((_) {
      unloadComplete = true;
    });
    unawaited(unload);
    try {
      await tester.pump();
      expect(disconnectStarted, isTrue);
      expect(manager.isPluginRuntimeActive(manifest.id), isFalse);
      expect(unloadComplete, isFalse);
      expect(controller.devices, hasLength(1));
      await tester.tap(find.byTooltip('Device settings'));
      await tester.pump();
      expect(launchCount, 0, reason: 'retiring runtime must refuse launch');
      expect(httpRequestCount, 0);
      expect(httpStatus, isNull);
      expect(find.text('Unable to open device settings.'), findsOneWidget);
      settings.notifyListeners();
      await tester.pump();
      expect(find.byTooltip('Device settings'), findsNothing);
    } finally {
      disconnect.complete();
      await unload;
      await tester.pumpAndSettle();
      expect(unloadComplete, isTrue);
      expect(controller.devices, isEmpty);
      expect(manager.activePendingOpCount, 0);
      expect(manager.activeTimerCount, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await manager.dispose();
    }
  });

  testWidgets('browser refusal and exception show an error', (tester) async {
    final service = PluginDeviceService();
    final controller = DeviceController([service]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    await registerSettingsDevice(
      service,
      handle: 'one',
      type: PluginDriverType.scale,
    );
    var throwOnLaunch = false;
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: controller,
            isPluginRuntimeActive: (id) => id == 'test.plugin',
            settingsLauncher: (_) async {
              if (throwOnLaunch) throw StateError('browser unavailable');
              return false;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Device settings'));
    await tester.pump();
    expect(find.text('Unable to open device settings.'), findsOneWidget);
    expect(find.text('Unable to open device diagnostics.'), findsNothing);
    ScaffoldMessenger.of(tester.element(find.byType(DeviceManagementPage)))
        .removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('Unable to open device settings.'), findsNothing);
    throwOnLaunch = true;
    await tester.tap(find.byTooltip('Device settings'));
    await tester.pump();
    expect(find.text('Unable to open device settings.'), findsOneWidget);
    expect(find.text('Unable to open device diagnostics.'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    service.dispose();
  });

  testWidgets('diagnostics-only launch failures show a diagnostics error', (
    tester,
  ) async {
    final service = PluginDeviceService();
    final controller = DeviceController([service]);
    await controller.initialize();
    final settings = SettingsController(MockSettingsService());
    await settings.loadSettings();
    await registerSettingsDevice(
      service,
      handle: 'one',
      type: PluginDriverType.scale,
      role: 'diagnostics',
    );
    var throwOnLaunch = false;
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: DeviceManagementPage(
            settingsController: settings,
            deviceController: controller,
            isPluginRuntimeActive: (id) => id == 'test.plugin',
            settingsLauncher: (_) async {
              if (throwOnLaunch) throw StateError('browser unavailable');
              return false;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('Device settings'), findsNothing);
    expect(find.byTooltip('Device diagnostics'), findsOneWidget);
    await tester.tap(find.byTooltip('Device diagnostics'));
    await tester.pump();
    expect(find.text('Unable to open device diagnostics.'), findsOneWidget);
    expect(find.text('Unable to open device settings.'), findsNothing);
    ScaffoldMessenger.of(tester.element(find.byType(DeviceManagementPage)))
        .removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('Unable to open device diagnostics.'), findsNothing);
    throwOnLaunch = true;
    await tester.tap(find.byTooltip('Device diagnostics'));
    await tester.pump();
    expect(find.text('Unable to open device diagnostics.'), findsOneWidget);
    expect(find.text('Unable to open device settings.'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    service.dispose();
  });
  testWidgets('shows firmware and follows a same-ID replacement scale', (
    tester,
  ) async {
    final discovery = MockDeviceDiscoveryService();
    final deviceController = DeviceController([discovery]);
    await deviceController.initialize();
    final settingsController = SettingsController(MockSettingsService());
    await settingsController.loadSettings();

    final first = _InformationScale(
      deviceId: 'skale-device',
      firmwareVersion: 'R029',
      batteryLevel: 82,
    );
    discovery.addDevice(first);

    await tester.pumpWidget(
      ShadApp(
        home: DeviceManagementPage(
          settingsController: settingsController,
          deviceController: deviceController,
          isPluginRuntimeActive: (_) => false,
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Firmware: R029'), findsOneWidget);
    expect(
      find.textContaining('Battery: 82% (device-reported)'),
      findsOneWidget,
    );

    discovery.clear();
    final replacement = _InformationScale(
      deviceId: 'skale-device',
      firmwareVersion: 'R030',
    );
    discovery.addDevice(replacement);
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('Firmware: R030'), findsOneWidget);

    replacement.emitFirmware('R031');
    await tester.pump();

    expect(find.textContaining('Firmware: R031'), findsOneWidget);

    first.emitFirmware('stale');
    await tester.pump();

    expect(find.textContaining('Firmware: R031'), findsOneWidget);
    expect(find.textContaining('Firmware: stale'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    deviceController.dispose();
    discovery.dispose();
  });
}
