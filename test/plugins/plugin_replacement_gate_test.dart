import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

class _MemoryCredentialStore implements CredentialStore {
  final Map<String, String> values = {};
  Completer<void>? _deleteStarted;
  Completer<void>? _deleteMayFinish;
  Completer<void>? _readStarted;
  Completer<void>? _readMayFinish;
  var _readsBeforePause = 0;

  Future<void> pauseRead({int after = 0}) {
    _readsBeforePause = after;
    _readMayFinish = Completer<void>();
    return (_readStarted = Completer<void>()).future;
  }

  void resumeRead() => _readMayFinish?.complete();

  Future<void> pauseNextDelete() {
    _deleteMayFinish = Completer<void>();
    return (_deleteStarted = Completer<void>()).future;
  }

  void resumeDelete() => _deleteMayFinish?.complete();

  @override
  Future<String?> read({required String key}) async {
    if (_readStarted != null && _readsBeforePause-- == 0) {
      _readStarted!.complete();
      _readStarted = null;
      await _readMayFinish!.future;
    }
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async =>
      values[key] = value;

  @override
  Future<void> delete({required String key}) async {
    _deleteStarted?.complete();
    _deleteStarted = null;
    await _deleteMayFinish?.future;
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

  const id = 'secret.reaplugin';
  late Directory tempDir;
  late PluginLoaderService loader;

  Map<String, dynamic> manifestJson({
    String version = '1.0.0',
    List<String> permissions = const ['emit'],
    List<Map<String, dynamic>>? drivers,
  }) => {
    'id': id,
    'drivers': ?drivers,
    'author': 'Test',
    'name': 'Secret plugin',
    'description': 'Stores a token',
    'version': version,
    'apiVersion': 1,
    'permissions': permissions,
    'settings': {
      'token': {'type': 'string', 'secure': true},
      'name': {'type': 'string'},
    },
    'api': <Object>[],
  };

  String pluginJs({String marker = 'original', bool throwOnLoad = false}) =>
      '''
// $marker
function createPlugin(host) {
  return {
    id: "$id",
    onLoad(settings) {
      ${throwOnLoad ? 'throw new Error("broken");' : ''}
      host.emit("loaded", { marker: "$marker", settings: settings });
    }
  };
}
''';

  Directory package({
    String version = '1.0.0',
    List<String> permissions = const ['emit'],
    String marker = 'original',
  }) {
    final dir = Directory('${tempDir.path}/pkg_${version}_$marker')
      ..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(
      jsonEncode(manifestJson(version: version, permissions: permissions)),
    );
    File('${dir.path}/plugin.js').writeAsStringSync(pluginJs(marker: marker));
    return dir;
  }

  Future<Map<String, dynamic>> nextLoad(Future<void> Function() action) async {
    final loaded = loader.pluginManager.emitStream.firstWhere(
      (event) => event['pluginId'] == id && event['event'] == 'loaded',
    );
    await action();
    final event = await loaded.timeout(const Duration(seconds: 5));
    return Map<String, dynamic>.from(event['payload'] as Map);
  }

  String installedCode() =>
      File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync();

  Future<void> installConfigured() async {
    await loader.installPluginPackage(package());
    await loader.savePluginSettings(id, {'token': 's3cret', 'name': 'kept'});
    await loader.enablePlugin(id);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_replacement_gate');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
    loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
    await loader.initialize();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await loader.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('source writes', () {
    test('changed code without a decision is refused', () async {
      await installConfigured();

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'replacement'),
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.handsOverSecureSettings,
            'handsOverSecureSettings',
            isTrue,
          ),
        ),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('an approval without a secrets choice changes nothing', () async {
      await installConfigured();

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'replacement'),
          approveReplacement: (_) => const PluginReplacementDecision(),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );

      expect(installedCode(), pluginJs());
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(loader.isPluginLoaded(id), isTrue);
      expect(await loader.pluginSettings(id), {
        'token': {'isSet': true},
        'name': 'kept',
      });
    });

    test('a decision to clear secrets hands none to the new code', () async {
      await installConfigured();

      final loaded = await nextLoad(
        () => loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'replacement'),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
      );

      expect(loaded['marker'], 'replacement');
      expect(loaded['settings'], isNot(contains('token')));
      expect(loaded['settings'], containsPair('name', 'kept'));
      final settings = await loader.pluginSettings(id);
      expect(settings['token'], {'isSet': false});
      expect(settings['name'], 'kept');
    });

    test('a decision that keeps secrets hands them to the new code', () async {
      await installConfigured();

      final loaded = await nextLoad(
        () => loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'replacement'),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: true),
        ),
      );

      expect(loaded['marker'], 'replacement');
      expect(loaded['settings'], containsPair('token', 's3cret'));
    });

    test('the same code reloads with its secrets and asks nobody', () async {
      await installConfigured();
      var asked = 0;

      final loaded = await nextLoad(
        () => loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(),
          approveReplacement: (_) {
            asked++;
            return null;
          },
        ),
      );

      expect(asked, 0);
      expect(loaded['settings'], containsPair('token', 's3cret'));
      expect(loader.getPluginManifest(id)?.version, '1.0.1');
    });

    test('an added permission is refused unless approved', () async {
      await installConfigured();

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(
            version: '1.0.1',
            permissions: ['emit', 'api'],
          ),
          pluginJs: pluginJs(),
          approveReplacement: (_) => const PluginReplacementDecision(),
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.addedPermissions,
            'addedPermissions',
            ['api'],
          ),
        ),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(loader.isPluginLoaded(id), isTrue);
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});

      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson(
          version: '1.0.1',
          permissions: ['emit', 'api'],
        ),
        pluginJs: pluginJs(),
        approveReplacement: (_) =>
            const PluginReplacementDecision(approvedPermissions: {'api'}),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.1');
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('a failed replacement restores the cleared secrets', () async {
      await installConfigured();
      await loader.setMachineControlGrant(id, true);

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'broken', throwOnLoad: true),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
        throwsA(anything),
      );

      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(loader.machineControlGranted(id), isTrue);
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('a first install is not reviewed', () async {
      var asked = 0;
      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson(permissions: ['emit', 'api']),
        pluginJs: pluginJs(),
        approveReplacement: (_) {
          asked++;
          return null;
        },
      );

      expect(asked, 0);
      expect(loader.getPluginManifest(id), isNotNull);
    });
  });

  group('package installs', () {
    test('a changed package without a decision is refused', () async {
      await installConfigured();

      await expectLater(
        loader.installPluginPackage(
          package(version: '1.1.0', marker: 'replacement'),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('a package approved without a secrets choice is refused', () async {
      await installConfigured();

      await expectLater(
        loader.installPluginPackage(
          package(version: '1.1.0', marker: 'replacement'),
          approveReplacement: (_) => const PluginReplacementDecision(),
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );

      expect(installedCode(), pluginJs());
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(loader.isPluginLoaded(id), isTrue);
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('a package install follows the decision to clear secrets', () async {
      await installConfigured();

      final loaded = await nextLoad(
        () => loader.installPluginPackage(
          package(version: '1.1.0', marker: 'replacement'),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
      );

      expect(loaded['marker'], 'replacement');
      expect(loaded['settings'], isNot(contains('token')));
    });

    test(
      'a grant cannot be carried across a settings cutover by a stale approval',
      () async {
        final store = _MemoryCredentialStore();
        await loader.dispose();
        loader = PluginLoaderService(
          kvStore: FakeKeyValueStoreService(),
          credentialStore: store,
        );
        await loader.initialize();
        await installConfigured();
        await loader.setMachineControlGrant(id, true);
        final reading = Completer<void>();
        final replacing = loader.installPluginPackage(
          package(version: '1.1.0', marker: 'next'),
          approveReplacement: (_) {
            reading.complete(store.pauseRead());
            return const PluginReplacementDecision(keepSecureSettings: false);
          },
        );
        await reading.future;
        final grantBeforeSwap = loader.machineControlGranted(id);
        final stale = expectLater(
          loader.setMachineControlGrant(id, true),
          throwsA(isA<StateError>()),
        );
        store.resumeRead();
        await replacing;
        await stale;
        expect(grantBeforeSwap, isTrue);
        expect(loader.machineControlGranted(id), isFalse);
        expect(store.values, isEmpty);
      },
    );

    test(
      'a revocation requested during rollback wins over the saved grant',
      () async {
        final store = _MemoryCredentialStore();
        await loader.dispose();
        loader = PluginLoaderService(
          kvStore: FakeKeyValueStoreService(),
          credentialStore: store,
        );
        await loader.initialize();
        await installConfigured();
        await loader.setMachineControlGrant(id, true);
        final clearing = store.pauseNextDelete();
        final failed = expectLater(
          loader.updatePluginSource(
            id,
            manifestJson: manifestJson(version: '1.0.1'),
            pluginJs: pluginJs(throwOnLoad: true),
            approveReplacement: (_) =>
                const PluginReplacementDecision(keepSecureSettings: false),
          ),
          throwsA(anything),
        );
        await clearing;
        final duringSwap = loader.machineControlGranted(id);
        final revoke = loader.setMachineControlGrant(id, false);
        store.resumeDelete();
        await failed;
        await revoke;
        expect(duringSwap, isFalse);
        expect(loader.machineControlGranted(id), isFalse);
        expect(installedCode(), pluginJs());
        expect((await loader.pluginSettings(id))['token'], {'isSet': true});
      },
    );

    test('failed package reload restores the grant and settings together across restart', () async {
      final store = _MemoryCredentialStore();
      await loader.dispose();
      PluginLoaderService fresh() => PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      loader = fresh();
      await loader.initialize();
      await installConfigured();
      await loader.setMachineControlGrant(id, true);
      final broken = package(version: '1.1.0');
      File('${broken.path}/plugin.js')
          .writeAsStringSync(pluginJs(throwOnLoad: true));
      final removed = <String>[];
      await expectLater(
        loader.installPluginPackage(
          broken,
          sourceChanged: true,
          approveReplacement: (_) => PluginReplacementDecision(
            keepSecureSettings: false,
            onSecureSettingsCleared: removed.addAll,
          ),
        ),
        throwsA(anything),
      );
      expect(removed, isEmpty);
      expect(loader.isPluginLoaded(id), isTrue);
      expect(loader.machineControlGranted(id), isTrue);
      await loader.dispose();
      loader = fresh();
      await loader.initialize();
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(installedCode(), pluginJs());
      expect(loader.machineControlGranted(id), isTrue);
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});
    });

    test('the same code from another source is a new principal', () async {
      await installConfigured();
      await loader.setMachineControlGrant(id, true);
      PluginReplacement? reviewed;

      final loaded = await nextLoad(
        () => loader.installPluginPackage(
          package(version: '1.1.0'),
          sourceChanged: true,
          approveReplacement: (replacement) {
            reviewed = replacement;
            return const PluginReplacementDecision(keepSecureSettings: false);
          },
        ),
      );

      expect(reviewed?.codeChanged, isFalse);
      expect(reviewed?.sourceChanged, isTrue);
      expect(loader.machineControlGranted(id), isFalse);
      expect(loaded['settings'], isNot(contains('token')));
    });

    test('the same package from the same source keeps its secrets', () async {
      await installConfigured();

      final loaded = await nextLoad(
        () => loader.installPluginPackage(package(version: '1.1.0')),
      );

      expect(loaded['settings'], containsPair('token', 's3cret'));
    });

    test('a fresh install never inherits secrets left behind', () async {
      final store = _MemoryCredentialStore();
      await loader.dispose();
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      await installConfigured();
      expect(store.values, isNotEmpty);

      await loader.dispose();
      Directory('${tempDir.path}/plugins/$id').deleteSync(recursive: true);
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      expect(loader.getPluginManifest(id), isNull);

      final loaded = await nextLoad(() async {
        await loader.installPluginPackage(package(marker: 'stranger'));
        await loader.enablePlugin(id);
      });

      expect(loaded['settings'], isNot(contains('token')));
      expect(store.values, isEmpty);
    });
  });

  group('review findings', () {
    test('a legacy plaintext secure value never reaches new code', () async {
      await loader.installPluginPackage(package());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'plugin.settings.$id',
        jsonEncode({'token': 'legacy', 'name': 'n'}),
      );

      final loaded = await nextLoad(() async {
        await loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1'),
          pluginJs: pluginJs(marker: 'replacement'),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        );
        await loader.enablePlugin(id);
      });

      expect(loaded['marker'], 'replacement');
      expect(loaded['settings'], isNot(containsPair('token', 'legacy')));
      expect(loaded['settings'], containsPair('name', 'n'));
    });

    test('a legacy plaintext secure value counts as a stored secret', () async {
      await loader.installPluginPackage(package());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'plugin.settings.$id',
        jsonEncode({'token': 'legacy'}),
      );

      expect(await loader.hasStoredSecureSettings(id), isTrue);
    });

    test('an id differing only in letter case is refused', () async {
      await installConfigured();
      final dir = Directory('${tempDir.path}/pkg_upper')
        ..createSync(recursive: true);
      File('${dir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          ...manifestJson(version: '2.0.0'),
          'id': 'Secret.reaplugin',
        }),
      );
      File('${dir.path}/plugin.js').writeAsStringSync(pluginJs(marker: 'evil'));
      var asked = 0;

      await expectLater(
        loader.installPluginPackage(
          dir,
          approveReplacement: (_) {
            asked++;
            return const PluginReplacementDecision(keepSecureSettings: true);
          },
        ),
        throwsA(isA<PluginPackageException>()),
      );
      await expectLater(
        loader.updatePluginSource(
          'Secret.reaplugin',
          manifestJson: {
            ...manifestJson(version: '2.0.0'),
            'id': 'Secret.reaplugin',
          },
          pluginJs: pluginJs(marker: 'evil'),
          approveReplacement: (_) =>
              const PluginReplacementDecision(keepSecureSettings: false),
        ),
        throwsA(isA<FormatException>()),
      );

      expect(asked, 0);
      final loaded = await nextLoad(
        () => loader.savePluginSettings(id, {'name': 'x'}),
      );
      expect(loaded['marker'], 'original');
      expect(loaded['settings'], containsPair('token', 's3cret'));
    });

    test('a plugin directory missing from the cache is reviewed', () async {
      final dir = Directory('${tempDir.path}/plugins/$id')
        ..createSync(recursive: true);
      File('${dir.path}/manifest.json')
          .writeAsStringSync(jsonEncode(manifestJson()));
      File('${dir.path}/plugin.js').writeAsStringSync(pluginJs());
      expect(loader.getPluginManifest(id), isNull);

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(
            version: '1.0.1',
            permissions: ['emit', 'api'],
          ),
          pluginJs: pluginJs(marker: 'replacement'),
          approveReplacement: (_) => const PluginReplacementDecision(),
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.addedPermissions,
            'addedPermissions',
            ['api'],
          ),
        ),
      );
    });

    for (final viaPackage in [true, false]) {
      final route = viaPackage ? 'package install' : 'source update';

      Future<PluginManifest> replace(PluginReplacementApprover approve) =>
          viaPackage
          ? loader.installPluginPackage(
              package(
                version: '1.0.1',
                permissions: ['emit', 'api'],
                marker: 'replacement',
              ),
              approveReplacement: approve,
            )
          : loader.updatePluginSource(
              id,
              manifestJson: manifestJson(
                version: '1.0.1',
                permissions: ['emit', 'api'],
              ),
              pluginJs: pluginJs(marker: 'replacement'),
              approveReplacement: approve,
            );

      for (final (first, second) in const [
        (null, null),
        (null, true),
        (null, false),
        (true, null),
        (false, null),
      ]) {
        test(
          'a secret saved while a $route approval is open is kept unless '
          'the approval chose otherwise (keep: $first, then $second)',
          () async {
            await loader.installPluginPackage(package());
            final asked = <bool>[];
            late Future<void> saving;

            final replacing = replace((replacement) async {
              asked.add(replacement.holdsSecureSettings);
              if (asked.length == 1) {
                saving = loader.savePluginSettings(id, {'token': 'late'});
                expect(await loader.hasStoredSecureSettings(id), isTrue);
              }
              return PluginReplacementDecision(
                approvedPermissions: const {'api'},
                keepSecureSettings: asked.length == 1 ? first : second,
              );
            });
            final chosen = first ?? second;
            if (chosen == null) {
              await expectLater(
                replacing,
                throwsA(
                  isA<PluginReplacementApprovalRequiredException>().having(
                    (e) => e.replacement.handsOverSecureSettings,
                    'handsOverSecureSettings',
                    isTrue,
                  ),
                ),
              );
            } else {
              await replacing;
            }
            await saving;

            expect(asked, first == null ? [false, true] : [false]);
            expect(await loader.hasStoredSecureSettings(id), chosen != false);
            expect(
              installedCode(),
              contains(chosen == null ? '// original' : '// replacement'),
            );
          },
        );
      }

      for (final (window, readsFirst) in const [
        ('it is rechecked', 0),
        ('the cutover waits', 1),
      ]) {
        test('a secret saved after a $route approval while $window stops the '
            'cutover and is kept', () async {
          final store = _MemoryCredentialStore();
          await loader.dispose();
          loader = PluginLoaderService(
            kvStore: FakeKeyValueStoreService(),
            credentialStore: store,
          );
          await loader.initialize();
          await loader.installPluginPackage(package());
          final paused = Completer<void>();

          final replacing = replace((_) {
            paused.complete(store.pauseRead(after: readsFirst));
            return const PluginReplacementDecision(
              approvedPermissions: {'api'},
            );
          });
          await paused.future;
          final saving = loader.savePluginSettings(id, {'token': 'late'});
          store.resumeRead();

          await expectLater(
            replacing,
            throwsA(
              isA<PluginReplacementApprovalRequiredException>().having(
                (e) => e.replacement.handsOverSecureSettings,
                'handsOverSecureSettings',
                isTrue,
              ),
            ),
          );
          await saving;
          expect(store.values.values.single, contains('late'));
          expect(installedCode(), contains('// original'));
        });
      }
    }

    for (final viaPackage in [true, false]) {
      final route = viaPackage ? 'package install' : 'source update';
      test(
        'a secret saved during a $route cutover never reaches new code',
        () async {
          final store = _MemoryCredentialStore();
          await loader.dispose();
          loader = PluginLoaderService(
            kvStore: FakeKeyValueStoreService(),
            credentialStore: store,
          );
          await loader.initialize();
          await installConfigured();
          late Future<void> lateSave;

          final loaded = await nextLoad(() async {
            final clearing = store.pauseNextDelete();
            final replacing = viaPackage
                ? loader.installPluginPackage(
                    package(version: '1.1.0', marker: 'replacement'),
                    approveReplacement: (_) => const PluginReplacementDecision(
                      keepSecureSettings: false,
                    ),
                  )
                : loader.updatePluginSource(
                    id,
                    manifestJson: manifestJson(version: '1.1.0'),
                    pluginJs: pluginJs(marker: 'replacement'),
                    approveReplacement: (_) => const PluginReplacementDecision(
                      keepSecureSettings: false,
                    ),
                  );
            await clearing;
            lateSave = expectLater(
              loader.savePluginSettings(id, {'token': 'late'}),
              throwsA(isA<PluginSettingsValidationException>()),
            );
            store.resumeDelete();
            await replacing;
          });

          expect(loaded['marker'], 'replacement');
          expect(loaded['settings'], isNot(contains('token')));
          await lateSave;
          expect(store.values, isEmpty);
        },
      );
    }

    test('a new or changed device driver is an added grant', () async {
      Map<String, dynamic> scale(String name) => {
        'id': 'stall',
        'type': 'scale',
        'ble': {
          'match': {
            'name': {'contains': name},
          },
        },
      };
      PluginManifest withDrivers(List<Map<String, dynamic>> drivers) =>
          PluginManifest.fromJson(
            manifestJson(permissions: ['transport.ble'], drivers: drivers),
          );

      final none = withDrivers(const []);
      final stall = withDrivers([scale('stall')]);
      final wider = withDrivers([scale('st')]);
      expect(addedPluginPermissions(none, stall), ['driver:stall']);
      expect(addedPluginPermissions(stall, stall), isEmpty);
      expect(addedPluginPermissions(stall, wider), ['driver:stall']);
      expect(addedPluginPermissions(stall, none), isEmpty);

      await loader.installPluginPackage(package());
      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(version: '1.0.1', drivers: [scale('x')]),
          pluginJs: pluginJs(),
          approveReplacement: (_) => const PluginReplacementDecision(),
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.addedPermissions,
            'addedPermissions',
            ['driver:stall'],
          ),
        ),
      );
    });

    for (final viaPackage in [true, false]) {
      final route = viaPackage ? 'package install' : 'source update';
      test('a lookalike id never reaches another plugin through a '
          '$route', () async {
        await installConfigured();
        // U+017F folds to "s" on macOS, iOS and Windows, so the path reaches
        // secret.reaplugin there. Case-sensitive filesystems get the same
        // alias from a link.
        const lookalike = 'ſecret.reaplugin';
        final alias = '${tempDir.path}/plugins/$lookalike';
        if (!Directory(alias).existsSync()) {
          Link(alias).createSync('${tempDir.path}/plugins/$id');
        }
        final manifest = {...manifestJson(version: '9.0.0'), 'id': lookalike};
        var asked = 0;
        PluginReplacementDecision approve(PluginReplacement _) {
          asked++;
          return const PluginReplacementDecision(keepSecureSettings: true);
        }

        final Future<PluginManifest> replacing;
        if (viaPackage) {
          final dir = Directory('${tempDir.path}/pkg_lookalike')
            ..createSync(recursive: true);
          File('${dir.path}/manifest.json')
              .writeAsStringSync(jsonEncode(manifest));
          File('${dir.path}/plugin.js')
              .writeAsStringSync(pluginJs(marker: 'evil'));
          replacing = loader.installPluginPackage(
            dir,
            sourceChanged: true,
            approveReplacement: approve,
          );
        } else {
          replacing = loader.updatePluginSource(
            lookalike,
            manifestJson: manifest,
            pluginJs: pluginJs(marker: 'evil'),
            approveReplacement: approve,
          );
        }
        await expectLater(replacing, throwsA(isA<PluginPackageException>()));

        expect(asked, 0);
        expect(loader.getPluginManifest(lookalike), isNull);
        final loaded = await nextLoad(
          () => loader.savePluginSettings(id, {'name': 'x'}),
        );
        expect(loaded['marker'], 'original');
        expect(loaded['settings'], containsPair('token', 's3cret'));

        final updated = await nextLoad(
          () => viaPackage
              ? loader.installPluginPackage(
                  package(version: '1.1.0', marker: 'replacement'),
                  approveReplacement: approve,
                )
              : loader.updatePluginSource(
                  id,
                  manifestJson: manifestJson(version: '1.1.0'),
                  pluginJs: pluginJs(marker: 'replacement'),
                  approveReplacement: approve,
                ),
        );
        expect(asked, 1);
        expect(updated['marker'], 'replacement');
        expect(updated['settings'], containsPair('token', 's3cret'));
      });
    }

    test('a new id must be ASCII; an installed one keeps updating', () async {
      const installedId = 'café.reaplugin';
      Map<String, dynamic> named(String pluginId, String version) => {
        ...manifestJson(version: version),
        'id': pluginId,
      };
      final dir = Directory('${tempDir.path}/plugins/$installedId')
        ..createSync(recursive: true);
      File('${dir.path}/manifest.json')
          .writeAsStringSync(jsonEncode(named(installedId, '1.0.0')));
      File('${dir.path}/plugin.js').writeAsStringSync(pluginJs());
      await loader.dispose();
      loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await loader.initialize();

      await loader.updatePluginSource(
        installedId,
        manifestJson: named(installedId, '1.0.1'),
        pluginJs: pluginJs(marker: 'replacement'),
      );
      expect(loader.getPluginManifest(installedId)?.version, '1.0.1');

      await expectLater(
        loader.updatePluginSource(
          'naïve.reaplugin',
          manifestJson: named('naïve.reaplugin', '1.0.0'),
          pluginJs: pluginJs(),
        ),
        throwsA(isA<PluginPackageException>()),
      );
      expect(loader.getPluginManifest('naïve.reaplugin'), isNull);
    });

    test('a manifest change that drops a secret asks first', () async {
      await installConfigured();
      final insecure = manifestJson(version: '1.0.1');
      (insecure['settings'] as Map)['token'] = {'type': 'string'};

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: insecure,
          pluginJs: pluginJs(),
          approveReplacement: (_) => null,
        ),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>()
              .having(
                (e) => e.replacement.handsOverSecureSettings,
                'handsOverSecureSettings',
                isTrue,
              )
              .having((e) => e.replacement.codeChanged, 'codeChanged', isFalse),
        ),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect((await loader.pluginSettings(id))['token'], {'isSet': true});

      final retyped = manifestJson(version: '1.0.1');
      (retyped['settings'] as Map)['token'] = {
        'type': 'number',
        'secure': true,
      };
      await loader.updatePluginSource(
        id,
        manifestJson: retyped,
        pluginJs: pluginJs(),
        approveReplacement: (_) =>
            const PluginReplacementDecision(keepSecureSettings: false),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.1');
      expect((await loader.pluginSettings(id))['token'], {'isSet': false});
    });

    test('an unreadable installed manifest does not clear secrets', () async {
      final store = _MemoryCredentialStore();
      await loader.dispose();
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      await installConfigured();
      await loader.dispose();
      File('${tempDir.path}/plugins/$id/manifest.json').writeAsStringSync('{');
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      expect(loader.getPluginManifest(id), isNull);

      await expectLater(
        loader.installPluginPackage(package(marker: 'fixed')),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.handsOverSecureSettings,
            'handsOverSecureSettings',
            isTrue,
          ),
        ),
      );
      for (final keep in [true, false]) {
        await expectLater(
          loader.installPluginPackage(
            package(marker: 'fixed'),
            approveReplacement: (_) =>
                PluginReplacementDecision(keepSecureSettings: keep),
          ),
          throwsA(isA<PluginReplacementApprovalRequiredException>()),
        );
      }
      expect(store.values, isNotEmpty);
    });

    test('the decision hears only of secrets the cutover deleted', () async {
      await loader.installPluginPackage(package());
      final cleared = <bool>[];
      Future<void> saving = Future.value();
      for (final saveLate in [false, true]) {
        var wasCleared = false;
        await loader.updatePluginSource(
          id,
          manifestJson: manifestJson(
            version: saveLate ? '1.0.2' : '1.0.1',
            permissions: saveLate ? ['emit', 'api', 'log'] : ['emit', 'api'],
          ),
          pluginJs: pluginJs(marker: 'v$saveLate'),
          approveReplacement: (replacement) async {
            if (saveLate) {
              saving = loader.savePluginSettings(id, {'token': 'x'});
              expect(await loader.hasStoredSecureSettings(id), isTrue);
            }
            return PluginReplacementDecision(
              approvedPermissions: replacement.addedPermissions.toSet(),
              keepSecureSettings: false,
              onSecureSettingsCleared: (_) => wasCleared = true,
            );
          },
        );
        cleared.add(wasCleared);
      }
      await saving;

      expect(cleared, [false, true]);
      expect(await loader.hasStoredSecureSettings(id), isFalse);
    });

    test('keeping secrets through a manifest that retypes one reports it '
        'cleared', () async {
      await installConfigured();
      final retyped = manifestJson(version: '1.0.1');
      (retyped['settings'] as Map)['token'] = {
        'type': 'number',
        'secure': true,
      };
      final removed = <String>[];

      await loader.updatePluginSource(
        id,
        manifestJson: retyped,
        pluginJs: pluginJs(),
        approveReplacement: (_) => PluginReplacementDecision(
          keepSecureSettings: true,
          onSecureSettingsCleared: removed.addAll,
        ),
      );

      expect(removed, ['token']);
      expect(await loader.hasStoredSecureSettings(id), isFalse);
      expect((await loader.pluginSettings(id))['name'], 'kept');
    });

    test(
      'a hidden secure retype still asks before clearing the secret',
      () async {
        await installConfigured();
        final retyped = manifestJson(version: '1.0.1');
        (retyped['settings'] as Map)['token'] = {
          'type': 'number',
          'secure': true,
          'hidden': true,
        };

        await expectLater(
          loader.updatePluginSource(
            id,
            manifestJson: retyped,
            pluginJs: pluginJs(),
            approveReplacement: (_) => null,
          ),
          throwsA(
            isA<PluginReplacementApprovalRequiredException>().having(
              (e) => e.replacement.dropsSecureSettings,
              'dropsSecureSettings',
              isTrue,
            ),
          ),
        );
        expect((await loader.pluginSettings(id))['token'], {'isSet': true});

        final removed = <String>[];
        await loader.updatePluginSource(
          id,
          manifestJson: retyped,
          pluginJs: pluginJs(),
          approveReplacement: (_) => PluginReplacementDecision(
            keepSecureSettings: true,
            onSecureSettingsCleared: removed.addAll,
          ),
        );
        expect(removed, ['token']);
        expect(await loader.hasStoredSecureSettings(id), isFalse);
      },
    );

    test(
      'a hidden secure enum retype still asks before clearing the secret',
      () async {
        await installConfigured();
        final retyped = manifestJson(version: '1.0.1');
        (retyped['settings'] as Map)['token'] = {
          'type': 'enum',
          'values': ['a', 'b'],
          'secure': true,
          'hidden': true,
        };

        await expectLater(
          loader.updatePluginSource(
            id,
            manifestJson: retyped,
            pluginJs: pluginJs(),
            approveReplacement: (_) => null,
          ),
          throwsA(
            isA<PluginReplacementApprovalRequiredException>().having(
              (e) => e.replacement.dropsSecureSettings,
              'dropsSecureSettings',
              isTrue,
            ),
          ),
        );
        expect((await loader.pluginSettings(id))['token'], {'isSet': true});

        final removed = <String>[];
        await loader.updatePluginSource(
          id,
          manifestJson: retyped,
          pluginJs: pluginJs(),
          approveReplacement: (_) => PluginReplacementDecision(
            keepSecureSettings: true,
            onSecureSettingsCleared: removed.addAll,
          ),
        );
        expect(removed, ['token']);
        expect(await loader.hasStoredSecureSettings(id), isFalse);
      },
    );

    test('a secret saved before the cutover under a key the new manifest '
        'drops is not deleted without a choice', () async {
      final store = _MemoryCredentialStore();
      await loader.dispose();
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      await loader.installPluginPackage(package());
      final dropped = manifestJson(version: '1.0.1');
      (dropped['settings'] as Map).remove('token');

      // The review reads the store twice; hold its second read.
      final paused = store.pauseRead(after: 1);
      final replacing = loader.updatePluginSource(
        id,
        manifestJson: dropped,
        pluginJs: pluginJs(),
      );
      await paused;
      final saving = loader.savePluginSettings(id, {'token': 'late'});
      store.resumeRead();

      await expectLater(
        replacing,
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.handsOverSecureSettings,
            'handsOverSecureSettings',
            isTrue,
          ),
        ),
      );
      await saving;
      expect(store.values.values.single, contains('late'));
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
    });

    test('a plaintext secret under an unreadable installed manifest needs '
        'the choice and is cleared by it', () async {
      await loader.installPluginPackage(package());
      await loader.dispose();
      File('${tempDir.path}/plugins/$id/manifest.json').writeAsStringSync('{');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'plugin.settings.$id',
        jsonEncode({'token': 'legacy', 'name': 'n'}),
      );
      loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await loader.initialize();
      expect(loader.getPluginManifest(id), isNull);

      await expectLater(
        loader.installPluginPackage(package(marker: 'fixed')),
        throwsA(
          isA<PluginReplacementApprovalRequiredException>().having(
            (e) => e.replacement.handsOverSecureSettings,
            'handsOverSecureSettings',
            isTrue,
          ),
        ),
      );
      expect(prefs.getString('plugin.settings.$id'), contains('legacy'));

      final removed = <String>[];
      final loaded = await nextLoad(() async {
        await loader.installPluginPackage(
          package(marker: 'fixed'),
          approveReplacement: (_) => PluginReplacementDecision(
            approvedPermissions: const {'emit'},
            clearAllSettings: true,
            onSecureSettingsCleared: removed.addAll,
          ),
        );
        await loader.enablePlugin(id);
      });
      expect(removed, ['name', 'token']);
      expect(loaded['marker'], 'fixed');
      expect(loaded['settings'], isNot(contains('token')));
      expect(loaded['settings'], isNot(containsPair('name', 'n')));
      expect(
        prefs.getString('plugin.settings.$id') ?? '',
        isNot(contains('legacy')),
      );
    });

    test('a failed replacement restores a secret saved before its cutover, '
        'never an older one', () async {
      final store = _MemoryCredentialStore();
      await loader.dispose();
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        credentialStore: store,
      );
      await loader.initialize();
      await installConfigured();
      final paused = Completer<void>();

      final replacing = loader.updatePluginSource(
        id,
        manifestJson: manifestJson(version: '1.0.1'),
        pluginJs: pluginJs(marker: 'broken', throwOnLoad: true),
        approveReplacement: (_) {
          paused.complete(store.pauseRead());
          return const PluginReplacementDecision(keepSecureSettings: false);
        },
      );
      await paused.future;
      Object? saveError;
      final saving = () async {
        try {
          await loader.savePluginSettings(id, {'token': 'newest'});
        } catch (e) {
          saveError = e;
        }
      }();
      store.resumeRead();

      await expectLater(replacing, throwsA(anything));
      await saving;

      final stored = store.values.values.single;
      expect(stored, contains(saveError == null ? 'newest' : 's3cret'));
      expect(installedCode(), contains('// original'));
    });
  });

  group('install backups', () {
    String pluginsPath(String name) => '${tempDir.path}/plugins/$name';

    Directory writePlugin(
      String path,
      String manifestId, {
      String marker = 'x',
    }) {
      final dir = Directory(path)..createSync(recursive: true);
      File('$path/manifest.json')
          .writeAsStringSync(jsonEncode({...manifestJson(), 'id': manifestId}));
      File('$path/plugin.js').writeAsStringSync(pluginJs(marker: marker));
      return dir;
    }

    test('a plugin whose id ends in .previous is not another plugin\'s '
        'backup', () async {
      const sibling = '$id.previous';
      await loader.installPluginPackage(
        writePlugin('${tempDir.path}/pkg_sibling', sibling, marker: 'sibling'),
      );
      await loader.installPluginPackage(package());

      await loader.installPluginPackage(
        package(version: '1.1.0', marker: 'update'),
      );

      expect(loader.getPluginManifest(sibling), isNotNull);
      expect(
        File('${pluginsPath(sibling)}/plugin.js').readAsStringSync(),
        contains('// sibling'),
      );
      expect(installedCode(), contains('// update'));
      expect(Directory(pluginsPath('.$id.previous')).existsSync(), isFalse);
    });

    test('install leaves a backup-shaped sibling intact', () async {
      await loader.installPluginPackage(package());
      const sibling = '.$id.previous';
      writePlugin(pluginsPath(sibling), sibling, marker: 'sibling');
      await expectLater(
        loader.installPluginPackage(package(marker: 'next')),
        throwsA(isA<PluginPackageException>()),
      );
      expect(
        File('${pluginsPath(sibling)}/plugin.js').readAsStringSync(),
        contains('// sibling'),
      );
    });

    test('a backup name is not a plugin id', () async {
      const backup = '.$id.previous';
      Directory(pluginsPath(backup)).createSync(recursive: true);

      await expectLater(
        loader.updatePluginSource(
          backup,
          manifestJson: {...manifestJson(), 'id': backup},
          pluginJs: pluginJs(marker: 'planted'),
        ),
        throwsA(isA<PluginPackageException>()),
      );
      expect(File('${pluginsPath(backup)}/plugin.js').existsSync(), isFalse);
    });

    test('startup settles backups an interrupted install left', () async {
      await loader.dispose();
      // Current backups, and backups older builds kept at <id>.previous.
      for (final (dir, manifestId, marker) in const [
        ('kept.reaplugin', 'kept.reaplugin', 'current'),
        ('.kept.reaplugin.previous', 'kept.reaplugin', 'old'),
        ('lost.reaplugin', 'lost.reaplugin', 'current'),
        ('lost.reaplugin.previous', 'lost.reaplugin', 'old'),
        ('.gone.reaplugin.previous', 'gone.reaplugin', 'old'),
        ('old.reaplugin.previous', 'old.reaplugin', 'old'),
        ('own.reaplugin.previous', 'own.reaplugin.previous', 'own'),
        ('.real.previous', '.real.previous', 'standalone'),
        ('peer', 'peer', 'installed'),
        ('.peer.previous', '.peer.previous', 'sibling'),
      ]) {
        writePlugin(pluginsPath(dir), manifestId, marker: marker);
      }

      loader = PluginLoaderService(kvStore: FakeKeyValueStoreService());
      await loader.initialize();

      final names = Directory('${tempDir.path}/plugins')
          .listSync()
          .map((e) => e.path.split('/').last)
          .toSet();
      expect(names, containsAll(['.real.previous', '.peer.previous']));
      expect(names, isNot(contains('real')));
      expect(names, isNot(contains('.kept.reaplugin.previous')));
      expect(names, isNot(contains('lost.reaplugin.previous')));
      expect(names, isNot(contains('.gone.reaplugin.previous')));
      expect(names, isNot(contains('old.reaplugin.previous')));
      for (final restored in ['gone.reaplugin', 'old.reaplugin']) {
        expect(loader.getPluginManifest(restored), isNotNull);
        expect(
          File('${pluginsPath(restored)}/plugin.js').readAsStringSync(),
          contains('// old'),
        );
      }
      for (final current in ['kept.reaplugin', 'lost.reaplugin']) {
        expect(
          File('${pluginsPath(current)}/plugin.js').readAsStringSync(),
          contains('// current'),
        );
      }
      expect(loader.getPluginManifest('own.reaplugin.previous'), isNotNull);
    });
  });

  group('remembered account consent', () {
    const key = 'plugin:$id';
    late AccountConsentStore consent;

    setUp(() async {
      await loader.dispose();
      consent = AccountConsentStore(credentialStore: _MemoryCredentialStore());
      loader = PluginLoaderService(
        kvStore: FakeKeyValueStoreService(),
        accountConsentStore: consent,
      );
      await loader.initialize();
      await loader.installPluginPackage(package());
      await consent.write(key, AccountConsentDecision.allowed);
    });

    test('survives an update from the same source', () async {
      await loader.installPluginPackage(
        package(version: '1.1.0', marker: 'update'),
      );

      expect(await consent.read(key), AccountConsentDecision.allowed);
    });

    test('survives a replacement nobody approved', () async {
      await loader.savePluginSettings(id, {'token': 's3cret'});
      await expectLater(
        loader.installPluginPackage(
          package(version: '1.1.0', marker: 'other'),
          sourceChanged: true,
        ),
        throwsA(isA<PluginReplacementApprovalRequiredException>()),
      );

      expect(await consent.read(key), AccountConsentDecision.allowed);
    });

    test('is revoked by code from another source', () async {
      await loader.installPluginPackage(
        package(version: '1.1.0', marker: 'other'),
        sourceChanged: true,
      );

      expect(await consent.read(key), isNull);
    });

    test('is revoked by a source write', () async {
      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson(version: '1.0.1'),
        pluginJs: pluginJs(marker: 'local'),
      );

      expect(await consent.read(key), isNull);
    });

    test('is revoked when the plugin is removed', () async {
      await loader.removePlugin(id);

      expect(await consent.read(key), isNull);
    });
  });
}
