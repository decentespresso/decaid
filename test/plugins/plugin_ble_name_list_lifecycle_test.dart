import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_ble_matcher.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

const _id = 'name.list.reaplugin';

final _listedName = BleAdvertisementEvidence(
  name: 'Humidity Probe',
  serviceUuids: const [],
);
final _otherListedName = BleAdvertisementEvidence(
  name: 'BOOKOO_SC',
  serviceUuids: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late FakeKeyValueStoreService store;
  final services = <PluginLoaderService>[];

  Future<PluginLoaderService> startLoader() async {
    final service = PluginLoaderService(kvStore: store);
    services.add(service);
    await service.initialize();
    return service;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_ble_name_list');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => tempDir.path,
      )
      ..setMockMessageHandler('flutter/assets', (_) async => null);
    store = FakeKeyValueStoreService();
  });

  tearDown(() async {
    for (final service in services.reversed) {
      if (service.lifecycle != PluginLoaderLifecycle.disposed) {
        await service.dispose();
      }
    }
    services.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      )
      ..setMockMessageHandler('flutter/assets', null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> install(PluginLoaderService service) async {
    final source = Directory('${tempDir.path}/source')..createSync();
    final manifest = testManifest(
      _id,
      permissions: {PluginPermissions.emit, PluginPermissions.transportBle},
      drivers: [
        PluginDriverDeclaration(
          id: 'humidity',
          type: PluginDriverType.sensor,
          ble: PluginBleMatcher.fromJson({
            'name': [
              {'prefix': 'bookoo'},
              {'exact': 'Humidity Probe'},
            ],
          }),
        ),
      ],
    );
    File('${source.path}/manifest.json')
        .writeAsStringSync(jsonEncode(manifest.toJson()));
    File('${source.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return {
    id: "$_id",
    async onLoad() {
      await host.devices.bindDriver('humidity', {create() { return {}; }});
      host.emit('bound', true);
    },
    onUnload() {},
    onEvent() {}
  };
}
''');
    await service.addPlugin(source.path);
  }

  Future<void> loadAndBind(PluginLoaderService service) async {
    final bound = service.pluginManager.emitStream
        .firstWhere((event) => event['event'] == 'bound')
        .timeout(const Duration(seconds: 2));
    await service.loadPlugin(_id);
    await bound;
  }

  PluginBleOwnership decide(
    PluginLoaderService service,
    BleAdvertisementEvidence evidence,
  ) => service.pluginManager.bleService.registry.decide(evidence).kind;

  test('a loaded name list plugin claims every listed name', () async {
    final service = await startLoader();
    await install(service);
    await loadAndBind(service);

    expect(decide(service, _listedName), PluginBleOwnership.plugin);
    expect(decide(service, _otherListedName), PluginBleOwnership.plugin);
  });

  test(
    'disabling a name list plugin releases every listed name to native',
    () async {
      final service = await startLoader();
      await install(service);
      await loadAndBind(service);

      await service.disablePlugin(_id);

      expect(service.isPluginLoaded(_id), isFalse);
      expect(await service.shouldAutoLoad(_id), isFalse);
      expect(service.pluginManager.bleService.registry.hasDrivers, isFalse);
      expect(decide(service, _listedName), PluginBleOwnership.native);
      expect(decide(service, _otherListedName), PluginBleOwnership.native);
    },
  );

  test('a disabled name list plugin stays unclaimed after restart', () async {
    final first = await startLoader();
    await install(first);
    await loadAndBind(first);
    await first.disablePlugin(_id);
    await first.dispose();

    final restarted = await startLoader();

    expect(restarted.isPluginLoaded(_id), isFalse);
    expect(restarted.pluginManager.bleService.registry.hasDrivers, isFalse);
    expect(decide(restarted, _listedName), PluginBleOwnership.native);
    expect(decide(restarted, _otherListedName), PluginBleOwnership.native);
  });
}
