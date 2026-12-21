import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';

String pluginIdentity(String namespace) =>
    (namespace.toLowerCase() == 'default' ? 'plugins' : namespace)
        .toLowerCase();

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test('persists explicit ownership across registry instances', () async {
    final first = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginIdentity,
      preferencesKey: 'ownership.persistence',
    );
    await first.initialize();
    await first.registerExplicit(pluginId: 'skale', namespace: 'Skale');

    final second = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginIdentity,
      preferencesKey: 'ownership.persistence',
    );
    await second.initialize();

    expect(second.ownerForNamespace('SKALE'), 'skale');
    expect(second.ownedNamespaces, {'skale'});
  });

  test('reconciles installed claims without losing removed claims', () async {
    final registry = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginIdentity,
      preferencesKey: 'ownership.reconcile',
    );
    await registry.initialize();
    await registry.registerExplicit(pluginId: 'removed', namespace: 'removed');
    await registry.reconcileInstalled(const ['installed']);

    expect(registry.ownerForNamespace('installed'), 'installed');
    expect(registry.ownerForNamespace('removed'), 'removed');
    expect(registry.ownedNamespaces, {'installed', 'removed'});
  });

  test(
    'canonical aliases deduplicate and default resolves plugin storage',
    () async {
      final registry = PluginStorageOwnershipRegistry(
        namespaceIdentity: pluginIdentity,
        preferencesKey: 'ownership.aliases',
      );
      await registry.initialize();
      await registry.registerExplicit(
        pluginId: 'default',
        namespace: 'default',
      );

      expect(registry.ownerForNamespace('plugins'), 'default');
      expect(registry.ownedNamespaces, {'plugins'});
    },
  );

  test('rejects malformed, reserved, and conflicting claims', () async {
    final registry = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginIdentity,
      preferencesKey: 'ownership.validation',
    );
    await registry.initialize();

    expect(
      () => registry.registerExplicit(pluginId: '../bad', namespace: 'bad'),
      throwsFormatException,
    );
    expect(
      () => registry.registerExplicit(pluginId: 'bad', namespace: 'kvStore'),
      throwsFormatException,
    );
    final conflictingRegistry = PluginStorageOwnershipRegistry(
      namespaceIdentity: (namespace) =>
          {'one', 'two'}.contains(namespace) ? 'shared' : namespace,
      preferencesKey: 'ownership.conflict',
    );
    await conflictingRegistry.initialize();
    await conflictingRegistry.registerExplicit(
      pluginId: 'one',
      namespace: 'one',
    );
    expect(
      () => conflictingRegistry.registerExplicit(
        pluginId: 'two',
        namespace: 'two',
      ),
      throwsFormatException,
    );
    expect(registry.ownerForNamespace('legacy'), isNull);
  });

  test('fails closed on malformed persisted ownership records', () async {
    SharedPreferences.setMockInitialValues({
      'ownership.malformed': '{"version":1,"records":[{"pluginId":"valid","namespace":"valid"},{"pluginId":"../bad","namespace":"bad"},{"pluginId":"other","namespace":"kvStore"},{"pluginId":"conflict","namespace":"VALID"}]}',
    });
    final registry = PluginStorageOwnershipRegistry(
      namespaceIdentity: pluginIdentity,
      preferencesKey: 'ownership.malformed',
    );

    await expectLater(registry.initialize(), throwsFormatException);
    expect(registry.ownedNamespaces, isEmpty);
  });
}
