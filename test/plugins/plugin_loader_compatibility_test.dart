import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

class _FailingStorageOwnershipRegistry extends PluginStorageOwnershipRegistry {
  _FailingStorageOwnershipRegistry()
    : super(namespaceIdentity: (namespace) => namespace);

  int failuresRemaining = 0;

  @override
  Future<void> registerInstalled(String pluginId) async {
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('Storage ownership unavailable');
    }
    return super.registerInstalled(pluginId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bundledId = 'time-to-ready.reaplugin';
  const bundledManifestAsset = 'assets/plugins/$bundledId/manifest.json';
  const bundledScriptAsset = 'assets/plugins/$bundledId/plugin.js';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late FakeKeyValueStoreService store;
  late Map<String, String> assets;
  PluginLoaderService? service;
  var stagingCounter = 0;

  String pluginJs(String id, {String marker = 'v1'}) =>
      '''
// $marker
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''';

  Map<String, dynamic> manifestJson(
    String id, {
    String version = '1.0.0',
    String? minDecaidVersion,
    List<String> permissions = const ['log'],
    Map<String, dynamic>? settings,
  }) => {
    'id': id,
    'author': 'Test',
    'name': 'Plugin $id',
    'description': 'Compatibility fixture',
    'version': version,
    'apiVersion': 1,
    'permissions': permissions,
    'minDecaidVersion': ?minDecaidVersion,
    'settings': settings ?? <String, dynamic>{},
    'api': <Object>[],
  };

  Directory writeStaged(
    String id, {
    String version = '1.0.0',
    String? minDecaidVersion,
    List<String> permissions = const ['log'],
    Map<String, dynamic>? settings,
    String? script,
  }) {
    final dir = Directory('${tempDir.path}/staged_${stagingCounter++}')
      ..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(
      jsonEncode(
        manifestJson(
          id,
          version: version,
          minDecaidVersion: minDecaidVersion,
          permissions: permissions,
          settings: settings,
        ),
      ),
    );
    File('${dir.path}/plugin.js')
        .writeAsStringSync(script ?? pluginJs(id, marker: version));
    return dir;
  }

  void writeInstalledManifest(
    String id,
    Map<String, dynamic> manifest, {
    String? script,
  }) {
    final dir = Directory('${tempDir.path}/plugins/$id')
      ..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(jsonEncode(manifest));
    File('${dir.path}/plugin.js').writeAsStringSync(script ?? pluginJs(id));
  }

  void writeInstalled(
    String id, {
    String version = '1.0.0',
    String? minDecaidVersion,
    List<String> permissions = const ['log'],
    Map<String, dynamic>? settings,
    String? script,
  }) {
    writeInstalledManifest(
      id,
      manifestJson(
        id,
        version: version,
        minDecaidVersion: minDecaidVersion,
        permissions: permissions,
        settings: settings,
      ),
      script: script ?? pluginJs(id, marker: version),
    );
  }

  String installedCode(String id) =>
      File('${tempDir.path}/plugins/$id/plugin.js').readAsStringSync();

  String installedManifest(String id) =>
      File('${tempDir.path}/plugins/$id/manifest.json').readAsStringSync();

  Future<PluginLoaderService> startLoader(
    String hostVersion, {
    PluginStorageOwnershipRegistry? ownershipRegistry,
    void Function(PluginLoaderService loader)? configure,
  }) async {
    if (service != null) await service!.dispose();
    final loader = PluginLoaderService(
      kvStore: store,
      hostVersion: hostVersion,
      ownershipRegistry: ownershipRegistry,
    );
    configure?.call(loader);
    await loader.initialize();
    service = loader;
    return loader;
  }

  Future<void> stopLoader() async {
    await service?.dispose();
    service = null;
  }

  Future<void> installBlockedGranted(
    PluginLoaderService loader,
    String id, {
    required Map<String, dynamic> settings,
  }) async {
    await loader.installPluginPackage(
      writeStaged(
        id,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        permissions: const ['log', 'pluginStorage'],
        settings: settings,
      ),
      source: PluginSource(
        kind: PluginSourceKind.localFolder,
        installedAt: DateTime.utc(2026, 12, 21),
      ),
    );
    await loader.savePluginSettings(id, {'name': 'kept'});
    await loader.setMachineControlGrant(id, true);
    await loader.enablePlugin(id);
  }

  PluginReplacementDecision approveBlockedReplacement(
    PluginReplacement replacement,
  ) => PluginReplacementDecision(
    approvedPermissions: replacement.addedPermissions.toSet(),
    clearAllSettings: true,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_loader_compat');
    store = FakeKeyValueStoreService();
    assets = {};
    stagingCounter = 0;
    messenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => tempDir.path,
      )
      ..setMockMessageHandler('flutter/assets', (message) async {
        final asset = assets[const StringCodec().decodeMessage(message)];
        return asset == null
            ? null
            : ByteData.sublistView(Uint8List.fromList(utf8.encode(asset)));
      });
    rootBundle.evict(bundledManifestAsset);
    rootBundle.evict(bundledScriptAsset);
    rootBundle.evict('assets/plugins/auto-flow-cal.reaplugin/manifest.json');
    rootBundle.evict('assets/plugins/auto-flow-cal.reaplugin/plugin.js');
  });

  tearDown(() async {
    await stopLoader();
    messenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      )
      ..setMockMessageHandler('flutter/assets', null);
    rootBundle.evict(bundledManifestAsset);
    rootBundle.evict(bundledScriptAsset);
    rootBundle.evict('assets/plugins/auto-flow-cal.reaplugin/manifest.json');
    rootBundle.evict('assets/plugins/auto-flow-cal.reaplugin/plugin.js');
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'manifests without a minimum install, update and load unchanged',
    () async {
      const id = 'plain.reaplugin';
      final loader = await startLoader('0.9.5');

      await loader.installPluginPackage(writeStaged(id));
      expect(loader.getPluginManifest(id)?.minDecaidVersion, isNull);

      await loader.updatePluginSource(
        id,
        manifestJson: manifestJson(id, version: '1.0.1'),
        pluginJs: pluginJs(id, marker: 'v1.0.1'),
      );
      expect(loader.getPluginManifest(id)?.version, '1.0.1');

      await loader.loadPlugin(id);
      expect(loader.isPluginLoaded(id), isTrue);
      expect(loader.blockedPlugins, isEmpty);
      expect(loader.blockedBundleUpdates, isEmpty);
    },
  );

  test('malformed minimum is rejected on install and source update', () async {
    const id = 'malformed.reaplugin';
    final loader = await startLoader('0.9.6');

    await expectLater(
      loader.installPluginPackage(writeStaged(id, minDecaidVersion: '0.9')),
      throwsA(
        isA<PluginPackageException>().having(
          (e) => e.message,
          'message',
          'The plugin manifest is invalid. Check the package and try again.',
        ),
      ),
    );
    expect(loader.getPluginManifest(id), isNull);
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);

    await loader.installPluginPackage(writeStaged(id));
    final before = installedCode(id);
    await expectLater(
      loader.updatePluginSource(
        id,
        manifestJson: manifestJson(
          id,
          version: '1.0.1',
          minDecaidVersion: '0.9',
        ),
        pluginJs: pluginJs(id, marker: 'v1.0.1'),
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message.toString(),
          'message',
          contains('Invalid manifest'),
        ),
      ),
    );
    expect(loader.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), before);
  });

  test(
    'incompatible installs and source writes fail with actionable errors',
    () async {
      const id = 'incompatible.reaplugin';
      final loader = await startLoader('0.9.5');

      final staged = writeStaged(id, minDecaidVersion: '0.9.6');
      for (final attempt in <Future<void> Function()>[
        () => loader.installPluginPackage(staged),
        () => loader.addPlugin(staged.path),
      ]) {
        await expectLater(
          attempt(),
          throwsA(
            isA<PluginIncompatibleException>()
                .having(
                  (e) => e.message,
                  'message',
                  'This plugin requires Decaid 0.9.6 or later. '
                      'You are running 0.9.5.',
                )
                .having((e) => e.pluginId, 'pluginId', id),
          ),
        );
      }
      expect(loader.getPluginManifest(id), isNull);
      expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);

      await expectLater(
        loader.updatePluginSource(
          id,
          manifestJson: manifestJson(id, minDecaidVersion: '0.9.6'),
          pluginJs: pluginJs(id),
        ),
        throwsA(isA<PluginIncompatibleException>()),
      );
      expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    },
  );

  test('incompatible updates preserve the running installation, settings and grants', () async {
    const id = 'working.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final loader = await startLoader('0.9.5');
    await loader.installPluginPackage(
      writeStaged(id, minDecaidVersion: '0.9.5', settings: settings),
    );
    await loader.savePluginSettings(id, {'name': 'kept'});
    await loader.enablePlugin(id);
    await loader.setMachineControlGrant(id, true);
    final before = installedCode(id);
    var approvals = 0;

    await expectLater(
      loader.installPluginPackage(
        writeStaged(
          id,
          version: '2.0.0',
          minDecaidVersion: '0.9.6',
          settings: settings,
        ),
        approveReplacement: (_) {
          approvals++;
          return const PluginReplacementDecision(keepSecureSettings: false);
        },
      ),
      throwsA(isA<PluginIncompatibleException>()),
    );
    await expectLater(
      loader.updatePluginSource(
        id,
        manifestJson: manifestJson(
          id,
          version: '1.0.1',
          minDecaidVersion: '0.9.6',
          settings: settings,
        ),
        pluginJs: pluginJs(id, marker: 'blocked'),
        approveReplacement: (_) {
          approvals++;
          return const PluginReplacementDecision(keepSecureSettings: false);
        },
      ),
      throwsA(isA<PluginIncompatibleException>()),
    );

    expect(approvals, 0);
    expect(loader.isPluginLoaded(id), isTrue);
    expect(loader.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), before);
    expect((await loader.pluginSettings(id))['name'], 'kept');
    expect(loader.machineControlGranted(id), isTrue);
    expect(loader.blockedPlugins, isEmpty);
  });

  test('compatible updates still require permission approval', () async {
    const id = 'approval.reaplugin';
    final loader = await startLoader('0.9.5');
    await loader.installPluginPackage(writeStaged(id));

    await expectLater(
      loader.installPluginPackage(
        writeStaged(id, version: '1.1.0', permissions: const ['log', 'api']),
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
    expect(
      loader
          .getPluginManifest(id)!
          .permissions
          .map((permission) => permission.wireName),
      ['log'],
    );
  });

  test(
    'downgrade preserves an incompatible plugin and upgrade restores it',
    () async {
      const id = 'downgraded.reaplugin';
      final settings = {
        'name': {'type': 'string', 'default': 'default'},
      };
      var loader = await startLoader('0.9.6');
      await loader.installPluginPackage(
        writeStaged(id, minDecaidVersion: '0.9.6', settings: settings),
        source: PluginSource(
          kind: PluginSourceKind.localFolder,
          installedAt: DateTime.utc(2026, 12, 21),
        ),
      );
      await loader.savePluginSettings(id, {'name': 'kept'});
      await loader.setMachineControlGrant(id, true);
      await loader.enablePlugin(id);
      expect(loader.isPluginLoaded(id), isTrue);
      final manifestBefore = installedManifest(id);
      final codeBefore = installedCode(id);

      await stopLoader();
      loader = await startLoader('0.9.5');

      expect(loader.availablePlugins, isEmpty);
      expect(loader.getPluginManifest(id), isNull);
      expect(loader.isPluginBlocked(id), isTrue);
      final header = loader.blockedPluginHeader(id)!;
      expect(header.id, id);
      expect(header.name, 'Plugin $id');
      expect(header.version, '1.0.0');
      expect(header.minDecaidVersion, '0.9.6');
      expect(header.hostVersion, '0.9.5');
      expect(
        header.message,
        'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
      );
      expect(loader.isPluginLoaded(id), isFalse);
      expect(await loader.shouldAutoLoad(id), isTrue);
      expect(loader.machineControlGranted(id), isTrue);
      expect(loader.requiresManualRecovery(id), isFalse);
      expect(loader.getPluginDirectory(id), '${tempDir.path}/plugins/$id');
      expect(installedManifest(id), manifestBefore);
      expect(installedCode(id), codeBefore);
      expect(
        File('${tempDir.path}/plugins/$id/$pluginSourceMetadataFileName')
            .existsSync(),
        isTrue,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('plugin.settings.$id'), contains('kept'));
      await expectLater(
        loader.loadPlugin(id),
        throwsA(
          isA<PluginIncompatibleException>().having(
            (e) => e.message,
            'message',
            'This plugin requires Decaid 0.9.6 or later. '
                'You are running 0.9.5.',
          ),
        ),
      );
      await expectLater(
        loader.enablePlugin(id),
        throwsA(isA<PluginIncompatibleException>()),
      );
      expect(loader.isPluginLoaded(id), isFalse);
      expect(await loader.shouldAutoLoad(id), isTrue);
      expect(prefs.getInt('plugin.watchdog.loadFailures.$id'), isNull);

      await stopLoader();
      loader = await startLoader('0.9.6');

      expect(loader.isPluginBlocked(id), isFalse);
      expect(loader.blockedPluginHeader(id), isNull);
      expect(loader.availablePlugins.map((manifest) => manifest.id), [id]);
      expect(loader.getPluginManifest(id)?.version, '1.0.0');
      expect(loader.getPluginManifest(id)?.minDecaidVersion, '0.9.6');
      expect(loader.isPluginLoaded(id), isTrue);
      expect((await loader.pluginSettings(id))['name'], 'kept');
      expect(loader.machineControlGranted(id), isTrue);
      final source = PluginSource.fromJson(
        jsonDecode(
          File('${tempDir.path}/plugins/$id/$pluginSourceMetadataFileName')
              .readAsStringSync(),
        ) as Map<String, dynamic>,
      );
      expect(source.kind, PluginSourceKind.localFolder);
    },
  );

  test('dispatch checks the on-disk manifest before loading', () async {
    const id = 'diskchanged.reaplugin';
    final loader = await startLoader('0.9.5');
    await loader.installPluginPackage(writeStaged(id));
    File('${tempDir.path}/plugins/$id/manifest.json').writeAsStringSync(
      jsonEncode(manifestJson(id, minDecaidVersion: '0.9.6')),
    );

    await expectLater(
      loader.loadPlugin(id),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(loader.isPluginLoaded(id), isFalse);
    expect(loader.getPluginManifest(id), isNull);
    expect(loader.isPluginBlocked(id), isTrue);
    expect(loader.blockedPluginHeader(id)?.minDecaidVersion, '0.9.6');

    await expectLater(
      loader.enablePlugin(id),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(loader.isPluginLoaded(id), isFalse);
    expect(await loader.shouldAutoLoad(id), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('plugin.watchdog.loadFailures.$id'), isNull);
  });

  test('blocked headers cannot grant access or bypass downgrade and approval checks', () async {
    const id = 'blockedchecks.reaplugin';
    final settings = {
      'name': {'type': 'string'},
    };
    final loader = await startLoader('0.9.6');
    await loader.installPluginPackage(
      writeStaged(
        id,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        settings: settings,
      ),
    );
    await loader.savePluginSettings(id, {'name': 's3cret'});

    await stopLoader();
    final downgraded = await startLoader('0.9.5');
    expect(downgraded.isPluginBlocked(id), isTrue);
    expect(downgraded.blockedPluginHeader(id)?.version, '2.0.0');

    await expectLater(
      downgraded.setMachineControlGrant(id, true),
      throwsA(anything),
    );
    expect(downgraded.machineControlGranted(id), isFalse);

    await expectLater(
      downgraded.installPluginPackage(
        writeStaged(id, version: '1.0.0', settings: settings),
      ),
      throwsA(isA<PluginDowngradeException>()),
    );
    await expectLater(
      downgraded.updatePluginSource(
        id,
        manifestJson: manifestJson(id, version: '1.0.0', settings: settings),
        pluginJs: pluginJs(id),
      ),
      throwsA(isA<PluginDowngradeException>()),
    );

    final before = installedCode(id);
    await expectLater(
      downgraded.installPluginPackage(
        writeStaged(
          id,
          version: '2.1.0',
          permissions: const ['log', 'api'],
          settings: settings,
        ),
      ),
      throwsA(isA<PluginReplacementApprovalRequiredException>()),
    );
    expect(downgraded.getPluginManifest(id), isNull);
    expect(downgraded.isPluginBlocked(id), isTrue);
    expect(installedCode(id), before);
    expect(downgraded.getPluginManifest(id)?.permissions, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('plugin.settings.$id'), contains('s3cret'));
  });

  test('replacing a blocked installation treats its manifest as unknown without mutating settings', () async {
    const id = 'blockedreplacement.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    var loader = await startLoader('0.9.6');
    await loader.installPluginPackage(
      writeStaged(
        id,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        settings: settings,
      ),
    );
    await loader.savePluginSettings(id, {'name': 'kept'});
    final manifestBefore = installedManifest(id);
    final codeBefore = installedCode(id);

    await stopLoader();
    loader = await startLoader('0.9.5');
    expect(loader.isPluginBlocked(id), isTrue);
    expect(loader.requiresManualRecovery(id), isFalse);

    var approvals = 0;
    await expectLater(
      loader.installPluginPackage(
        writeStaged(id, version: '2.1.0', settings: settings),
        approveReplacement: (replacement) {
          approvals++;
          expect(replacement.requiresSettingsReset, isTrue);
          return null;
        },
      ),
      throwsA(isA<PluginReplacementApprovalRequiredException>()),
    );

    expect(approvals, 1);
    expect(installedManifest(id), manifestBefore);
    expect(installedCode(id), codeBefore);
    expect(loader.isPluginBlocked(id), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('plugin.settings.$id'), contains('kept'));
  });

  test('failed package replacement of a blocked installation restores its grant on rollback', () async {
    const id = 'blockedgrantpackage.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final registry = _FailingStorageOwnershipRegistry();
    var loader = await startLoader('0.9.6', ownershipRegistry: registry);
    await installBlockedGranted(loader, id, settings: settings);
    final manifestBefore = installedManifest(id);
    final codeBefore = installedCode(id);

    await stopLoader();
    loader = await startLoader('0.9.5', ownershipRegistry: registry);
    expect(loader.isPluginBlocked(id), isTrue);
    expect(loader.machineControlGranted(id), isTrue);

    registry.failuresRemaining = 1;
    await expectLater(
      loader.installPluginPackage(
        writeStaged(
          id,
          version: '2.1.0',
          minDecaidVersion: '0.9.5',
          permissions: const ['log', 'pluginStorage'],
          settings: settings,
        ),
        approveReplacement: approveBlockedReplacement,
      ),
      throwsA(isA<StateError>()),
    );

    expect(loader.isPluginBlocked(id), isTrue);
    expect(loader.getPluginManifest(id), isNull);
    expect(installedManifest(id), manifestBefore);
    expect(installedCode(id), codeBefore);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('plugin.settings.$id'), contains('kept'));
    expect(loader.machineControlGranted(id), isTrue);

    await stopLoader();
    loader = await startLoader('0.9.6', ownershipRegistry: registry);
    expect(loader.isPluginBlocked(id), isFalse);
    expect(loader.getPluginManifest(id)?.version, '2.0.0');
    expect(loader.isPluginLoaded(id), isTrue);
    expect((await loader.pluginSettings(id))['name'], 'kept');
    expect(loader.machineControlGranted(id), isTrue);
  });

  test('failed source replacement of a blocked installation restores its grant on rollback', () async {
    const id = 'blockedgrantsource.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final registry = _FailingStorageOwnershipRegistry();
    var loader = await startLoader('0.9.6', ownershipRegistry: registry);
    await installBlockedGranted(loader, id, settings: settings);
    final manifestBefore = installedManifest(id);
    final codeBefore = installedCode(id);
    final provenanceBefore = File(
      '${tempDir.path}/plugins/$id/$pluginSourceMetadataFileName',
    ).readAsStringSync();

    await stopLoader();
    loader = await startLoader('0.9.5', ownershipRegistry: registry);
    expect(loader.isPluginBlocked(id), isTrue);
    expect(loader.machineControlGranted(id), isTrue);

    registry.failuresRemaining = 1;
    await expectLater(
      loader.updatePluginSource(
        id,
        manifestJson: manifestJson(
          id,
          version: '2.1.0',
          minDecaidVersion: '0.9.5',
          permissions: const ['log', 'pluginStorage'],
          settings: settings,
        ),
        pluginJs: pluginJs(id, marker: 'replacement'),
        approveReplacement: approveBlockedReplacement,
      ),
      throwsA(isA<StateError>()),
    );

    expect(loader.isPluginBlocked(id), isTrue);
    expect(installedManifest(id), manifestBefore);
    expect(installedCode(id), codeBefore);
    expect(
      File('${tempDir.path}/plugins/$id/$pluginSourceMetadataFileName')
          .readAsStringSync(),
      provenanceBefore,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('plugin.settings.$id'), contains('kept'));
    expect(loader.machineControlGranted(id), isTrue);

    await stopLoader();
    loader = await startLoader('0.9.6', ownershipRegistry: registry);
    expect(loader.isPluginBlocked(id), isFalse);
    expect(loader.getPluginManifest(id)?.version, '2.0.0');
    expect(loader.isPluginLoaded(id), isTrue);
    expect((await loader.pluginSettings(id))['name'], 'kept');
    expect(loader.machineControlGranted(id), isTrue);
  });

  test('successful replacement of a blocked installation does not transfer its grant', () async {
    const id = 'blockedgrantsuccess.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final registry = _FailingStorageOwnershipRegistry();
    var loader = await startLoader('0.9.6', ownershipRegistry: registry);
    await installBlockedGranted(loader, id, settings: settings);

    await stopLoader();
    loader = await startLoader('0.9.5', ownershipRegistry: registry);
    expect(loader.machineControlGranted(id), isTrue);
    await loader.installPluginPackage(
      writeStaged(
        id,
        version: '2.1.0',
        minDecaidVersion: '0.9.5',
        permissions: const ['log', 'pluginStorage'],
        settings: settings,
      ),
      approveReplacement: approveBlockedReplacement,
    );

    expect(loader.isPluginBlocked(id), isFalse);
    expect(loader.getPluginManifest(id)?.version, '2.1.0');
    expect(installedCode(id), contains('2.1.0'));
    expect(loader.isPluginLoaded(id), isFalse);
    expect(loader.machineControlGranted(id), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('plugin.settings.$id'), isNot(contains('kept')));

    await stopLoader();
    loader = await startLoader('0.9.6', ownershipRegistry: registry);
    expect(loader.getPluginManifest(id)?.version, '2.1.0');
    expect(loader.isPluginLoaded(id), isTrue);
    expect(loader.machineControlGranted(id), isFalse);
  });

  test('successful source replacement of a blocked installation does not transfer its grant', () async {
    const id = 'blockedgrantsourcesuccess.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final registry = _FailingStorageOwnershipRegistry();
    var loader = await startLoader('0.9.6', ownershipRegistry: registry);
    await installBlockedGranted(loader, id, settings: settings);

    await stopLoader();
    loader = await startLoader('0.9.5', ownershipRegistry: registry);
    await loader.updatePluginSource(
      id,
      manifestJson: manifestJson(
        id,
        version: '2.1.0',
        minDecaidVersion: '0.9.5',
        permissions: const ['log', 'pluginStorage'],
        settings: settings,
      ),
      pluginJs: pluginJs(id, marker: 'replacement'),
      approveReplacement: approveBlockedReplacement,
    );

    expect(loader.isPluginBlocked(id), isFalse);
    expect(loader.getPluginManifest(id)?.version, '2.1.0');
    expect(installedCode(id), contains('replacement'));
    expect(loader.machineControlGranted(id), isFalse);

    await stopLoader();
    loader = await startLoader('0.9.6', ownershipRegistry: registry);
    expect(loader.getPluginManifest(id)?.version, '2.1.0');
    expect(loader.isPluginLoaded(id), isTrue);
    expect(loader.machineControlGranted(id), isFalse);
  });

  test('failed replacement of an unreadable installation does not restore its grant', () async {
    const id = 'unreadablegrant.reaplugin';
    final settings = {
      'name': {'type': 'string', 'default': 'default'},
    };
    final registry = _FailingStorageOwnershipRegistry();
    var loader = await startLoader('0.9.6', ownershipRegistry: registry);
    await installBlockedGranted(loader, id, settings: settings);
    await stopLoader();
    File('${tempDir.path}/plugins/$id/manifest.json').writeAsStringSync('{');
    loader = await startLoader('0.9.5', ownershipRegistry: registry);
    expect(loader.requiresManualRecovery(id), isTrue);
    expect(loader.machineControlGranted(id), isTrue);

    registry.failuresRemaining = 1;
    await expectLater(
      loader.installPluginPackage(
        writeStaged(
          id,
          version: '2.1.0',
          minDecaidVersion: '0.9.5',
          permissions: const ['log', 'pluginStorage'],
          settings: settings,
        ),
        approveReplacement: approveBlockedReplacement,
      ),
      throwsA(isA<StateError>()),
    );

    expect(loader.machineControlGranted(id), isFalse);
    expect(loader.requiresManualRecovery(id), isTrue);
  });

  test(
    'failed first install over an orphan grant does not restore the grant',
    () async {
      const id = 'orphangrant.reaplugin';
      final settings = {
        'name': {'type': 'string', 'default': 'default'},
      };
      final registry = _FailingStorageOwnershipRegistry();
      final loader = await startLoader('0.9.5', ownershipRegistry: registry);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('plugin.machineControl.$id', true);
      expect(loader.machineControlGranted(id), isTrue);

      registry.failuresRemaining = 1;
      await expectLater(
        loader.installPluginPackage(
          writeStaged(
            id,
            version: '1.0.0',
            minDecaidVersion: '0.9.5',
            permissions: const ['log', 'pluginStorage'],
            settings: settings,
          ),
        ),
        throwsA(isA<StateError>()),
      );

      expect(loader.machineControlGranted(id), isFalse);
      expect(loader.getPluginManifest(id), isNull);
      expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    },
  );

  test('missing or corrupt manifest fails closed at load', () async {
    const id = 'manifestload.reaplugin';
    final loader = await startLoader('0.9.5');
    await loader.installPluginPackage(writeStaged(id));
    final manifestFile = File('${tempDir.path}/plugins/$id/manifest.json');

    for (final corruption in <void Function()>[
      () => manifestFile.writeAsStringSync('{'),
      () => manifestFile.deleteSync(),
    ]) {
      corruption();
      await expectLater(loader.loadPlugin(id), throwsA(isA<FormatException>()));
      expect(loader.isPluginLoaded(id), isFalse);
    }
  });

  test(
    'autoload continues after a manifest becomes incompatible during startup',
    () async {
      const first = 'firstautoload.reaplugin';
      const second = 'secondautoload.reaplugin';
      writeInstalled(first, version: '1.0.0');
      writeInstalled(second, version: '1.0.0');
      SharedPreferences.setMockInitialValues({
        'plugin.autoload.$first': true,
        'plugin.autoload.$second': true,
      });

      final loader = await startLoader(
        '0.9.5',
        configure: (loader) {
          loader.applyPendingSettings = () async {
            File('${tempDir.path}/plugins/$first/manifest.json')
                .writeAsStringSync(
                  jsonEncode(manifestJson(first, minDecaidVersion: '0.9.6')),
                );
          };
        },
      );

      expect(loader.isPluginBlocked(first), isTrue);
      expect(loader.isPluginLoaded(first), isFalse);
      expect(loader.isPluginLoaded(second), isTrue);
    },
  );

  test(
    'backup recovery restores a blocked plugin without executing it',
    () async {
      const id = 'backup.reaplugin';
      final backup = Directory('${tempDir.path}/plugins/.$id.previous')
        ..createSync(recursive: true);
      File('${backup.path}/manifest.json').writeAsStringSync(
        jsonEncode(manifestJson(id, minDecaidVersion: '0.9.6')),
      );
      File('${backup.path}/plugin.js').writeAsStringSync(pluginJs(id));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('plugin.autoload.$id', true);

      final loader = await startLoader('0.9.5');

      expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isTrue);
      expect(loader.isPluginBlocked(id), isTrue);
      expect(loader.isPluginLoaded(id), isFalse);
      expect(loader.requiresManualRecovery(id), isFalse);
      expect(installedCode(id), pluginJs(id));
      expect(await loader.shouldAutoLoad(id), isTrue);
    },
  );

  group('bundled plugin compatibility', () {
    test(
      'fresh bundled plugin requiring newer Decaid is not installed',
      () async {
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, minDecaidVersion: '0.9.6'),
        );
        assets[bundledScriptAsset] = pluginJs(bundledId);
        final loader = await startLoader('0.9.5');

        expect(
          Directory('${tempDir.path}/plugins/$bundledId').existsSync(),
          isFalse,
        );
        expect(loader.getPluginManifest(bundledId), isNull);
        expect(loader.blockedPluginHeader(bundledId), isNull);
        final blocked = loader.blockedBundleUpdate(bundledId)!;
        expect(blocked.pluginId, bundledId);
        expect(blocked.installedVersion, isNull);
        expect(blocked.bundledVersion, '1.0.0');
        expect(blocked.minDecaidVersion, '0.9.6');
        expect(blocked.hostVersion, '0.9.5');
        expect(
          blocked.message,
          'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
        );
      },
    );

    test(
      'incompatible bundled replacement preserves the working installation',
      () async {
        final installedScript = pluginJs(bundledId, marker: 'installed');
        final bundledScript = pluginJs(bundledId, marker: 'bundled');
        writeInstalled(bundledId, version: '1.0.0', script: installedScript);
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, version: '2.0.0', minDecaidVersion: '0.9.6'),
        );
        assets[bundledScriptAsset] = bundledScript;
        SharedPreferences.setMockInitialValues({
          'plugin.autoload.$bundledId': true,
          'plugin.machineControl.$bundledId': true,
        });

        final loader = await startLoader('0.9.5');

        expect(installedManifest(bundledId), contains('"version":"1.0.0"'));
        expect(installedCode(bundledId), installedScript);
        expect(loader.getPluginManifest(bundledId)?.version, '1.0.0');
        expect(loader.isPluginBlocked(bundledId), isFalse);
        expect(loader.isPluginLoaded(bundledId), isTrue);
        expect(await loader.shouldAutoLoad(bundledId), isTrue);
        expect(loader.machineControlGranted(bundledId), isTrue);
        expect(
          File('${tempDir.path}/plugins/$bundledId/.rea_source.json')
              .existsSync(),
          isFalse,
        );
        final blocked = loader.blockedBundleUpdate(bundledId)!;
        expect(blocked.installedVersion, '1.0.0');
        expect(blocked.bundledVersion, '2.0.0');
        expect(blocked.minDecaidVersion, '0.9.6');
        expect(blocked.hostVersion, '0.9.5');

        await stopLoader();
        final upgraded = await startLoader('0.9.6');
        expect(upgraded.getPluginManifest(bundledId)?.version, '2.0.0');
        expect(installedCode(bundledId), bundledScript);
        expect(upgraded.blockedBundleUpdate(bundledId), isNull);
        expect(upgraded.isPluginLoaded(bundledId), isTrue);
      },
    );

    test('downgrade keeps an incompatible bundled installation', () async {
      writeInstalled(
        bundledId,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        script: '// installed 2\n',
      );
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(bundledId, version: '1.0.0'),
      );
      assets[bundledScriptAsset] = '// bundled 1\n';
      final loader = await startLoader('0.9.5');

      expect(installedManifest(bundledId), contains('"version":"2.0.0"'));
      expect(installedCode(bundledId), '// installed 2\n');
      expect(loader.isPluginBlocked(bundledId), isTrue);
      expect(loader.blockedPluginHeader(bundledId)?.version, '2.0.0');
      expect(loader.blockedBundleUpdate(bundledId), isNull);
      expect(loader.isPluginLoaded(bundledId), isFalse);
    });

    test('malformed bundled minimum preserves the installed copy', () async {
      writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(
          bundledId,
          version: '2.0.0',
          minDecaidVersion: 'not-semver',
        ),
      );
      assets[bundledScriptAsset] = '// bundled\n';
      final loader = await startLoader('0.9.6');

      expect(installedManifest(bundledId), contains('"version":"1.0.0"'));
      expect(installedCode(bundledId), '// installed\n');
      expect(loader.getPluginManifest(bundledId)?.version, '1.0.0');
      expect(loader.blockedBundleUpdate(bundledId), isNull);
    });

    test(
      'malformed bundled manifest is rejected fresh and on replacement',
      () async {
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(
            bundledId,
            version: '1.0.0',
            permissions: const ['log', 'future.feature'],
          ),
        );
        assets[bundledScriptAsset] = '// bundled\n';
        var loader = await startLoader('0.9.6');

        expect(
          Directory('${tempDir.path}/plugins/$bundledId').existsSync(),
          isFalse,
        );
        expect(loader.getPluginManifest(bundledId), isNull);

        await stopLoader();
        writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(
            bundledId,
            version: '2.0.0',
            permissions: const ['log', 'future.feature'],
          ),
        );
        assets[bundledScriptAsset] = '// bundled 2\n';
        rootBundle.evict(bundledManifestAsset);
        rootBundle.evict(bundledScriptAsset);
        loader = await startLoader('0.9.6');

        expect(installedManifest(bundledId), contains('"version":"1.0.0"'));
        expect(installedCode(bundledId), '// installed\n');
        expect(loader.getPluginManifest(bundledId)?.version, '1.0.0');
      },
    );

    test(
      'bundled replacement validates a compatible existing manifest first',
      () async {
        writeInstalledManifest(
          bundledId,
          manifestJson(
            bundledId,
            version: '1.0.0',
            permissions: const ['log', 'future.feature'],
          ),
          script: '// installed\n',
        );
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, version: '2.0.0'),
        );
        assets[bundledScriptAsset] = '// bundled\n';
        final loader = await startLoader('0.9.6');

        expect(installedManifest(bundledId), contains('"version":"1.0.0"'));
        expect(installedCode(bundledId), '// installed\n');
        expect(loader.getPluginManifest(bundledId), isNull);
      },
    );

    test('bundled copy does not replace or migrate an incompatible installation on downgrade', () async {
      writeInstalled(
        bundledId,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        script: '// installed 2\n',
      );
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(bundledId, version: '3.0.0'),
      );
      assets[bundledScriptAsset] = '// bundled 3\n';
      final loader = await startLoader('0.9.5');

      expect(installedManifest(bundledId), contains('"version":"2.0.0"'));
      expect(installedCode(bundledId), '// installed 2\n');
      expect(loader.isPluginBlocked(bundledId), isTrue);
      expect(loader.blockedPluginHeader(bundledId)?.version, '2.0.0');
      expect(loader.blockedBundleUpdate(bundledId), isNull);
    });

    test('downgraded incompatible auto flow keeps its recorded source', () async {
      const autoFlowId = 'auto-flow-cal.reaplugin';
      const manifestAsset = 'assets/plugins/$autoFlowId/manifest.json';
      const scriptAsset = 'assets/plugins/$autoFlowId/plugin.js';
      rootBundle.evict(manifestAsset);
      rootBundle.evict(scriptAsset);
      writeInstalled(
        autoFlowId,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        script: '// installed 2\n',
      );
      final provenance =
          File(
            '${tempDir.path}/plugins/$autoFlowId/$pluginSourceMetadataFileName',
          )..writeAsStringSync(
            jsonEncode(
              PluginSource(
                kind: PluginSourceKind.githubRelease,
                repo: 'tadelv/decaid-de1-autocal-plugin',
                releaseTag: 'v2.0.0',
                installedAt: DateTime.utc(2026, 1, 1),
              ).toJson(),
            ),
          );
      assets[manifestAsset] = jsonEncode(
        manifestJson(autoFlowId, version: '3.0.0'),
      );
      assets[scriptAsset] = '// bundled 3\n';
      final loader = await startLoader('0.9.5');

      expect(installedManifest(autoFlowId), contains('"version":"2.0.0"'));
      final source = PluginSource.fromJson(
        jsonDecode(provenance.readAsStringSync()) as Map<String, dynamic>,
      );
      expect(source.repo, 'tadelv/decaid-de1-autocal-plugin');
      expect(loader.isPluginBlocked(autoFlowId), isTrue);
      expect(loader.blockedBundleUpdate(autoFlowId), isNull);
    });

    test(
      'older or equal incompatible bundled copy is not reported as an update',
      () async {
        for (final bundledVersion in ['1.0.0', '2.0.0']) {
          await stopLoader();
          final dir = Directory('${tempDir.path}/plugins/$bundledId');
          if (dir.existsSync()) dir.deleteSync(recursive: true);
          writeInstalled(bundledId, version: '2.0.0', script: '// installed\n');
          assets[bundledManifestAsset] = jsonEncode(
            manifestJson(
              bundledId,
              version: bundledVersion,
              minDecaidVersion: '0.9.6',
            ),
          );
          assets[bundledScriptAsset] = '// bundled\n';
          rootBundle.evict(bundledManifestAsset);
          rootBundle.evict(bundledScriptAsset);
          final loader = await startLoader('0.9.5');

          expect(
            loader.blockedBundleUpdate(bundledId),
            isNull,
            reason: 'bundled $bundledVersion',
          );
        }
      },
    );

    test(
      'successful install clears a stale blocked bundled update notice',
      () async {
        writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, version: '2.0.0', minDecaidVersion: '0.9.6'),
        );
        assets[bundledScriptAsset] = '// bundled\n';
        final loader = await startLoader('0.9.5');

        expect(loader.blockedBundleUpdate(bundledId), isNotNull);
        await loader.installPluginPackage(
          writeStaged(bundledId, version: '2.1.0'),
        );
        expect(loader.blockedBundleUpdate(bundledId), isNull);
        expect(loader.getPluginManifest(bundledId)?.version, '2.1.0');
      },
    );

    test(
      'compatible intermediate install keeps a newer blocked bundled update',
      () async {
        writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, version: '3.0.0', minDecaidVersion: '0.9.6'),
        );
        assets[bundledScriptAsset] = '// bundled 3\n';
        final loader = await startLoader('0.9.5');
        expect(
          loader.blockedBundleUpdate(bundledId)?.installedVersion,
          '1.0.0',
        );

        await loader.installPluginPackage(
          writeStaged(bundledId, version: '2.0.0'),
        );

        expect(loader.getPluginManifest(bundledId)?.version, '2.0.0');
        final retained = loader.blockedBundleUpdate(bundledId)!;
        expect(retained.pluginId, bundledId);
        expect(retained.installedVersion, '2.0.0');
        expect(retained.bundledVersion, '3.0.0');
        expect(retained.minDecaidVersion, '0.9.6');
        expect(retained.hostVersion, '0.9.5');
        expect(
          retained.message,
          'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
        );

        await loader.installPluginPackage(
          writeStaged(bundledId, version: '3.1.0'),
        );
        expect(loader.blockedBundleUpdate(bundledId), isNull);
      },
    );

    test('compatible intermediate source update keeps a newer blocked bundled update', () async {
      writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(bundledId, version: '3.0.0', minDecaidVersion: '0.9.6'),
      );
      assets[bundledScriptAsset] = '// bundled 3\n';
      final loader = await startLoader('0.9.5');
      expect(loader.blockedBundleUpdate(bundledId)?.installedVersion, '1.0.0');

      await loader.updatePluginSource(
        bundledId,
        manifestJson: manifestJson(bundledId, version: '2.0.0'),
        pluginJs: pluginJs(bundledId, marker: 'v2'),
      );

      expect(loader.getPluginManifest(bundledId)?.version, '2.0.0');
      final retained = loader.blockedBundleUpdate(bundledId)!;
      expect(retained.installedVersion, '2.0.0');
      expect(retained.bundledVersion, '3.0.0');
      expect(retained.minDecaidVersion, '0.9.6');
    });

    test(
      'refused intermediate source update preserves the blocked bundle notice',
      () async {
        writeInstalled(bundledId, version: '1.0.0', script: '// installed\n');
        assets[bundledManifestAsset] = jsonEncode(
          manifestJson(bundledId, version: '3.0.0', minDecaidVersion: '0.9.6'),
        );
        assets[bundledScriptAsset] = '// bundled 3\n';
        final loader = await startLoader('0.9.5');

        await expectLater(
          loader.updatePluginSource(
            bundledId,
            manifestJson: manifestJson(
              bundledId,
              version: '2.0.0',
              permissions: const ['log', 'api'],
            ),
            pluginJs: pluginJs(bundledId, marker: 'v2'),
            approveReplacement: (_) => null,
          ),
          throwsA(isA<PluginReplacementApprovalRequiredException>()),
        );

        expect(loader.getPluginManifest(bundledId)?.version, '1.0.0');
        final blocked = loader.blockedBundleUpdate(bundledId)!;
        expect(blocked.installedVersion, '1.0.0');
        expect(blocked.bundledVersion, '3.0.0');
      },
    );

    test(
      'malformed bundled manifest does not suppress unrelated autoload',
      () async {
        const otherId = 'visualizer.reaplugin';
        final brokenDir = Directory('${tempDir.path}/plugins/$bundledId')
          ..createSync(recursive: true);
        File('${brokenDir.path}/manifest.json').writeAsStringSync('{');
        File('${brokenDir.path}/plugin.js').writeAsStringSync('// broken\n');
        writeInstalled(otherId, version: '1.0.0', script: pluginJs(otherId));

        final loader = await startLoader('0.9.6');

        expect(await loader.shouldAutoLoad(otherId), isTrue);
        expect(loader.isPluginLoaded(otherId), isTrue);
      },
    );
  });

  test('PluginManifest exposes the minimum version type consistently', () {
    final manifest = PluginManifest.fromJson(
      manifestJson('typed.reaplugin', minDecaidVersion: '0.9.6'),
    );
    expect(manifest.minDecaidVersion, '0.9.6');
  });
}
