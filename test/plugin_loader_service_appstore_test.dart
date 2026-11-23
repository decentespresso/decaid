import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeCredentialStore implements CredentialStore {
  Map<String, String> values = {};
  Completer<void>? _nextWriteStarted;
  Future<void>? _nextWriteRelease;
  Object? _nextDeleteError;

  void blockNextWrite(Completer<void> started, Future<void> release) {
    _nextWriteStarted = started;
    _nextWriteRelease = release;
  }

  void failNextDelete(Object error) {
    _nextDeleteError = error;
  }

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    final started = _nextWriteStarted;
    if (started != null) {
      final release = _nextWriteRelease!;
      _nextWriteStarted = null;
      _nextWriteRelease = null;
      started.complete();
      await release;
    }
    values = {...values, key: value};
  }

  @override
  Future<void> delete({required String key}) async {
    final error = _nextDeleteError;
    if (error != null) {
      _nextDeleteError = null;
      throw error;
    }
    values = Map.fromEntries(values.entries.where((entry) => entry.key != key));
  }
}

void _copyDirectorySync(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entity in source.listSync()) {
    final target = p.join(destination.path, p.basename(entity.path));
    if (entity is Directory) {
      _copyDirectorySync(entity, Directory(target));
    } else if (entity is File) {
      entity.copySync(target);
    }
  }
}

class FakeKvStore implements KeyValueStoreService {
  @override
  String namespaceIdentity(String namespace) => namespace;

  final Map<String, Map<String, Object>> _store = {};
  final _setEvents =
      StreamController<({String namespace, String key})>.broadcast(sync: true);
  Completer<void>? _nextWriteStarted;
  Future<void>? _nextWriteRelease;

  Stream<({String namespace, String key})> get setEvents => _setEvents.stream;

  Future<void> dispose() => _setEvents.close();

  void blockNextWrite(Completer<void> started, Future<void> release) {
    _nextWriteStarted = started;
    _nextWriteRelease = release;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    final started = _nextWriteStarted;
    if (started != null) {
      final release = _nextWriteRelease!;
      _nextWriteStarted = null;
      _nextWriteRelease = null;
      started.complete();
      await release;
    }
    _store.putIfAbsent(namespace, () => {})[key] = value;
    _setEvents.add((namespace: namespace, key: key));
  }

  @override
  Future<bool> delete({
    String namespace = 'default',
    required String key,
  }) async {
    return _store[namespace]?.remove(key) != null;
  }

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    return _store[namespace]?[key];
  }

  @override
  Future<List<String>> keys({String namespace = 'default'}) async {
    return _store[namespace]?.keys.toList() ?? [];
  }

  @override
  List<String> get namespaces => _store.keys.toList();

  @override
  Future<Map<String, Object>> getAll({String namespace = 'default'}) async {
    return Map.from(_store[namespace] ?? {});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PluginLoaderService App Store mode', () {
    late Directory bundledFixtureDir;
    late Directory tempDir;
    late PluginLoaderService service;
    late FakeCredentialStore credentialStore;
    late FakeKvStore kvStore;
    final bundledPluginIds = <String>[];
    var sourceCounter = 0;
    var failNextCredentialScopeWrite = false;

    const bundledPluginPaths = [
      'assets/plugins/time-to-ready.reaplugin',
      'assets/plugins/visualizer.reaplugin',
      'assets/plugins/settings.reaplugin',
      'assets/plugins/dye2.reaplugin',
      'assets/plugins/decent-profile.reaplugin',
      'assets/plugins/shot-upload.reaplugin',
      'assets/plugins/dcamp.reaplugin',
    ];

    Future<Object?> waitForStorage(
      String namespace,
      String key,
      Object? expected,
    ) async {
      while (true) {
        final changed = Completer<void>();
        final subscription = kvStore.setEvents.listen((event) {
          if (event.namespace == namespace &&
              event.key == key &&
              !changed.isCompleted) {
            changed.complete();
          }
        });
        try {
          final value = await kvStore.get(namespace: namespace, key: key);
          if (value == expected) return value;
          await changed.future.timeout(const Duration(seconds: 1));
        } on TimeoutException {
          return kvStore.get(namespace: namespace, key: key);
        } finally {
          await subscription.cancel();
        }
      }
    }

    Future<void> initializeService() => service.initialize();

    Future<void> installSettingsPlugin(Directory source) async {
      final manifest = jsonDecode(
        File(p.join(source.path, 'manifest.json')).readAsStringSync(),
      ) as Map<String, dynamic>;
      final pluginDir = Directory(
        p.join(tempDir.path, 'plugins', manifest['id'] as String),
      );
      _copyDirectorySync(source, pluginDir);
      await initializeService();
    }

    Directory makePluginSource(
      String id, {
      Map<String, Object> settings = const {},
      List<String> permissions = const [],
      String? jsCode,
      String? credentialScope,
    }) {
      final dir = Directory('${tempDir.path}/source_${sourceCounter++}')
        ..createSync();
      File('${dir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'author': 'Test',
          'name': 'Test plugin',
          'description': 'Test plugin',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': permissions,
          'credentialScope': ?credentialScope,
          'settings': settings,
          'api': <Object>[],
        }),
      );
      File('${dir.path}/plugin.js').writeAsStringSync(
        jsCode ??
            '''
function createPlugin() {
  return { id: "x", onLoad() {} };
}
''',
      );
      return dir;
    }

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      bundledFixtureDir = Directory.systemTemp.createTempSync(
        'plugin_appstore_fixture',
      );
      for (final pluginPath in bundledPluginPaths) {
        final pluginName = p.basename(pluginPath);
        final pluginDir = Directory(p.join(bundledFixtureDir.path, pluginName))
          ..createSync(recursive: true);
        File(p.join(pluginDir.path, 'manifest.json')).writeAsStringSync(
          await rootBundle.loadString('$pluginPath/manifest.json'),
        );
        File(p.join(pluginDir.path, 'plugin.js')).writeAsStringSync(
          await rootBundle.loadString('$pluginPath/plugin.js'),
        );
        final manifest = jsonDecode(
          File(p.join(pluginDir.path, 'manifest.json')).readAsStringSync(),
        ) as Map<String, dynamic>;
        bundledPluginIds.add(manifest['id'] as String);
      }
    });

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('plugin_appstore_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tempDir.path,
          );
      final pluginsDir = Directory(p.join(tempDir.path, 'plugins'))
        ..createSync(recursive: true);
      for (final entity in bundledFixtureDir.listSync()) {
        _copyDirectorySync(
          entity as Directory,
          Directory(p.join(pluginsDir.path, p.basename(entity.path))),
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      for (final pluginId in bundledPluginIds) {
        await prefs.setBool('plugin.autoload.$pluginId', false);
      }
      credentialStore = FakeCredentialStore();
      kvStore = FakeKvStore();
      failNextCredentialScopeWrite = false;
      service = PluginLoaderService(
        kvStore: kvStore,
        credentialStore: credentialStore,
        credentialScopeWriter: (pluginId, scope) async {
          if (failNextCredentialScopeWrite) {
            failNextCredentialScopeWrite = false;
            return false;
          }
          final prefs = await SharedPreferences.getInstance();
          final key = 'plugin.settings.credential-scope.$pluginId';
          return scope == null
              ? prefs.remove(key)
              : prefs.setString(key, scope);
        },
      );
      sourceCounter = 0;
    });

    tearDown(() async {
      await service.dispose();
      await kvStore.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    tearDownAll(() async {
      if (bundledFixtureDir.existsSync()) {
        bundledFixtureDir.deleteSync(recursive: true);
      }
    });

    test('addPlugin installs a plugin from a real source directory', () async {
      const id = 'installed.reaplugin';
      final source = makePluginSource(id);

      await initializeService();
      await service.addPlugin(source.path);

      final pluginDir = Directory('${tempDir.path}/plugins/$id');
      expect(pluginDir.existsSync(), isTrue);
      expect(File('${pluginDir.path}/manifest.json').existsSync(), isTrue);
      expect(File('${pluginDir.path}/plugin.js').existsSync(), isTrue);
      expect(service.getPluginManifest(id), isNotNull);
      expect(service.availablePlugins.any((m) => m.id == id), isTrue);
    });

    test('addPlugin replaces an already-installed plugin', () async {
      const id = 'replaced.reaplugin';
      await initializeService();
      await service.addPlugin(makePluginSource(id).path);

      final updatedSource = makePluginSource(id);
      File('${updatedSource.path}/v2.txt').writeAsStringSync('v2');

      await service.addPlugin(updatedSource.path);

      final pluginDir = Directory('${tempDir.path}/plugins/$id');
      expect(pluginDir.existsSync(), isTrue);
      expect(File('${pluginDir.path}/v2.txt').existsSync(), isTrue);
    });

    test('removePlugin deletes the installed plugin directory', () async {
      const id = 'removable.reaplugin';
      await initializeService();
      await service.addPlugin(makePluginSource(id).path);

      final pluginDir = Directory('${tempDir.path}/plugins/$id');
      expect(pluginDir.existsSync(), isTrue);

      await service.removePlugin(id);

      expect(pluginDir.existsSync(), isFalse);
      expect(service.getPluginManifest(id), isNull);
    });

    test('migrates and redacts legacy secure settings on first read', () async {
      const id = 'secure.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Username': {'type': 'string'},
            'Password': {'type': 'string', 'secure': true},
          },
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'plugin.settings.$id',
        jsonEncode({'Username': 'user', 'Password': 'secret'}),
      );

      expect(await service.pluginSettings(id), {
        'Username': 'user',
        'Password': {'isSet': true},
      });
      expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
        'Username': 'user',
      });
      expect(
        credentialStore.values.values.single,
        jsonEncode({'Password': 'secret'}),
      );
    });

    test(
      'secure setting patches set, preserve, and clear credentials',
      () async {
        const id = 'patch.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
          ),
        );

        await service.savePluginSettings(id, {
          'Username': 'first',
          'Password': 'secret',
        });
        await service.savePluginSettings(id, {
          'Username': 'second',
          'Password': {'isSet': true},
        });

        expect(await service.pluginSettings(id), {
          'Username': 'second',
          'Password': {'isSet': true},
        });

        await service.savePluginSettings(id, {'Password': null});

        expect(await service.pluginSettings(id), {
          'Username': 'second',
          'Password': {'isSet': false},
        });
        expect(credentialStore.values, isEmpty);
      },
    );

    test(
      'URL credential scope clears username and password on change',
      () async {
        const id = 'scoped-credentials.reaplugin';
        await initializeService();
        await service.addPlugin(
          makePluginSource(
            id,
            credentialScope: 'ServerUrl',
            settings: {
              'ServerUrl': {
                'type': 'string',
                'default': 'https://visualizer.coffee/',
              },
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
          ).path,
        );

        await service.savePluginSettings(id, {
          'Username': 'first-user',
          'Password': 'first-secret',
        });
        expect(await service.pluginSettings(id), {
          'Username': 'first-user',
          'Password': {'isSet': true},
        });

        await service.savePluginSettings(id, {
          'ServerUrl': 'HTTPS://HOST.EXAMPLE:443/base///',
        });
        expect(await service.pluginSettings(id), {
          'ServerUrl': 'https://host.example/base',
          'Password': {'isSet': false},
        });
        expect(credentialStore.values, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString('plugin.settings.credential-scope.$id'),
          'https://host.example/base',
        );
      },
    );

    test('normalized URL changes preserve credentials', () async {
      const id = 'same-scope.reaplugin';
      await initializeService();
      await service.addPlugin(
        makePluginSource(
          id,
          credentialScope: 'ServerUrl',
          settings: {
            'ServerUrl': {'type': 'string', 'default': 'https://host.example'},
            'Username': {'type': 'string'},
            'Password': {'type': 'string', 'secure': true},
          },
        ).path,
      );
      await service.savePluginSettings(id, {
        'ServerUrl': 'https://HOST.EXAMPLE:443///',
        'Username': 'user',
        'Password': 'secret',
      });
      await service.savePluginSettings(id, {
        'ServerUrl': 'https://host.example/',
      });
      expect(await service.pluginSettings(id), {
        'ServerUrl': 'https://host.example',
        'Username': 'user',
        'Password': {'isSet': true},
      });
      expect(
        credentialStore.values.values.single,
        jsonEncode({'Password': 'secret'}),
      );
    });

    test(
      'invalid scoped URL fails before changing persisted credentials',
      () async {
        const id = 'invalid-scope.reaplugin';
        await initializeService();
        await service.addPlugin(
          makePluginSource(
            id,
            credentialScope: 'ServerUrl',
            settings: {
              'ServerUrl': {
                'type': 'string',
                'default': 'https://host.example',
              },
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
          ).path,
        );
        await service.savePluginSettings(id, {
          'Username': 'user',
          'Password': 'secret',
        });
        for (final invalidUrl in [
          'https://host.example/?token=secret',
          'https://host.example:0',
          'https://host.example:65536',
          'https://host.example/../other',
          'https://user:password@host.example',
        ]) {
          await expectLater(
            service.savePluginSettings(id, {'ServerUrl': invalidUrl}),
            throwsA(isA<PluginSettingsValidationException>()),
          );
        }
        expect(await service.pluginSettings(id), {
          'Username': 'user',
          'Password': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Password': 'secret'}),
        );
      },
    );

    test(
      'masked credentials cannot cross scopes but explicit replacements can',
      () async {
        const id = 'scope-replacement.reaplugin';
        await initializeService();
        await service.addPlugin(
          makePluginSource(
            id,
            credentialScope: 'ServerUrl',
            settings: {
              'ServerUrl': {
                'type': 'string',
                'default': 'https://server-a.example',
              },
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
          ).path,
        );
        await service.savePluginSettings(id, {
          'Username': 'user-a',
          'Password': 'secret-a',
        });
        await service.savePluginSettings(id, {
          'ServerUrl': 'https://server-b.example',
          'Password': {'isSet': true},
        });
        expect(await service.pluginSettings(id), {
          'ServerUrl': 'https://server-b.example',
          'Password': {'isSet': false},
        });
        expect(credentialStore.values, isEmpty);
        await service.savePluginSettings(id, {
          'ServerUrl': 'https://server-c.example',
          'Username': 'user-c',
          'Password': 'secret-c',
        });
        expect(await service.pluginSettings(id), {
          'ServerUrl': 'https://server-c.example',
          'Username': 'user-c',
          'Password': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Password': 'secret-c'}),
        );
      },
    );

    test('scope persistence failure leaves rotation fail-closed', () async {
      const id = 'scope-write-failure.reaplugin';
      await initializeService();
      await service.addPlugin(
        makePluginSource(
          id,
          credentialScope: 'ServerUrl',
          settings: {
            'ServerUrl': {
              'type': 'string',
              'default': 'https://server-a.example',
            },
            'Username': {'type': 'string'},
            'Password': {'type': 'string', 'secure': true},
          },
        ).path,
      );
      await service.savePluginSettings(id, {
        'ServerUrl': 'https://server-a.example',
        'Username': 'user-a',
        'Password': 'secret-a',
      });
      failNextCredentialScopeWrite = true;
      await expectLater(
        service.savePluginSettings(id, {
          'ServerUrl': 'https://server-b.example',
          'Username': 'user-b',
          'Password': 'secret-b',
        }),
        throwsA(isA<StateError>()),
      );
      expect(credentialStore.values, isEmpty);
      expect(await service.pluginSettings(id), {
        'ServerUrl': 'https://server-a.example',
        'Username': 'user-a',
        'Password': {'isSet': false},
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('plugin.settings.credential-scope.$id'),
        'https://server-a.example',
      );
      final fresh = PluginLoaderService(
        kvStore: kvStore,
        credentialStore: credentialStore,
        credentialScopeWriter: (pluginId, scope) async {
          final freshPrefs = await SharedPreferences.getInstance();
          final key = 'plugin.settings.credential-scope.$pluginId';
          return scope == null
              ? freshPrefs.remove(key)
              : freshPrefs.setString(key, scope);
        },
      );
      await fresh.initialize();
      expect(await fresh.pluginSettings(id), {
        'ServerUrl': 'https://server-a.example',
        'Username': 'user-a',
        'Password': {'isSet': false},
      });
      final freshPrefs = await SharedPreferences.getInstance();
      expect(
        freshPrefs.getString('plugin.settings.credential-scope.$id'),
        'https://server-a.example',
      );
      await fresh.dispose();
    });

    for (final hasBinding in [true, false]) {
      test(
        'custom scope clears old credentials with binding=$hasBinding',
        () async {
          const id = 'scope-mismatch.reaplugin';
          await initializeService();
          await service.addPlugin(
            makePluginSource(
              id,
              credentialScope: 'ServerUrl',
              settings: {
                'ServerUrl': {
                  'type': 'string',
                  'default': 'https://server-a.example',
                },
                'Username': {'type': 'string'},
                'Password': {'type': 'string', 'secure': true},
              },
            ).path,
          );
          await service.savePluginSettings(id, {
            'Username': 'user-a',
            'Password': 'secret-a',
          });
          final prefs = await SharedPreferences.getInstance();
          if (!hasBinding) {
            await prefs.remove('plugin.settings.credential-scope.$id');
          }
          await prefs.setString(
            'plugin.settings.$id',
            jsonEncode({
              'ServerUrl': 'https://server-b.example',
              'Username': 'user-a',
              'Password': 'legacy-secret-a',
            }),
          );
          expect(await service.pluginSettings(id), {
            'ServerUrl': 'https://server-b.example',
            'Password': {'isSet': false},
          });
          expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
            'ServerUrl': 'https://server-b.example',
          });
          expect(await service.pluginSettings(id), {
            'ServerUrl': 'https://server-b.example',
            'Password': {'isSet': false},
          });
          expect(credentialStore.values, isEmpty);
        },
      );
    }

    test(
      'unbound legacy credentials migrate only to the default scope',
      () async {
        const id = 'default-legacy-scope.reaplugin';
        await initializeService();
        await service.addPlugin(
          makePluginSource(
            id,
            credentialScope: 'ServerUrl',
            settings: {
              'ServerUrl': {
                'type': 'string',
                'default': 'https://default.example',
              },
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
          ).path,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('plugin.settings.credential-scope.$id');
        await prefs.setString(
          'plugin.settings.$id',
          jsonEncode({'Username': 'legacy-user', 'Password': 'legacy-secret'}),
        );
        expect(await service.pluginSettings(id), {
          'Username': 'legacy-user',
          'Password': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Password': 'legacy-secret'}),
        );
        expect(
          prefs.getString('plugin.settings.credential-scope.$id'),
          'https://default.example',
        );
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Username': 'legacy-user',
        });
      },
    );

    test('ordinary setting patches set, preserve, and clear values', () async {
      const id = 'ordinary-patch.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Username': {'type': 'string'},
            'Theme': {'type': 'string'},
            'Nickname': {'type': 'string'},
          },
        ),
      );
      final prefs = await SharedPreferences.getInstance();

      await service.savePluginSettings(id, {
        'Username': 'user',
        'Theme': 'dark',
        'Nickname': 'nick',
      });

      await service.savePluginSettings(id, {'Username': 'new-user'});

      expect(await service.pluginSettings(id), {
        'Username': 'new-user',
        'Theme': 'dark',
        'Nickname': 'nick',
      });

      await service.savePluginSettings(id, {'Nickname': null});

      expect(await service.pluginSettings(id), {
        'Username': 'new-user',
        'Theme': 'dark',
      });
      expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
        'Username': 'new-user',
        'Theme': 'dark',
      });
    });

    test('enum settings reject values outside the manifest array', () async {
      const id = 'enum.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Roast': {
              'type': 'enum',
              'values': ['Light', 'Medium', 'Dark'],
            },
          },
        ),
      );

      await service.savePluginSettings(id, {'Roast': 'Light'});
      await expectLater(
        service.savePluginSettings(id, {'Roast': 'Obsolete'}),
        throwsA(isA<PluginSettingsValidationException>()),
      );

      expect(await service.pluginSettings(id), {'Roast': 'Light'});

      await service.savePluginSettings(id, {'Roast': null});
      expect(await service.pluginSettings(id), isEmpty);
    });

    test('rejects pipe-delimited enum manifest values', () async {
      await initializeService();
      await expectLater(
        service.addPlugin(
          makePluginSource(
            'invalid-enum.reaplugin',
            settings: {
              'Roast': {'type': 'enum', 'values': 'Light | Medium | Dark'},
            },
          ).path,
        ),
        throwsFormatException,
      );
    });

    test(
      'a mixed patch updates, preserves, and clears settings at once',
      () async {
        const id = 'mixed-patch.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Username': {'type': 'string'},
              'Theme': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
              'ApiKey': {'type': 'string', 'secure': true},
              'Token': {'type': 'string', 'secure': true},
            },
          ),
        );
        final prefs = await SharedPreferences.getInstance();

        await service.savePluginSettings(id, {
          'Username': 'user',
          'Theme': 'dark',
          'Password': 'secret',
          'ApiKey': 'key',
          'Token': 'token',
        });

        await service.savePluginSettings(id, {
          'Username': 'new-user',
          'Theme': null,
          'Password': 'new-secret',
          'ApiKey': {'isSet': true},
          'Token': null,
        });

        expect(await service.pluginSettings(id), {
          'Username': 'new-user',
          'Password': {'isSet': true},
          'ApiKey': {'isSet': true},
          'Token': {'isSet': false},
        });
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Username': 'new-user',
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Password': 'new-secret', 'ApiKey': 'key'}),
        );
      },
    );

    test('concurrent setting patches preserve both updates', () async {
      const id = 'concurrent-patch.reaplugin';
      const credentialKey = 'plugin.settings.secure.$id';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Username': {'type': 'string'},
            'Password': {'type': 'string', 'secure': true},
          },
        ),
      );
      credentialStore.values = {
        credentialKey: jsonEncode({'Password': 'old-secret'}),
      };
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'plugin.settings.$id',
        jsonEncode({'Username': 'old-user'}),
      );
      final staleWriteStarted = Completer<void>();
      final releaseStaleWrite = Completer<void>();
      credentialStore.blockNextWrite(
        staleWriteStarted,
        releaseStaleWrite.future,
      );

      final usernameUpdate = service.savePluginSettings(id, {
        'Username': 'new-user',
      });
      await staleWriteStarted.future;
      final passwordUpdate = service.savePluginSettings(id, {
        'Password': 'new-secret',
      });
      await Future<void>.delayed(Duration.zero);
      releaseStaleWrite.complete();
      await Future.wait([usernameUpdate, passwordUpdate]);

      expect(jsonDecode(credentialStore.values[credentialKey]!), {
        'Password': 'new-secret',
      });
      expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
        'Username': 'new-user',
      });
    });

    test('failed credential cleanup leaves uninstall retryable', () async {
      const id = 'retry-remove.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Password': {'type': 'string', 'secure': true},
          },
        ),
      );
      await service.savePluginSettings(id, {'Password': 'secret'});
      final pluginDir = Directory('${tempDir.path}/plugins/$id');
      credentialStore.failNextDelete(StateError('delete failed'));

      await expectLater(service.removePlugin(id), throwsStateError);

      expect(service.getPluginManifest(id), isNotNull);
      expect(pluginDir.existsSync(), isTrue);
      expect(credentialStore.values, isNotEmpty);

      await service.removePlugin(id);

      expect(service.getPluginManifest(id), isNull);
      expect(pluginDir.existsSync(), isFalse);
      expect(credentialStore.values, isEmpty);
    });

    test('assembles secure settings only for plugin onLoad', () async {
      const id = 'load-secure.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Username': {'type': 'string'},
            'Password': {'type': 'string', 'secure': true},
          },
          jsCode:
              '''
function createPlugin() {
  return {
    id: "$id",
    onLoad(settings) {
      if (settings.Username !== "user" || settings.Password !== "secret") {
        throw new Error("settings not assembled");
      }
    }
  };
}
''',
        ),
      );
      await service.savePluginSettings(id, {
        'Username': 'user',
        'Password': 'secret',
      });

      await service.loadPlugin(id);

      expect(service.isPluginLoaded(id), isTrue);
      expect(await service.pluginSettings(id), {
        'Username': 'user',
        'Password': {'isSet': true},
      });
    });

    test(
      'saving settings for a loaded plugin reloads it with the new value',
      () async {
        const id = 'live-apply.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Mode': {'type': 'string'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      host.storage({type: "write", key: "mode", data: settings.Mode});
    }
  };
}
''',
          ),
        );

        await service.savePluginSettings(id, {'Mode': 'off'});
        await service.loadPlugin(id);
        expect(await waitForStorage(id, 'mode', 'off'), 'off');
        final loadedGeneration = service.pluginManager.pluginGeneration(id)!;

        await service.savePluginSettings(id, {'Mode': 'auto'});

        expect(service.isPluginLoaded(id), isTrue);
        expect(await waitForStorage(id, 'mode', 'auto'), 'auto');
        expect(
          service.pluginManager.pluginGeneration(id),
          loadedGeneration + 2,
          reason: 'save must reload the loaded plugin exactly once',
        );
      },
    );

    test('saving settings for an unloaded plugin leaves it unloaded', () async {
      const id = 'unloaded-save.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Mode': {'type': 'string'},
          },
        ),
      );

      await service.savePluginSettings(id, {'Mode': 'auto'});

      expect(service.isPluginLoaded(id), isFalse);
      expect(await service.pluginSettings(id), {'Mode': 'auto'});
    });

    test(
      'concurrent saves on a loaded plugin reload without deadlocking',
      () async {
        const id = 'concurrent-loaded.reaplugin';
        const credentialKey = 'plugin.settings.secure.$id';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Username': {'type': 'string'},
              'Password': {'type': 'string', 'secure': true},
            },
            jsCode:
                '''
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''',
          ),
        );
        credentialStore.values = {
          credentialKey: jsonEncode({'Password': 'old-secret'}),
        };
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'plugin.settings.$id',
          jsonEncode({'Username': 'old-user'}),
        );
        await service.loadPlugin(id);

        final staleWriteStarted = Completer<void>();
        final releaseStaleWrite = Completer<void>();
        credentialStore.blockNextWrite(
          staleWriteStarted,
          releaseStaleWrite.future,
        );

        final usernameUpdate = service.savePluginSettings(id, {
          'Username': 'new-user',
        });
        await staleWriteStarted.future;
        final passwordUpdate = service.savePluginSettings(id, {
          'Password': 'new-secret',
        });
        await Future<void>.delayed(Duration.zero);
        releaseStaleWrite.complete();
        await Future.wait([usernameUpdate, passwordUpdate]);

        expect(service.isPluginLoaded(id), isTrue);
        expect(jsonDecode(credentialStore.values[credentialKey]!), {
          'Password': 'new-secret',
        });
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Username': 'new-user',
        });
        expect(await service.pluginSettings(id), {
          'Username': 'new-user',
          'Password': {'isSet': true},
        });
      },
    );

    test('a disable racing a settings save does not fail the save', () async {
      const id = 'save-disable-race.reaplugin';
      await installSettingsPlugin(
        makePluginSource(
          id,
          settings: {
            'Mode': {'type': 'string'},
          },
          permissions: ['pluginStorage'],
          jsCode:
              '''
function createPlugin(host) {
  return {
    id: "$id",
    onUnload() {
      host.storage({type: "write", key: "unloaded", data: true});
    }
  };
}
''',
        ),
      );
      await service.savePluginSettings(id, {'Mode': 'auto'});
      await service.loadPlugin(id);

      // Hold the mutation lock inside disable's unload (its onUnload storage
      // write blocks) while the save persists and then attempts to apply.
      final unloadStarted = Completer<void>();
      final releaseUnload = Completer<void>();
      kvStore.blockNextWrite(unloadStarted, releaseUnload.future);

      final disable = service.disablePlugin(id);
      await unloadStarted.future;
      final save = service.savePluginSettings(id, {'Mode': 'fast'});
      await Future<void>.delayed(Duration.zero);
      releaseUnload.complete();

      await Future.wait([save, disable]);

      expect(service.isPluginLoaded(id), isFalse);
      expect(await service.pluginSettings(id), {'Mode': 'fast'});
    });

    group('settings schema evolution', () {
      test('drops a removed setting and cleans it from storage', () async {
        const id = 'evolve-remove.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'AutoUpload': {'type': 'boolean'},
              'DrainHistory': {'type': 'boolean'},
            },
          ),
        );
        await service.savePluginSettings(id, {
          'AutoUpload': true,
          'DrainHistory': true,
        });
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'AutoUpload': true,
          'DrainHistory': true,
        });

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'AutoUpload': {'type': 'boolean'},
            },
          ).path,
        );

        expect(await service.pluginSettings(id), {'AutoUpload': true});
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'AutoUpload': true,
        });

        await service.savePluginSettings(id, {'AutoUpload': false});
        expect(await service.pluginSettings(id), {'AutoUpload': false});
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'AutoUpload': false,
        });
      });

      test('reload after a schema change passes only current settings to the '
          'plugin', () async {
        const id = 'evolve-load.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Mode': {'type': 'string'},
              'Legacy': {'type': 'string'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      host.storage({type: "write", key: "loads",
        data: JSON.stringify(settings)});
    }
  };
}
''',
          ),
        );
        await service.savePluginSettings(id, {'Mode': 'fast', 'Legacy': 'old'});
        await service.loadPlugin(id);
        expect(
          await waitForStorage(id, 'loads', '{"Mode":"fast","Legacy":"old"}'),
          '{"Mode":"fast","Legacy":"old"}',
        );

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Mode': {'type': 'string'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      host.storage({type: "write", key: "loads",
        data: JSON.stringify(settings)});
    }
  };
}
''',
          ).path,
        );

        expect(service.isPluginLoaded(id), isTrue);
        expect(
          await waitForStorage(id, 'loads', '{"Mode":"fast"}'),
          '{"Mode":"fast"}',
          reason: 'the reload after the update must not see the removed key',
        );
      });

      test('resets an obsolete enum value to a valid default', () async {
        const id = 'evolve-enum.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'values': ['Light', 'Medium', 'Dark'],
                'default': 'Medium',
              },
            },
          ),
        );
        await service.savePluginSettings(id, {'Roast': 'Medium'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'values': ['Light', 'Dark'],
                'default': 'Dark',
              },
            },
          ).path,
        );

        expect(await service.pluginSettings(id), {'Roast': 'Dark'});
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Roast': 'Dark',
        });
      });

      test('removes an enum value with no valid default', () async {
        const id = 'evolve-enum-null.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'values': ['Light', 'Medium'],
                'default': 'Medium',
              },
            },
          ),
        );
        await service.savePluginSettings(id, {'Roast': 'Light'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'values': ['Medium'],
                'default': 'Light',
              },
            },
          ).path,
        );

        expect(await service.pluginSettings(id), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('plugin.settings.$id'), isFalse);
      });

      test('converts an incompatible persisted type via the default', () async {
        const id = 'evolve-type.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Enabled': {'type': 'string'},
            },
          ),
        );
        await service.savePluginSettings(id, {'Enabled': 'yes'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Enabled': {'type': 'boolean', 'default': true},
            },
          ).path,
        );

        expect(await service.pluginSettings(id), {'Enabled': true});
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Enabled': true,
        });
      });

      test('drops a value incompatible with the new type', () async {
        const id = 'evolve-type-drop.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Level': {'type': 'string'},
            },
          ),
        );
        await service.savePluginSettings(id, {'Level': 'high'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Level': {'type': 'number'},
            },
          ).path,
        );

        expect(await service.pluginSettings(id), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('plugin.settings.$id'), isFalse);
      });

      test('still rejects unknown caller-provided keys', () async {
        const id = 'evolve-reject.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'AutoUpload': {'type': 'boolean'},
            },
          ),
        );

        await expectLater(
          service.savePluginSettings(id, {
            'AutoUpload': true,
            'DrainHistory': true,
          }),
          throwsA(isA<PluginSettingsValidationException>()),
        );
      });

      test('migrates a setting that became secure', () async {
        const id = 'evolve-secure.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Token': {'type': 'string'},
            },
          ),
        );
        await service.savePluginSettings(id, {'Token': 'secret'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Token': {'type': 'string', 'secure': true},
            },
          ).path,
        );

        expect(await service.pluginSettings(id), {
          'Token': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Token': 'secret'}),
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('plugin.settings.$id'), isNull);
      });

      test('never copies a former secret into ordinary storage', () async {
        const id = 'evolve-secure-drop.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Token': {'type': 'string', 'secure': true},
            },
          ),
        );
        await service.savePluginSettings(id, {'Token': 'secret'});

        await service.installPluginPackage(
          makePluginSource(
            id,
            settings: {
              'Token': {'type': 'string'},
            },
          ),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: true),
        );

        expect(await service.pluginSettings(id), isEmpty);
        expect(credentialStore.values, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('plugin.settings.$id'), isNull);
      });

      test('a manifest with no settings cleans persisted settings', () async {
        const id = 'evolve-empty.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Mode': {'type': 'string'},
            },
          ),
        );
        await service.savePluginSettings(id, {'Mode': 'fast'});
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Mode': 'fast',
        });

        await service.addPlugin(makePluginSource(id, settings: {}).path);

        expect(await service.pluginSettings(id), isEmpty);
        expect(prefs.containsKey('plugin.settings.$id'), isFalse);
      });

      test('a manifest with no settings loads the plugin with none', () async {
        const id = 'evolve-empty-load.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Mode': {'type': 'string'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      host.storage({type: "write", key: "loads",
        data: JSON.stringify(settings)});
    }
  };
}
''',
          ),
        );
        await service.savePluginSettings(id, {'Mode': 'fast'});
        await service.loadPlugin(id);
        expect(
          await waitForStorage(id, 'loads', '{"Mode":"fast"}'),
          '{"Mode":"fast"}',
        );

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {},
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      host.storage({type: "write", key: "loads",
        data: JSON.stringify(settings)});
    }
  };
}
''',
          ).path,
        );

        expect(service.isPluginLoaded(id), isTrue);
        expect(
          await waitForStorage(id, 'loads', '{}'),
          '{}',
          reason: 'the reload after the update must not see old settings',
        );
        expect(await service.pluginSettings(id), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('plugin.settings.$id'), isFalse);
      });

      test('a failed update restores the credential scope and secret', () async {
        const id = 'scope-rollback.reaplugin';
        Map<String, Object> settingsFor(String url) => {
          'ServerUrl': {'type': 'string', 'default': url},
          'Username': {'type': 'string'},
          'Password': {'type': 'string', 'secure': true},
        };
        await initializeService();
        await service.addPlugin(
          makePluginSource(
            id,
            credentialScope: 'ServerUrl',
            settings: settingsFor('https://server-a.example'),
            jsCode:
                'function createPlugin() { return { id: "$id", onLoad() {} }; }',
          ).path,
        );
        await service.savePluginSettings(id, {
          'Username': 'user',
          'Password': 'secret',
        });
        await service.loadPlugin(id);
        await expectLater(
          service.addPlugin(
            makePluginSource(
              id,
              credentialScope: 'ServerUrl',
              settings: settingsFor('https://server-b.example'),
              jsCode: 'function createPlugin() { throw new Error("boom"); }',
            ).path,
          ),
          throwsA(anything),
        );
        expect(service.isPluginLoaded(id), isTrue);
        expect(await service.pluginSettings(id), {
          'Username': 'user',
          'Password': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Password': 'secret'}),
        );
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString('plugin.settings.credential-scope.$id'),
          'https://server-a.example',
        );
      });

      test('a failed update restores the previous settings', () async {
        const id = 'evolve-rollback.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'AutoUpload': {'type': 'boolean'},
              'DrainHistory': {'type': 'boolean'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''',
          ),
        );
        await service.savePluginSettings(id, {
          'AutoUpload': true,
          'DrainHistory': true,
        });
        await service.loadPlugin(id);
        expect(service.isPluginLoaded(id), isTrue);

        await expectLater(
          service.addPlugin(
            makePluginSource(
              id,
              settings: {
                'AutoUpload': {'type': 'boolean'},
              },
              permissions: ['pluginStorage'],
              jsCode: 'function createPlugin() { throw new Error("boom"); }',
            ).path,
          ),
          throwsA(anything),
        );

        expect(service.isPluginLoaded(id), isTrue);
        expect(await service.pluginSettings(id), {
          'AutoUpload': true,
          'DrainHistory': true,
        });
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'AutoUpload': true,
          'DrainHistory': true,
        });
      });

      test(
        'a failed update restores settings reconciled away by the new schema',
        () async {
          const id = 'evolve-rollback-schema.reaplugin';
          await installSettingsPlugin(
            makePluginSource(
              id,
              settings: {
                'Level': {'type': 'string'},
                'Roast': {
                  'type': 'enum',
                  'values': ['Light', 'Medium'],
                  'default': 'Medium',
                },
              },
              permissions: ['pluginStorage'],
              jsCode:
                  '''
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''',
            ),
          );
          await service.savePluginSettings(id, {
            'Level': 'high',
            'Roast': 'Medium',
          });
          await service.loadPlugin(id);

          await expectLater(
            service.addPlugin(
              makePluginSource(
                id,
                settings: {
                  'Level': {'type': 'number'},
                  'Roast': {
                    'type': 'enum',
                    'values': ['Light'],
                    'default': 'Light',
                  },
                },
                permissions: ['pluginStorage'],
                jsCode: 'function createPlugin() { throw new Error("boom"); }',
              ).path,
            ),
            throwsA(anything),
          );

          expect(await service.pluginSettings(id), {
            'Level': 'high',
            'Roast': 'Medium',
          });
        },
      );

      test('a failed update restores a secure migration', () async {
        const id = 'evolve-rollback-secure.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Token': {'type': 'string'},
            },
            permissions: ['pluginStorage'],
            jsCode:
                '''
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''',
          ),
        );
        await service.savePluginSettings(id, {'Token': 'secret'});
        await service.loadPlugin(id);

        await expectLater(
          service.addPlugin(
            makePluginSource(
              id,
              settings: {
                'Token': {'type': 'string', 'secure': true},
              },
              permissions: ['pluginStorage'],
              jsCode: 'function createPlugin() { throw new Error("boom"); }',
            ).path,
          ),
          throwsA(anything),
        );

        expect(await service.pluginSettings(id), {'Token': 'secret'});
        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('plugin.settings.$id')!), {
          'Token': 'secret',
        });
        expect(credentialStore.values, isEmpty);
      });

      test('reconciles a secure value that changed type', () async {
        const id = 'evolve-secure-type.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Enabled': {'type': 'string'},
            },
          ),
        );
        await service.savePluginSettings(id, {'Enabled': 'yes'});

        await service.addPlugin(
          makePluginSource(
            id,
            settings: {
              'Enabled': {'type': 'boolean', 'secure': true},
            },
          ).path,
        );

        expect(await service.pluginSettings(id), {
          'Enabled': {'isSet': false},
        });
        expect(credentialStore.values, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('plugin.settings.$id'), isNull);
      });

      test('resets a secure enum value removed from values', () async {
        const id = 'evolve-secure-enum.reaplugin';
        await installSettingsPlugin(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'secure': true,
                'values': ['Light', 'Medium'],
                'default': 'Medium',
              },
            },
          ),
        );
        await service.savePluginSettings(id, {'Roast': 'Medium'});

        await service.installPluginPackage(
          makePluginSource(
            id,
            settings: {
              'Roast': {
                'type': 'enum',
                'secure': true,
                'values': ['Light', 'Dark'],
                'default': 'Dark',
              },
            },
          ),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: true),
        );

        expect(await service.pluginSettings(id), {
          'Roast': {'isSet': true},
        });
        expect(
          credentialStore.values.values.single,
          jsonEncode({'Roast': 'Dark'}),
        );
      });
    });

    const unsafeIds = [
      '',
      '.',
      '..',
      '../escape',
      'a/b',
      r'a\b',
      '/abs',
      r'\abs',
      'C:evil',
      r'\\server\share',
      'a?b',
      'trailing.',
      'trailing ',
    ];

    for (final id in unsafeIds) {
      test(
        'addPlugin rejects unsafe plugin id ${id.isEmpty ? '(empty)' : '"$id"'}',
        () async {
          await initializeService();
          final source = makePluginSource(id);

          await expectLater(
            service.addPlugin(source.path),
            throwsFormatException,
          );
          expect(
            service.availablePlugins.any((m) => m.id == id),
            isFalse,
            reason: 'unsafe id must not enter the registry',
          );
        },
      );
    }

    test('rejected installs never create or delete directories outside plugins root', () async {
      await initializeService();
      final pluginsDir = Directory('${tempDir.path}/plugins');

      final escapeDir = Directory('${tempDir.path}/escape');
      if (escapeDir.existsSync()) escapeDir.deleteSync(recursive: true);
      await expectLater(
        service.addPlugin(makePluginSource('../escape').path),
        throwsFormatException,
      );
      expect(escapeDir.existsSync(), isFalse);

      final nested = Directory('${pluginsDir.path}/a/b');
      await expectLater(
        service.addPlugin(makePluginSource('a/b').path),
        throwsFormatException,
      );
      expect(nested.existsSync(), isFalse);

      final absDir = Directory('${pluginsDir.path}/abs');
      if (absDir.existsSync()) absDir.deleteSync(recursive: true);
      await expectLater(
        service.addPlugin(makePluginSource('/abs').path),
        throwsFormatException,
      );
      expect(absDir.existsSync(), isFalse);

      final winSep = Directory('${pluginsDir.path}/a\\b');
      await expectLater(
        service.addPlugin(makePluginSource(r'a\b').path),
        throwsFormatException,
      );
      expect(winSep.existsSync(), isFalse);
    });

    test(
      'removePlugin rejects an unsafe id before touching the filesystem',
      () async {
        await initializeService();
        await expectLater(
          service.removePlugin('../escape'),
          throwsFormatException,
        );
        expect(
          Directory('${tempDir.path}/escape').existsSync(),
          isFalse,
          reason: 'removePlugin must not resolve an unsafe id into a path',
        );
      },
    );

    test('getPluginDirectory rejects an unsafe id', () async {
      await initializeService();
      expect(
        () => service.getPluginDirectory('../escape'),
        throwsFormatException,
      );
    });

    test('an unsafe manifest cannot enter the registry via scan', () async {
      final evilDir = Directory('${tempDir.path}/plugins/evil-dir')
        ..createSync(recursive: true);
      File('${evilDir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': '../escape',
          'author': 'Test',
          'name': 'Evil',
          'description': 'Test plugin',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': <String>[],
          'settings': <String, Object>{},
          'api': <Object>[],
        }),
      );
      File('${evilDir.path}/plugin.js')
          .writeAsStringSync('function createPlugin() {}');

      final freshKvStore = FakeKvStore();
      final fresh = PluginLoaderService(kvStore: freshKvStore);
      await fresh.initialize();

      expect(fresh.getPluginManifest('../escape'), isNull);
      expect(
        fresh.availablePlugins.any((m) => m.id == '../escape'),
        isFalse,
        reason: 'an unsafe manifest id must not enter the registry',
      );
      await fresh.dispose();
      await freshKvStore.dispose();
    });
  });
}
