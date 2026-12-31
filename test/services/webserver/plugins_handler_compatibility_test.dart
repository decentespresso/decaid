import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf_plus/shelf_plus.dart';

import '../../plugins/plugin_test_helpers.dart';

class _ControllableCredentialStore implements CredentialStore {
  String? _pausedKey;
  Completer<void>? _pauseEntered;
  Completer<void>? _resume;

  void pauseReadFor(String key) {
    _pausedKey = key;
    _pauseEntered = Completer<void>();
    _resume = Completer<void>();
  }

  Future<void> waitUntilPaused() => _pauseEntered!.future;

  void resume() => _resume!.complete();

  @override
  Future<String?> read({required String key}) async {
    if (key == _pausedKey) {
      _pausedKey = null;
      _pauseEntered!.complete();
      await _resume!.future;
    }
    return null;
  }

  @override
  Future<void> write({required String key, required String value}) async {}

  @override
  Future<void> delete({required String key}) async {}
}

class _PublishingSourceService extends PluginSourceService {
  _PublishingSourceService(super.loader);

  int _reads = 0;
  void Function()? _publish;

  void publishOnSecondRead(void Function() publish) {
    _reads = 0;
    _publish = publish;
  }

  @override
  PluginSource? sourceFor(String pluginId) {
    _reads++;
    final current = super.sourceFor(pluginId);
    if (_reads == 2 && _publish != null) {
      final publish = _publish!;
      _publish = null;
      publish();
      return super.sourceFor(pluginId);
    }
    return current;
  }
}

class _GitHubFixture {
  _GitHubFixture({
    this.releaseArchive,
    this.branchArchive,
    this.assetPath = 'plugin.zip',
  });

  final String assetPath;
  String tag = 'v1.0.0';
  List<int>? releaseArchive;
  List<int>? branchArchive;
  int downloads = 0;
  FutureOr<void> Function()? onDownload;

  String _releaseJson() => jsonEncode({
    'tag_name': tag,
    'name': tag,
    'assets': [
      {
        'name': assetPath.split('/').last,
        'browser_download_url': 'https://example.test/$assetPath',
      },
    ],
  });

  MockClient get client => MockClient((request) async {
    final url = request.url.toString();
    if (url.contains('/releases/latest') || url.endsWith('/releases')) {
      return http.Response(
        url.endsWith('/releases') ? '[${_releaseJson()}]' : _releaseJson(),
        200,
      );
    }
    if (url.contains('/releases/tags/')) {
      return http.Response(_releaseJson(), 200);
    }
    if (url.contains('/branches/')) {
      return http.Response(
        jsonEncode({
          'commit': {'sha': 'commit-1'},
        }),
        200,
      );
    }
    if (url.startsWith('https://example.test/$assetPath')) {
      downloads++;
      final callback = onDownload;
      if (callback != null) await callback();
      return http.Response.bytes(releaseArchive ?? const [], 200);
    }
    if (url.contains('/archive/')) {
      downloads++;
      return http.Response.bytes(
        branchArchive ?? releaseArchive ?? const [],
        200,
      );
    }
    return http.Response('not found: $url', 404);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const workingId = 'working.reaplugin';
  const blockedId = 'blocked.reaplugin';
  const bundledId = 'time-to-ready.reaplugin';
  const bundledManifestAsset = 'assets/plugins/$bundledId/manifest.json';
  const bundledScriptAsset = 'assets/plugins/$bundledId/plugin.js';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late FakeKeyValueStoreService store;
  late Map<String, String> assets;
  PluginLoaderService? loader;
  PluginSourceService? sources;
  Handler? handler;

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

  String pluginJs(String id, {String marker = 'v1'}) =>
      '''
// $marker
function createPlugin() {
  return { id: "$id", onLoad() {} };
}
''';

  List<int> pluginArchive({
    String id = workingId,
    String version = '1.0.0',
    String? minDecaidVersion,
    List<String> permissions = const ['log'],
    String marker = 'v1',
    Map<String, dynamic>? settings,
  }) {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string(
          'repo-main/manifest.json',
          jsonEncode(
            manifestJson(
              id,
              version: version,
              minDecaidVersion: minDecaidVersion,
              permissions: permissions,
              settings: settings,
            ),
          ),
        ),
      )
      ..addFile(
        ArchiveFile.string('repo-main/plugin.js', pluginJs(id, marker: marker)),
      );
    return ZipEncoder().encode(archive);
  }

  Future<PluginLoaderService> startLoader(
    String hostVersion, {
    CredentialStore? credentialStore,
    PluginSourceService Function(PluginLoaderService loader)? createSources,
  }) async {
    if (loader != null) await loader!.dispose();
    final next = PluginLoaderService(
      kvStore: store,
      hostVersion: hostVersion,
      credentialStore: credentialStore,
    );
    await next.initialize();
    loader = next;
    sources = createSources?.call(next) ?? PluginSourceService(next);
    final app = Router().plus;
    PluginsHandler(
      pluginManager: next.pluginManager,
      pluginService: next,
      pluginSourceService: sources,
    ).addRoutes(app);
    handler = app.call;
    return next;
  }

  Future<void> stopLoader() async {
    await loader?.dispose();
    loader = null;
  }

  Future<({int status, Object? body})> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final response = await handler!(
      Request(
        method,
        Uri.parse('http://localhost$path'),
        headers: {'content-type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
    );
    final text = await response.readAsString();
    return (
      status: response.statusCode,
      body: text.isEmpty ? null : jsonDecode(text),
    );
  }

  Future<List<Map<String, dynamic>>> listedPlugins() async {
    final result = await send('GET', '/api/v1/plugins');
    expect(result.status, 200);
    return (result.body as List).cast<Map<String, dynamic>>();
  }

  Map<String, dynamic> sourceWrite({
    String id = workingId,
    String version = '1.0.0',
    String? minDecaidVersion,
    String marker = 'v1',
    List<String> permissions = const ['log'],
    Map<String, dynamic>? settings,
  }) => {
    'manifest': manifestJson(
      id,
      version: version,
      minDecaidVersion: minDecaidVersion,
      permissions: permissions,
      settings: settings,
    ),
    'plugin': pluginJs(id, marker: marker),
  };

  File sourceFile() =>
      File('${tempDir.path}/plugins/$workingId/.rea_source.json');

  Map<String, dynamic> readSourceJson() =>
      jsonDecode(sourceFile().readAsStringSync()) as Map<String, dynamic>;

  void writeSourceJson(Map<String, dynamic> json) =>
      sourceFile().writeAsStringSync(jsonEncode(json));

  Future<_GitHubFixture> installManagedRelease({
    CredentialStore? credentialStore,
    PluginSourceService Function(PluginLoaderService loader)? createSources,
  }) async {
    final github = _GitHubFixture(
      releaseArchive: pluginArchive(marker: 'original'),
    );
    await startLoader(
      '0.9.6',
      credentialStore: credentialStore,
      createSources: createSources,
    );
    await http.runWithClient(
      () => sources!.installFromGitHubRelease('acme/plugin'),
      () => github.client,
    );
    expect(loader!.getPluginManifest(workingId)?.version, '1.0.0');
    return github;
  }

  Future<void> recordNoNewPermissionsPending(_GitHubFixture github) async {
    github.tag = 'v1.1.0';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'needs-approval',
    );
    final report = await http.runWithClient(
      () => sources!.checkForPluginUpdates(),
      () => github.client,
    );
    expect(report.results.single.status, RemoteUpdateStatus.pendingApproval);
    expect(sources!.sourceFor(workingId)?.pendingUpdate?.addedPermissions, [
      'api',
    ]);

    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log'],
      marker: 'no-new-permissions',
    );
    await expectLater(
      http.runWithClient(
        () => sources!.approvePendingUpdate(workingId),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    final pending = sources!.sourceFor(workingId)?.pendingUpdate;
    expect(pending, isNotNull);
    expect(pending!.version, '1.1.0');
    expect(pending.addedPermissions, isEmpty);
  }

  Future<void> recordAddedPermissionsPending(
    _GitHubFixture github, {
    required String version,
    required String marker,
  }) async {
    github.tag = 'v$version';
    github.releaseArchive = pluginArchive(
      version: version,
      permissions: const ['log', 'api', 'network.tcp'],
      marker: marker,
    );
    final report = await http.runWithClient(
      () => sources!.checkForPluginUpdates(),
      () => github.client,
    );
    expect(report.results.single.status, RemoteUpdateStatus.pendingApproval);
    final pending = sources!.sourceFor(workingId)?.pendingUpdate;
    expect(pending, isNotNull);
    expect(pending!.version, version);
    expect(pending.addedPermissions, containsAll(['api', 'network.tcp']));
  }

  setUp(() {
    rootBundle.evict(bundledManifestAsset);
    rootBundle.evict(bundledScriptAsset);
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugins_handler_compat');
    store = FakeKeyValueStoreService();
    assets = {};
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
  });

  tearDown(() async {
    await stopLoader();
    rootBundle.evict(bundledManifestAsset);
    rootBundle.evict(bundledScriptAsset);
    messenger
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      )
      ..setMockMessageHandler('flutter/assets', null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('GET reports installed incompatibility, available incompatible updates and bundles', () async {
    final workingFixture = _GitHubFixture(
      releaseArchive: pluginArchive(version: '1.0.0', marker: 'old'),
    );
    final current = await startLoader('0.9.6');
    await http.runWithClient(
      () => sources!.installFromGitHubRelease('acme/working'),
      () => workingFixture.client,
    );
    await current.setMachineControlGrant(workingId, true);
    await current.enablePlugin(workingId);
    final created = await send(
      'PUT',
      '/api/v1/plugins/$blockedId/source',
      body: sourceWrite(
        id: blockedId,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        marker: 'blocked',
        permissions: const ['api'],
      ),
    );
    expect(created.status, 200, reason: '${created.body}');
    await current.savePluginSettings(blockedId, {'kept': 'yes'});
    await current.setMachineControlGrant(blockedId, true);
    await current.setPluginAutoLoad(blockedId, true);
    await current.enablePlugin(blockedId);

    final downgraded = await startLoader('0.9.5');
    workingFixture.tag = 'v1.1.0';
    workingFixture.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
      marker: 'incompatible',
    );
    final update = await http.runWithClient(
      () => send('POST', '/api/v1/plugins/update'),
      () => workingFixture.client,
    );
    expect(update.status, 200, reason: '${update.body}');
    final updateBody = update.body as Map<String, dynamic>;
    final results = (updateBody['results'] as List)
        .cast<Map<String, dynamic>>();
    final result = results.singleWhere((entry) => entry['item'] == workingId);
    expect(result['status'], 'incompatible');
    expect(result['status'], isNot('alreadyCurrent'));
    expect(result['minDecaidVersion'], '0.9.6');
    expect(result['hostVersion'], '0.9.5');
    expect(result['message'], contains('requires Decaid 0.9.6 or later'));
    expect(downgraded.getPluginManifest(workingId)?.version, '1.0.0');
    expect(downgraded.isPluginLoaded(workingId), isTrue);

    final list = await listedPlugins();
    expect(list.map((plugin) => plugin['id']), [workingId, blockedId]);
    final working = list.firstWhere((plugin) => plugin['id'] == workingId);
    for (final field in [
      'id',
      'name',
      'author',
      'description',
      'version',
      'apiVersion',
      'permissions',
      'drivers',
      'settings',
      'api',
      'loaded',
      'autoLoad',
      'source',
      'pendingUpdate',
      'machineControl',
    ]) {
      expect(working.containsKey(field), isTrue, reason: field);
    }
    expect(working['loaded'], isTrue);
    expect(working['version'], '1.0.0');
    expect(working['machineControl'], isTrue);
    expect(working['incompatible'], isNull);
    expect(working['pendingUpdate'], isNull);
    expect(working['blockedBundleUpdate'], isNull);
    final incompatibleUpdate =
        working['incompatibleUpdate'] as Map<String, dynamic>;
    expect(incompatibleUpdate['version'], '1.1.0');
    expect(incompatibleUpdate['minDecaidVersion'], '0.9.6');
    expect(incompatibleUpdate['hostVersion'], '0.9.5');
    expect(
      incompatibleUpdate['message'],
      'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
    );
    final source = working['source'] as Map<String, dynamic>;
    expect(source['releaseTag'], 'v1.0.0');
    expect(source.containsKey('pendingUpdate'), isFalse);
    expect(source.containsKey('incompatibleUpdate'), isFalse);

    final blocked = list.firstWhere((plugin) => plugin['id'] == blockedId);
    for (final field in [
      'id',
      'name',
      'author',
      'description',
      'version',
      'minDecaidVersion',
      'apiVersion',
      'permissions',
      'drivers',
      'settings',
      'api',
      'loaded',
      'autoLoad',
      'source',
      'pendingUpdate',
      'machineControl',
      'needsSetup',
    ]) {
      expect(blocked.containsKey(field), isTrue, reason: field);
    }
    expect(blocked['version'], '2.0.0');
    expect(blocked['minDecaidVersion'], '0.9.6');
    expect(blocked['loaded'], isFalse);
    expect(blocked['autoLoad'], isTrue);
    expect(blocked['permissions'], isEmpty);
    expect(blocked['api'], isA<List<Object?>>());
    expect(blocked['api'], isEmpty);
    expect(blocked['settings'], isEmpty);
    expect(blocked['machineControl'], isFalse);
    expect(blocked['needsSetup'], isFalse);
    expect(blocked['pendingUpdate'], isNull);
    expect(blocked['incompatibleUpdate'], isNull);
    expect(blocked['blockedBundleUpdate'], isNull);
    final incompatible = blocked['incompatible'] as Map<String, dynamic>;
    expect(incompatible['minDecaidVersion'], '0.9.6');
    expect(incompatible['hostVersion'], '0.9.5');
    expect(
      incompatible['message'],
      'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
    );

    await startLoader('0.9.6');
    final upgraded = await listedPlugins();
    final workingAfterHostUpgrade = upgraded.firstWhere(
      (plugin) => plugin['id'] == workingId,
    );
    expect(workingAfterHostUpgrade['incompatibleUpdate'], isNull);
    expect(workingAfterHostUpgrade['incompatible'], isNull);
  });

  test('REST update keeps incompatible details while a held download replaces its source', () async {
    final github = await installManagedRelease();
    github.tag = 'v1.1.0';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.7',
      marker: 'incompatible',
    );
    final held = Completer<void>();
    final resume = Completer<void>();
    github.onDownload = () async {
      held.complete();
      await resume.future;
    };

    final responseFuture = http.runWithClient(
      () => send('POST', '/api/v1/plugins/update'),
      () => github.client,
    );
    await held.future;
    await loader!.updatePluginSource(
      workingId,
      manifestJson: manifestJson(workingId, version: '1.0.0'),
      pluginJs: pluginJs(workingId, marker: 'local-replacement'),
    );
    resume.complete();
    final response = await responseFuture;

    expect(response.status, 200, reason: '${response.body}');
    final results = ((response.body as Map<String, dynamic>)['results'] as List)
        .cast<Map<String, dynamic>>();
    final result = results.singleWhere((entry) => entry['item'] == workingId);
    expect(result['status'], 'incompatible');
    expect(result['minDecaidVersion'], '0.9.7');
    expect(result['hostVersion'], '0.9.6');
    expect(result['message'], contains('requires Decaid 0.9.7 or later'));
    expect(loader!.getPluginManifest(workingId)?.version, '1.0.0');
    expect(
      File('${tempDir.path}/plugins/$workingId/plugin.js').readAsStringSync(),
      pluginJs(workingId, marker: 'local-replacement'),
    );
    final source = sources!.sourceFor(workingId)!;
    expect(source.kind, PluginSourceKind.localSource);
    expect(source.pendingUpdate, isNull);
    expect(source.incompatibleUpdate, isNull);
  });

  test('REST update keeps incompatible details when another item replaces its source during the batch', () async {
    const firstId = 'first.reaplugin';
    const secondId = 'second.reaplugin';
    final first = _GitHubFixture(
      assetPath: 'first/plugin.zip',
      releaseArchive: pluginArchive(
        id: firstId,
        version: '1.0.0',
        marker: 'first-original',
      ),
    );
    final second = _GitHubFixture(
      assetPath: 'second/plugin.zip',
      releaseArchive: pluginArchive(
        id: secondId,
        version: '1.0.0',
        marker: 'second-original',
      ),
    );
    MockClient router() => MockClient((request) async {
      final fixture = request.url.toString().contains('/first/')
          ? first
          : second;
      final response = await fixture.client.send(
        http.Request(request.method, request.url),
      );
      return http.Response.fromStream(response);
    });
    await startLoader('0.9.6');
    final client = router();
    await http.runWithClient(
      () => sources!.installFromGitHubRelease('acme/first'),
      () => client,
    );
    await http.runWithClient(
      () => sources!.installFromGitHubRelease('acme/second'),
      () => client,
    );

    first.tag = 'v1.1.0';
    first.releaseArchive = pluginArchive(
      id: firstId,
      version: '1.1.0',
      minDecaidVersion: '0.9.7',
      marker: 'incompatible',
    );
    second.tag = 'v1.1.0';
    second.releaseArchive = pluginArchive(
      id: secondId,
      version: '1.1.0',
      marker: 'second-updated',
    );
    final held = Completer<void>();
    final resume = Completer<void>();
    second.onDownload = () async {
      held.complete();
      await resume.future;
    };

    final responseFuture = http.runWithClient(
      () => send('POST', '/api/v1/plugins/update'),
      () => client,
    );
    await held.future;
    await loader!.updatePluginSource(
      firstId,
      manifestJson: manifestJson(firstId, version: '1.0.0'),
      pluginJs: pluginJs(firstId, marker: 'first-local'),
    );
    resume.complete();
    final response = await responseFuture;

    expect(response.status, 200, reason: '${response.body}');
    final results = ((response.body as Map<String, dynamic>)['results'] as List)
        .cast<Map<String, dynamic>>();
    final firstResult = results.singleWhere(
      (entry) => entry['item'] == firstId,
    );
    expect(firstResult['status'], 'incompatible');
    expect(firstResult['minDecaidVersion'], '0.9.7');
    expect(firstResult['hostVersion'], '0.9.6');
    expect(firstResult['message'], contains('requires Decaid 0.9.7 or later'));
    final secondResult = results.singleWhere(
      (entry) => entry['item'] == secondId,
    );
    expect(secondResult['status'], 'updated');
    expect(loader!.getPluginManifest(firstId)?.version, '1.0.0');
    expect(
      File('${tempDir.path}/plugins/$firstId/plugin.js').readAsStringSync(),
      pluginJs(firstId, marker: 'first-local'),
    );
    final firstSource = sources!.sourceFor(firstId)!;
    expect(firstSource.kind, PluginSourceKind.localSource);
    expect(firstSource.pendingUpdate, isNull);
    expect(firstSource.incompatibleUpdate, isNull);
    expect(loader!.getPluginManifest(secondId)?.version, '1.1.0');
  });

  test(
    'GET reports a blocked bundled replacement for a working install',
    () async {
      final installedDir = Directory('${tempDir.path}/plugins/$bundledId')
        ..createSync(recursive: true);
      File('${installedDir.path}/manifest.json').writeAsStringSync(
        jsonEncode(manifestJson(bundledId, version: '1.0.0')),
      );
      File('${installedDir.path}/plugin.js')
          .writeAsStringSync(pluginJs(bundledId));
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(bundledId, version: '2.0.0', minDecaidVersion: '0.9.6'),
      );
      assets[bundledScriptAsset] = pluginJs(bundledId, marker: 'bundled');

      await startLoader('0.9.5');

      final list = await listedPlugins();
      final bundled = list.firstWhere((plugin) => plugin['id'] == bundledId);
      expect(bundled['version'], '1.0.0');
      expect(bundled['incompatible'], isNull);
      expect(bundled['incompatibleUpdate'], isNull);
      final blocked = bundled['blockedBundleUpdate'] as Map<String, dynamic>;
      expect(blocked['installedVersion'], '1.0.0');
      expect(blocked['bundledVersion'], '2.0.0');
      expect(blocked['minDecaidVersion'], '0.9.6');
      expect(blocked['hostVersion'], '0.9.5');
      expect(
        blocked['message'],
        'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
      );
    },
  );

  test(
    'PUT source keeps a newer blocked bundled update with the new version',
    () async {
      final installedDir = Directory('${tempDir.path}/plugins/$bundledId')
        ..createSync(recursive: true);
      File('${installedDir.path}/manifest.json').writeAsStringSync(
        jsonEncode(manifestJson(bundledId, version: '1.0.0')),
      );
      File('${installedDir.path}/plugin.js')
          .writeAsStringSync(pluginJs(bundledId));
      assets[bundledManifestAsset] = jsonEncode(
        manifestJson(bundledId, version: '3.0.0', minDecaidVersion: '0.9.6'),
      );
      assets[bundledScriptAsset] = pluginJs(bundledId, marker: 'bundled');

      await startLoader('0.9.5');
      final updated = await send(
        'PUT',
        '/api/v1/plugins/$bundledId/source',
        body: sourceWrite(id: bundledId, version: '2.0.0', marker: 'v2'),
      );
      expect(updated.status, 200, reason: '${updated.body}');

      final list = await listedPlugins();
      final bundled = list.firstWhere((plugin) => plugin['id'] == bundledId);
      expect(bundled['version'], '2.0.0');
      final blocked = bundled['blockedBundleUpdate'] as Map<String, dynamic>;
      expect(blocked['installedVersion'], '2.0.0');
      expect(blocked['bundledVersion'], '3.0.0');
      expect(blocked['minDecaidVersion'], '0.9.6');
      expect(blocked['hostVersion'], '0.9.5');
    },
  );

  test('blocked plugin entries preserve safe manifest header fields before feature parsing', () async {
    final installedDir = Directory('${tempDir.path}/plugins/$blockedId')
      ..createSync(recursive: true);
    File('${installedDir.path}/manifest.json').writeAsStringSync(
      jsonEncode({
        'id': blockedId,
        'author': 'Future Author',
        'name': 'Future Plugin',
        'description': 'Needs a newer Decaid',
        'version': '2.0.0',
        'apiVersion': 2,
        'permissions': ['log', 'future.feature'],
        'minDecaidVersion': '0.9.6',
        'settings': <String, dynamic>{},
        'api': <Object>[],
      }),
    );
    File('${installedDir.path}/plugin.js')
        .writeAsStringSync(pluginJs(blockedId));

    await startLoader('0.9.5');

    final list = await listedPlugins();
    final blocked = list.singleWhere((plugin) => plugin['id'] == blockedId);
    expect(blocked['author'], 'Future Author');
    expect(blocked['description'], 'Needs a newer Decaid');
    expect(blocked['apiVersion'], 2);
    expect(blocked['permissions'], isEmpty);
    expect(blocked['settings'], isEmpty);
    expect(blocked['loaded'], isFalse);
    final incompatible = blocked['incompatible'] as Map<String, dynamic>;
    expect(incompatible['minDecaidVersion'], '0.9.6');
    expect(incompatible['hostVersion'], '0.9.5');
  });

  test(
    'PUT source rejects incompatible manifests with an actionable error',
    () async {
      final current = await startLoader('0.9.5');
      final created = await send(
        'PUT',
        '/api/v1/plugins/$workingId/source',
        body: sourceWrite(marker: 'original'),
      );
      expect(created.status, 200, reason: '${created.body}');

      final rejected = await send(
        'PUT',
        '/api/v1/plugins/$workingId/source',
        body: sourceWrite(
          version: '1.1.0',
          minDecaidVersion: '0.9.6',
          marker: 'incompatible',
        ),
      );

      expect(rejected.status, 400);
      expect(
        (rejected.body as Map<String, dynamic>)['error'],
        'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
      );
      expect(current.getPluginManifest(workingId)?.version, '1.0.0');
      expect(
        File('${tempDir.path}/plugins/$workingId/plugin.js').readAsStringSync(),
        pluginJs(workingId, marker: 'original'),
      );
    },
  );

  test(
    'install endpoints reject incompatible candidates with an actionable error',
    () async {
      final current = await startLoader('0.9.5');
      final incompatible = pluginArchive(
        version: '1.0.0',
        minDecaidVersion: '0.9.6',
        marker: 'incompatible',
      );
      final releaseFixture = _GitHubFixture(releaseArchive: incompatible);
      final release = await http.runWithClient(
        () => send(
          'POST',
          '/api/v1/plugins/install/github-release',
          body: {'repo': 'acme/plugin'},
        ),
        () => releaseFixture.client,
      );
      expect(release.status, 400);
      expect(
        (release.body as Map<String, dynamic>)['error'],
        contains(
          'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
        ),
      );
      expect(current.getPluginManifest(workingId), isNull);

      final branchFixture = _GitHubFixture(branchArchive: incompatible);
      final branch = await http.runWithClient(
        () => send(
          'POST',
          '/api/v1/plugins/install/github-branch',
          body: {'repo': 'acme/plugin', 'branch': 'main'},
        ),
        () => branchFixture.client,
      );
      expect(branch.status, 400);
      expect(
        (branch.body as Map<String, dynamic>)['error'],
        contains(
          'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
        ),
      );
      expect(current.getPluginManifest(workingId), isNull);
    },
  );

  test('blocked plugin grants, settings and enable are refused without reconciliation', () async {
    final current = await startLoader('0.9.6');
    final created = await send(
      'PUT',
      '/api/v1/plugins/$blockedId/source',
      body: sourceWrite(
        id: blockedId,
        version: '2.0.0',
        minDecaidVersion: '0.9.6',
        permissions: const ['api'],
        settings: {
          'name': {'type': 'string'},
        },
      ),
    );
    expect(created.status, 200, reason: '${created.body}');
    await current.savePluginSettings(blockedId, {'name': 'kept'});
    await current.setMachineControlGrant(blockedId, true);
    await current.setPluginAutoLoad(blockedId, true);
    await current.enablePlugin(blockedId);

    final downgraded = await startLoader('0.9.5');
    final prefs = await SharedPreferences.getInstance();
    final settingsBefore = prefs.getString('plugin.settings.$blockedId');
    expect(settingsBefore, contains('kept'));

    final saved = await send(
      'POST',
      '/api/v1/plugins/$blockedId/settings',
      body: {'name': 'changed'},
    );
    expect(saved.status, 409);
    expect(
      (saved.body as Map<String, dynamic>)['error'],
      'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
    );
    expect(prefs.getString('plugin.settings.$blockedId'), settingsBefore);

    final revoked = await send(
      'PUT',
      '/api/v1/plugins/$blockedId/machine-control',
      body: {'granted': false},
    );
    expect(revoked.status, 409);
    expect(
      (revoked.body as Map<String, dynamic>)['error'],
      'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
    );
    expect(downgraded.machineControlGranted(blockedId), isTrue);

    final enabled = await send('POST', '/api/v1/plugins/$blockedId/enable');
    expect(enabled.status, 409);
    expect(
      (enabled.body as Map<String, dynamic>)['error'],
      'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
    );
    expect(downgraded.isPluginLoaded(blockedId), isFalse);
    expect(await downgraded.shouldAutoLoad(blockedId), isTrue);

    final removed = await send('DELETE', '/api/v1/plugins/$blockedId');
    expect(removed.status, 200);
    expect(downgraded.isPluginBlocked(blockedId), isFalse);
    expect(
      Directory('${tempDir.path}/plugins/$blockedId').existsSync(),
      isFalse,
    );
  });

  test(
    'REST approval rejects a pending review replaced during the settings await',
    () async {
      final credentials = _ControllableCredentialStore();
      final github = await installManagedRelease(credentialStore: credentials);
      await recordNoNewPermissionsPending(github);
      final reviewedSource = readSourceJson();
      expect(reviewedSource['pendingUpdate'], isNotNull);

      await recordAddedPermissionsPending(
        github,
        version: '1.2.0',
        marker: 'approved-without-credential',
      );
      final replacementSource = readSourceJson();
      expect(
        (replacementSource['pendingUpdate'] as Map)['addedPermissions'],
        containsAll(['api', 'network.tcp']),
      );
      writeSourceJson(reviewedSource);
      github.tag = 'v1.2.0';
      github.releaseArchive = pluginArchive(
        version: '1.2.0',
        permissions: const ['log', 'api', 'network.tcp'],
        marker: 'approved-without-credential',
      );
      github.downloads = 0;

      credentials.pauseReadFor('plugin.settings.secure.$workingId');
      final responseFuture = http.runWithClient(
        () => send('POST', '/api/v1/plugins/$workingId/update/approve'),
        () => github.client,
      );
      await credentials.waitUntilPaused();
      writeSourceJson(replacementSource);
      credentials.resume();
      final response = await responseFuture;

      expect(response.status, 409, reason: '${response.body}');
      expect(
        (response.body as Map<String, dynamic>)['error'],
        contains('changed since it was approved'),
      );
      expect(github.downloads, 0);
      expect(loader!.getPluginManifest(workingId)?.version, '1.0.0');
      expect(
        File('${tempDir.path}/plugins/$workingId/plugin.js').readAsStringSync(),
        pluginJs(workingId, marker: 'original'),
      );
      expect((readSourceJson()['pendingUpdate'] as Map)['version'], '1.2.0');
    },
  );

  test('REST approval rejects a pending review appearing from absence before '
      'service capture', () async {
    final github = await installManagedRelease(
      createSources: (loader) => _PublishingSourceService(loader),
    );
    final originalSource = readSourceJson();
    expect(originalSource['pendingUpdate'], isNull);

    await recordAddedPermissionsPending(
      github,
      version: '1.1.0',
      marker: 'approved-without-credential',
    );
    final sourceWithPending = readSourceJson();
    writeSourceJson(originalSource);
    expect(readSourceJson()['pendingUpdate'], isNull);
    github.downloads = 0;

    final publishing = sources! as _PublishingSourceService;
    publishing.publishOnSecondRead(() => writeSourceJson(sourceWithPending));
    final response = await http.runWithClient(
      () => send('POST', '/api/v1/plugins/$workingId/update/approve'),
      () => github.client,
    );

    expect(response.status, 409, reason: '${response.body}');
    expect(
      (response.body as Map<String, dynamic>)['error'],
      contains('changed since it was approved'),
    );
    expect(github.downloads, 0);
    expect(loader!.getPluginManifest(workingId)?.version, '1.0.0');
    expect(
      File('${tempDir.path}/plugins/$workingId/plugin.js').readAsStringSync(),
      pluginJs(workingId, marker: 'original'),
    );
    expect((readSourceJson()['pendingUpdate'] as Map)['version'], '1.1.0');
  });

  test(
    'REST approval rejects a provenance change during the settings await',
    () async {
      final credentials = _ControllableCredentialStore();
      final github = await installManagedRelease(credentialStore: credentials);
      await recordNoNewPermissionsPending(github);
      final reviewedSource = readSourceJson();
      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log'],
        marker: 'no-new-permissions',
      );
      github.downloads = 0;

      credentials.pauseReadFor('plugin.settings.secure.$workingId');
      final responseFuture = http.runWithClient(
        () => send('POST', '/api/v1/plugins/$workingId/update/approve'),
        () => github.client,
      );
      await credentials.waitUntilPaused();
      final changedSource = Map<String, dynamic>.from(readSourceJson());
      changedSource['installedAt'] = '2030-01-01T00:00:00.000Z';
      writeSourceJson(changedSource);
      credentials.resume();
      final response = await responseFuture;

      expect(response.status, 409, reason: '${response.body}');
      expect(
        (response.body as Map<String, dynamic>)['error'],
        contains('changed since it was approved'),
      );
      expect(github.downloads, 0);
      expect(loader!.getPluginManifest(workingId)?.version, '1.0.0');
      final after = readSourceJson();
      expect(after['installedAt'], '2030-01-01T00:00:00.000Z');
      expect(after['pendingUpdate'], reviewedSource['pendingUpdate']);
    },
  );

  test(
    'REST approval succeeds when the authorized review is unchanged',
    () async {
      final credentials = _ControllableCredentialStore();
      final github = await installManagedRelease(credentialStore: credentials);
      await recordNoNewPermissionsPending(github);
      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log'],
        marker: 'no-new-permissions',
      );
      github.downloads = 0;

      credentials.pauseReadFor('plugin.settings.secure.$workingId');
      final responseFuture = http.runWithClient(
        () => send('POST', '/api/v1/plugins/$workingId/update/approve'),
        () => github.client,
      );
      await credentials.waitUntilPaused();
      credentials.resume();
      final response = await responseFuture;

      expect(response.status, 200, reason: '${response.body}');
      expect((response.body as Map<String, dynamic>)['version'], '1.1.0');
      expect(github.downloads, 1);
      expect(loader!.getPluginManifest(workingId)?.version, '1.1.0');
      expect(
        File('${tempDir.path}/plugins/$workingId/plugin.js').readAsStringSync(),
        pluginJs(workingId, marker: 'no-new-permissions'),
      );
      final source = sources!.sourceFor(workingId)!;
      expect(source.pendingUpdate, isNull);
      expect(source.releaseTag, 'v1.1.0');
    },
  );

  test(
    'approve update returns 409 for an unreadable manifest and changes nothing',
    () async {
      final github = _GitHubFixture(
        releaseArchive: pluginArchive(
          version: '1.0.0',
          settings: {
            'name': {'type': 'string'},
          },
        ),
      );
      final current = await startLoader('0.9.5');
      await http.runWithClient(
        () => sources!.installFromGitHubRelease('acme/plugin'),
        () => github.client,
      );
      await current.savePluginSettings(workingId, {'name': 'kept'});
      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api'],
      );
      await http.runWithClient(
        () => sources!.checkForPluginUpdates(),
        () => github.client,
      );
      expect(sources!.sourceFor(workingId)?.pendingUpdate, isNotNull);

      final prefs = await SharedPreferences.getInstance();
      final settingsBefore = prefs.getString('plugin.settings.$workingId');
      final manifestFile = File(
        '${tempDir.path}/plugins/$workingId/manifest.json',
      );
      final scriptFile = File('${tempDir.path}/plugins/$workingId/plugin.js');
      final sourceFile = File(
        '${tempDir.path}/plugins/$workingId/.rea_source.json',
      );
      final scriptBefore = scriptFile.readAsStringSync();
      final sourceBefore = sourceFile.readAsStringSync();
      final invalidBytes = [0xff, 0xfe, 0xfd, 0x80];
      manifestFile.writeAsBytesSync(invalidBytes);

      await startLoader('0.9.5');
      final result = await send(
        'POST',
        '/api/v1/plugins/$workingId/update/approve',
      );
      expect(result.status, 409);
      expect(
        (result.body as Map<String, dynamic>)['error'],
        'Managed updates cannot reset settings. Repair the installed manifest '
        'or reinstall manually from Plugins and explicitly choose to clear all '
        'settings.',
      );
      expect(manifestFile.readAsBytesSync(), invalidBytes);
      expect(scriptFile.readAsStringSync(), scriptBefore);
      expect(sourceFile.readAsStringSync(), sourceBefore);
      expect(prefs.getString('plugin.settings.$workingId'), settingsBefore);
    },
  );
}
