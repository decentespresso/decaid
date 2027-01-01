import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/settings/plugins_settings_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class _FakeLoader extends Fake implements PluginLoaderService {
  _FakeLoader({
    this.plugins = const [],
    this.blocked = const [],
    this.bundleUpdates = const [],
    this.hostVersionValue = '0.9.5',
  });

  final List<PluginManifest> plugins;
  final List<PluginBlockedHeader> blocked;
  final List<PluginBlockedBundleUpdate> bundleUpdates;
  final String hostVersionValue;

  @override
  String get hostVersion => hostVersionValue;

  @override
  Future<void> initialize() async {}

  @override
  List<PluginManifest> get availablePlugins => plugins;

  @override
  List<PluginBlockedHeader> get blockedPlugins => blocked;

  @override
  PluginBlockedHeader? blockedPluginHeader(String pluginId) {
    for (final header in blocked) {
      if (header.id == pluginId) return header;
    }
    return null;
  }

  @override
  bool isPluginBlocked(String pluginId) =>
      blocked.any((header) => header.id == pluginId);

  @override
  List<PluginBlockedBundleUpdate> get blockedBundleUpdates => bundleUpdates;

  @override
  PluginBlockedBundleUpdate? blockedBundleUpdate(String pluginId) {
    for (final update in bundleUpdates) {
      if (update.pluginId == pluginId) return update;
    }
    return null;
  }

  @override
  bool isPluginLoaded(String pluginId) => false;

  @override
  Future<bool> shouldAutoLoad(String pluginId) async => false;

  @override
  Future<void> setPluginAutoLoad(String pluginId, bool autoLoad) async {}

  @override
  bool machineControlGranted(String pluginId) => false;

  @override
  Future<void> setMachineControlGrant(
    String pluginId,
    bool granted, {
    PluginManifest? reviewedManifest,
  }) async {}

  @override
  PluginManifest? getPluginManifest(String pluginId) {
    for (final plugin in plugins) {
      if (plugin.id == pluginId) return plugin;
    }
    return null;
  }

  @override
  Future<Map<String, dynamic>> pluginSettings(String pluginId) async => {};

  @override
  Future<void> savePluginSettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) async {}

  @override
  Future<void> removePlugin(String pluginId) async {}
}

class _FakeSourceService extends PluginSourceService {
  _FakeSourceService(super.loader, {this.sources = const {}});

  final Map<String, PluginSource?> sources;
  @override
  final ValueNotifier<Future<void>?> updateCheck = ValueNotifier(null);

  @override
  PluginSource? sourceFor(String pluginId) => sources[pluginId];

  @override
  Future<void> updateAllPlugins({bool automatic = false}) async {}
}

PluginManifest _manifest({String id = 'source.reaplugin'}) => PluginManifest(
  id: id,
  name: 'Sourced plugin',
  author: 'Test',
  description: 'A plugin',
  version: '1.0.0',
  apiVersion: 1,
  permissions: const {},
  settings: const {},
  api: null,
);

PluginSource _source({PluginIncompatibleUpdate? incompatibleUpdate}) =>
    PluginSource(
      kind: PluginSourceKind.githubRelease,
      repo: 'acme/plugin',
      releaseTag: 'v1.0.0',
      installedAt: DateTime(2026, 1, 1),
      incompatibleUpdate: incompatibleUpdate,
    );

PluginIncompatibleUpdate _incompatibleUpdate({
  String version = '1.1.0',
  String hostVersion = '0.9.5',
  String minDecaidVersion = '0.9.6',
}) => PluginIncompatibleUpdate(
  pluginId: 'source.reaplugin',
  version: version,
  releaseTag: 'v$version',
  minDecaidVersion: minDecaidVersion,
  hostVersion: hostVersion,
  detectedAt: DateTime(2026, 1, 2),
);

void main() {
  Future<void> pumpView(
    WidgetTester tester, {
    required _FakeLoader loader,
    _FakeSourceService? sourceService,
  }) async {
    await tester.pumpWidget(
      ShadApp(
        home: ScaffoldMessenger(
          child: PluginsSettingsView(
            pluginLoaderService: loader,
            pluginSourceService: sourceService ?? _FakeSourceService(loader),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a blocked installed plugin shows its reason without actions', (
    tester,
  ) async {
    final loader = _FakeLoader(
      blocked: const [
        PluginBlockedHeader(
          id: 'blocked.reaplugin',
          name: 'Blocked plugin',
          author: 'Test',
          description: 'Blocked plugin',
          version: '2.0.0',
          apiVersion: 1,
          minDecaidVersion: '0.9.6',
          hostVersion: '0.9.5',
          message:
              'This plugin requires Decaid 0.9.6 or later. '
              'You are running 0.9.5.',
        ),
      ],
    );
    await pumpView(tester, loader: loader);

    expect(find.text('Blocked plugin'), findsOneWidget);
    expect(find.textContaining('v2.0.0'), findsOneWidget);
    expect(
      find.textContaining('requires Decaid 0.9.6 or later'),
      findsOneWidget,
    );
    expect(find.textContaining('You are running 0.9.5'), findsOneWidget);
    expect(find.textContaining('Allow machine control'), findsNothing);
    expect(find.textContaining('Auto-load on startup'), findsNothing);
    expect(find.text('Settings'), findsNothing);
    expect(find.text('Load'), findsNothing);
    expect(find.text('Reload'), findsNothing);

    await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    expect(find.text('Load'), findsNothing);
    expect(find.text('Unload'), findsNothing);
    expect(find.text('Reload'), findsNothing);
  });

  testWidgets('a working plugin shows an incompatible update reason', (
    tester,
  ) async {
    final loader = _FakeLoader(plugins: [_manifest()]);
    final service = _FakeSourceService(
      loader,
      sources: {
        'source.reaplugin': _source(incompatibleUpdate: _incompatibleUpdate()),
      },
    );
    await pumpView(tester, loader: loader, sourceService: service);

    expect(find.textContaining('Update to 1.1.0'), findsOneWidget);
    expect(
      find.textContaining('requires Decaid 0.9.6 or later'),
      findsOneWidget,
    );
    expect(find.textContaining('You are running 0.9.5'), findsOneWidget);
    expect(find.text('Review'), findsNothing);
  });

  testWidgets('a stale incompatible update for another host is hidden', (
    tester,
  ) async {
    final loader = _FakeLoader(
      plugins: [_manifest()],
      hostVersionValue: '0.9.6',
    );
    final service = _FakeSourceService(
      loader,
      sources: {
        'source.reaplugin': _source(
          incompatibleUpdate: _incompatibleUpdate(hostVersion: '0.9.5'),
        ),
      },
    );
    await pumpView(tester, loader: loader, sourceService: service);

    expect(find.textContaining('Update to 1.1.0'), findsNothing);
    expect(find.textContaining('requires Decaid 0.9.6 or later'), findsNothing);
  });

  testWidgets('a working plugin shows a blocked bundled update reason', (
    tester,
  ) async {
    final loader = _FakeLoader(
      plugins: [_manifest()],
      bundleUpdates: const [
        PluginBlockedBundleUpdate(
          pluginId: 'source.reaplugin',
          installedVersion: '1.0.0',
          bundledVersion: '2.0.0',
          minDecaidVersion: '0.9.6',
          hostVersion: '0.9.5',
          message:
              'This plugin requires Decaid 0.9.6 or later. '
              'You are running 0.9.5.',
        ),
      ],
    );
    await pumpView(tester, loader: loader);

    expect(find.textContaining('Bundled update to 2.0.0'), findsOneWidget);
    expect(
      find.textContaining('requires Decaid 0.9.6 or later'),
      findsOneWidget,
    );
    expect(find.textContaining('You are running 0.9.5'), findsOneWidget);
  });
}
