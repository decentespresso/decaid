import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

const _id = 'hidden-settings.reaplugin';

String _manifest() => jsonEncode({
  'id': _id,
  'author': 'Test',
  'name': 'Hidden settings fixture',
  'description': 'Hidden settings fixture',
  'version': '1.0.0',
  'apiVersion': 1,
  'permissions': <String>[],
  'settings': {
    'HiddenMode': {
      'type': 'enum',
      'values': ['a', 'b'],
      'default': 'a',
      'hidden': true,
    },
    'Visible': {
      'type': 'enum',
      'values': ['a', 'b'],
      'default': 'a',
    },
  },
  'api': <Object>[],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory tempDir;
  late PluginLoaderService service;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('plugin_hidden_settings');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => tempDir.path,
    );
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    final dir = Directory('${tempDir.path}/plugins/$_id')
      ..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(_manifest());
    File('${dir.path}/plugin.js').writeAsStringSync(
      'function createPlugin() { return { id: "$_id", onLoad() {} }; }',
    );
    SharedPreferences.setMockInitialValues({
      'plugin.settings.$_id': jsonEncode({
        'HiddenMode': 'legacy',
        'Visible': 'a',
      }),
    });
    service = PluginLoaderService(kvStore: FakeKeyValueStoreService());
  });

  tearDown(() async {
    await service.dispose();
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    messenger.setMockMessageHandler('flutter/assets', null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('hidden out-of-range enum survives load, save and reload', () async {
    await service.initialize();

    final loaded = await service.pluginSettings(_id);
    expect(loaded['HiddenMode'], 'legacy');
    expect(loaded['Visible'], 'a');

    await service.savePluginSettings(_id, {'Visible': 'b'});
    final afterSave = await service.pluginSettings(_id);
    expect(afterSave['HiddenMode'], 'legacy');
    expect(afterSave['Visible'], 'b');
    final prefs = await SharedPreferences.getInstance();
    final persisted = prefs.getString('plugin.settings.$_id')!;
    expect((jsonDecode(persisted) as Map)['HiddenMode'], 'legacy');

    await service.dispose();
    SharedPreferences.setMockInitialValues({'plugin.settings.$_id': persisted});
    service = PluginLoaderService(kvStore: FakeKeyValueStoreService());
    await service.initialize();

    final reloaded = await service.pluginSettings(_id);
    expect(reloaded['HiddenMode'], 'legacy');
    expect(reloaded['Visible'], 'b');
  });

  test('hidden scalar setting reconciles after a manifest retype', () async {
    final manifest = jsonDecode(_manifest()) as Map<String, dynamic>;
    manifest['settings'] = {
      'HiddenCount': {'type': 'number', 'default': 7, 'hidden': true},
      'Visible': {
        'type': 'enum',
        'values': ['a', 'b'],
        'default': 'a',
      },
    };
    final dir = Directory('${tempDir.path}/plugins/$_id');
    File('${dir.path}/manifest.json').writeAsStringSync(jsonEncode(manifest));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'plugin.settings.$_id',
      jsonEncode({'HiddenCount': 'not-a-number', 'Visible': 'a'}),
    );

    await service.initialize();

    final loaded = await service.pluginSettings(_id);
    expect(loaded['HiddenCount'], 7);
    expect(loaded['Visible'], 'a');
  });
}
