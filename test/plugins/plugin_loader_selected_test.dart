import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

const _picked = 'picked.reaplugin';
const _other = 'other.reaplugin';
const _broken = 'broken.reaplugin';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late PluginLoaderService service;

  void install(String id, {bool broken = false}) {
    final dir = Directory('${root.path}/plugins/$id')
      ..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'author': 'Test',
        'name': id,
        'description': 'Lean mode fixture',
        'version': '1.0.0',
        'apiVersion': 1,
        'permissions': <String>[],
        'settings': <String, dynamic>{},
        'api': <Object>[],
      }),
    );
    File('${dir.path}/plugin.js').writeAsStringSync(
      broken
          ? 'throw new Error("broken fixture");'
          : 'function createPlugin(host) { return { id: "$id", onLoad() {} }; }',
    );
  }

  Future<Map<String, Object?>> autoload() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final key in prefs.getKeys())
        if (key.startsWith('plugin.autoload.')) key: prefs.get(key),
    };
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('plugin_selected');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    SharedPreferences.setMockInitialValues({'plugin.autoload.$_other': true});
    install(_picked);
    install(_other);
    install(_broken, broken: true);
    service = PluginLoaderService(kvStore: FakeKeyValueStoreService());
  });

  tearDown(() async {
    await service.dispose();
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    messenger.setMockMessageHandler('flutter/assets', null);
    root.deleteSync(recursive: true);
  });

  test('loads only the selected plugin and leaves autoload alone', () async {
    var settingsApplied = false;
    service.applyPendingSettings = () async => settingsApplied = true;
    final before = await autoload();
    await service.initializeSelected({_picked});

    expect(service.loadedPlugins.map((plugin) => plugin.pluginId), [_picked]);
    expect(settingsApplied, isTrue);
    expect(await autoload(), before);
  });

  test('marks the service ready so machine control can be granted', () async {
    await service.initializeSelected({_picked});
    await service.setMachineControlGrant(_picked, true);
    expect(service.machineControlGranted(_picked), isTrue);
  });

  test('one broken or missing plugin does not stop the others', () async {
    final before = await autoload();
    await service.initializeSelected({_broken, 'absent.reaplugin', _picked});
    expect(service.isPluginLoaded(_picked), isTrue);
    expect(service.isPluginLoaded(_broken), isFalse);
    for (var i = 0; i < 4; i++) {
      await service.initializeSelected({_broken});
    }
    expect(await autoload(), before);
  });

  test(
    'a full initialize afterwards does not load the other plugins',
    () async {
      await service.initializeSelected({_picked});
      await service.initialize();
      expect(service.isPluginLoaded(_other), isFalse);
      expect(await autoload(), {'plugin.autoload.$_other': true});
    },
  );

  test(
    'a load interrupted by an exit is skipped until selected again',
    () async {
      SharedPreferences.setMockInitialValues({
        'plugin.watchdog.loadingSelected': _picked,
      });
      await service.initializeSelected({_picked});
      expect(service.isPluginLoaded(_picked), isFalse);
      expect(await autoload(), isEmpty);

      await service.applySelection(_picked, selected: true);
      expect(service.isPluginLoaded(_picked), isTrue);
    },
  );

  test('selection changes apply at once in a lean session', () async {
    await service.initializeOwnership();
    await service.applySelection(_picked, selected: true);
    expect(service.isPluginLoaded(_picked), isTrue);
    await service.applySelection(_picked, selected: false);
    expect(service.isPluginLoaded(_picked), isFalse);
    expect(await autoload(), {'plugin.autoload.$_other': true});
  });

  test('selection changes wait for a restart in a full session', () async {
    await service.initialize();
    expect(service.isPluginLoaded(_other), isTrue);
    await service.applySelection(_other, selected: false);
    await service.applySelection(_picked, selected: true);
    expect(service.isPluginLoaded(_other), isTrue);
    expect(service.isPluginLoaded(_picked), isFalse);
  });
}
