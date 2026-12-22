import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_test_helpers.dart';

class _GitHubFixture {
  _GitHubFixture({
    this.assetId,
    this.assetDigest,
    this.assetUpdatedAt,
    this.releaseArchive,
    this.commit = 'commit-1',
    this.branchArchive,
  });

  String tag = 'v1.0.0';
  String assetName = 'plugin.zip';
  int? assetId;
  String? assetDigest;
  String? assetUpdatedAt;
  List<int>? releaseArchive;
  String commit;
  List<int>? branchArchive;
  bool omitReleaseAsset = false;
  int assetStatus = 200;
  int archiveStatus = 200;
  FutureOr<void> Function()? onAssetDownload;

  int releaseRequests = 0;
  int assetDownloads = 0;
  int branchRequests = 0;
  int archiveDownloads = 0;

  String _releaseJson() => jsonEncode({
    'tag_name': tag,
    'name': tag,
    'assets': omitReleaseAsset
        ? const []
        : [
            {
              'name': assetName,
              'browser_download_url': 'https://example.test/assets/$assetName',
              'id': ?assetId,
              'digest': ?assetDigest,
              'updated_at': ?assetUpdatedAt,
            },
          ],
  });

  MockClient get client => MockClient((request) async {
    final url = request.url.toString();
    if (url.contains('/releases/latest') || url.endsWith('/releases')) {
      releaseRequests++;
      final body = _releaseJson();
      return http.Response(url.endsWith('/releases') ? '[$body]' : body, 200);
    }
    if (url.contains('/releases/tags/')) {
      releaseRequests++;
      return http.Response(_releaseJson(), 200);
    }
    if (url.contains('/branches/')) {
      branchRequests++;
      return http.Response(
        jsonEncode({
          'commit': {'sha': commit},
        }),
        200,
      );
    }
    if (url.startsWith('https://example.test/assets/')) {
      assetDownloads++;
      final bytes = releaseArchive ?? const <int>[];
      final callback = onAssetDownload;
      if (callback != null) await callback();
      if (assetStatus != 200) {
        return http.Response('asset download failed', assetStatus);
      }
      return http.Response.bytes(bytes, 200);
    }
    if (url.contains('/archive/')) {
      archiveDownloads++;
      if (archiveStatus != 200) {
        return http.Response('archive download failed', archiveStatus);
      }
      return http.Response.bytes(branchArchive ?? const [], 200);
    }
    return http.Response('not found: $url', 404);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

  late Directory tempDir;
  PluginLoaderService? loader;
  PluginSourceService? service;

  const id = 'managed.reaplugin';

  Map<String, dynamic> manifestJson(
    String pluginId, {
    String version = '1.0.0',
    List<String> permissions = const ['log'],
    String? minDecaidVersion,
    Map<String, dynamic>? settings,
  }) => {
    'id': pluginId,
    'author': 'Test',
    'name': 'Managed plugin',
    'description': 'Test plugin',
    'version': version,
    'apiVersion': 1,
    'minDecaidVersion': ?minDecaidVersion,
    'permissions': permissions,
    'settings': settings ?? <String, dynamic>{},
    'api': <Object>[],
  };

  String pluginJs(String pluginId, {String marker = 'default'}) =>
      '''
// $marker
function createPlugin() {
  return { id: "$pluginId", onLoad() {} };
}
''';

  List<int> pluginArchive({
    String pluginId = id,
    String version = '1.0.0',
    List<String> permissions = const ['log'],
    String? minDecaidVersion,
    String marker = 'default',
    Map<String, dynamic>? settings,
    Map<String, String> extraFiles = const {},
    bool reverseFileOrder = false,
  }) {
    final files = <String, String>{
      'repo-main/manifest.json': jsonEncode(
        manifestJson(
          pluginId,
          version: version,
          permissions: permissions,
          minDecaidVersion: minDecaidVersion,
          settings: settings,
        ),
      ),
      'repo-main/plugin.js': pluginJs(pluginId, marker: marker),
      for (final entry in extraFiles.entries)
        'repo-main/${entry.key}': entry.value,
    };
    final entries = reverseFileOrder
        ? files.entries.toList().reversed
        : files.entries;
    final archive = Archive();
    for (final entry in entries) {
      archive.addFile(ArchiveFile.string(entry.key, entry.value));
    }
    return ZipEncoder().encode(archive);
  }

  var folderCounter = 0;
  String pluginFolder({
    String pluginId = id,
    String version = '1.0.0',
    List<String> permissions = const ['log'],
    String? minDecaidVersion,
    String marker = 'default',
    Map<String, dynamic>? settings,
  }) {
    final dir = Directory(
      '${tempDir.path}/folders/${folderCounter++}/$pluginId',
    )..createSync(recursive: true);
    File('${dir.path}/manifest.json').writeAsStringSync(
      jsonEncode(
        manifestJson(
          pluginId,
          version: version,
          permissions: permissions,
          minDecaidVersion: minDecaidVersion,
          settings: settings,
        ),
      ),
    );
    File('${dir.path}/plugin.js')
        .writeAsStringSync(pluginJs(pluginId, marker: marker));
    return dir.path;
  }

  String pluginZip({
    String pluginId = id,
    String version = '1.0.0',
    List<String> permissions = const ['log'],
    String? minDecaidVersion,
    String marker = 'default',
    Map<String, dynamic>? settings,
  }) {
    final file = File('${tempDir.path}/zips/candidate-${folderCounter++}.zip');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(
      pluginArchive(
        pluginId: pluginId,
        version: version,
        permissions: permissions,
        minDecaidVersion: minDecaidVersion,
        marker: marker,
        settings: settings,
      ),
    );
    return file.path;
  }

  Future<PluginLoaderService> startLoader(String hostVersion) async {
    final created = PluginLoaderService(
      kvStore: FakeKeyValueStoreService(),
      hostVersion: hostVersion,
    );
    await created.initialize();
    return created;
  }

  Future<void> restartWithHost(String hostVersion) async {
    await loader!.dispose();
    loader = await startLoader(hostVersion);
    service = PluginSourceService(loader!);
  }

  File sourceFile(String pluginId) =>
      File('${tempDir.path}/plugins/$pluginId/.rea_source.json');

  String installedCode(String pluginId) =>
      File('${tempDir.path}/plugins/$pluginId/plugin.js').readAsStringSync();

  String installedManifest(String pluginId) =>
      File('${tempDir.path}/plugins/$pluginId/manifest.json')
          .readAsStringSync();

  List<String> installedPermissions(String pluginId) => loader!
      .getPluginManifest(pluginId)!
      .permissions
      .map((permission) => permission.wireName)
      .toList();

  Set<PluginPermissions> installedPermissionSet(String pluginId) =>
      loader!.getPluginManifest(pluginId)!.permissions;

  Future<void> installRelease(_GitHubFixture github) => http.runWithClient(
    () => service!.installFromGitHubRelease('acme/plugin'),
    () => github.client,
  );

  Future<RemoteUpdateReport> check({
    bool automatic = true,
    required _GitHubFixture github,
  }) => http.runWithClient(
    () => service!.checkForPluginUpdates(automatic: automatic),
    () => github.client,
  );

  void writeHistoricalPending(
    String pluginId, {
    required String version,
    String? releaseTag,
    String? commit,
    required List<String> addedPermissions,
  }) {
    final sourceJson = jsonDecode(
      sourceFile(pluginId).readAsStringSync(),
    ) as Map<String, dynamic>;
    final existing = sourceJson['pendingUpdate'] as Map<String, dynamic>;
    sourceJson['pendingUpdate'] = <String, dynamic>{
      'version': version,
      'releaseTag': releaseTag,
      'commit': commit,
      'addedPermissions': addedPermissions,
      'handsOverSecureSettings': false,
      'detectedAt': existing['detectedAt'],
    };
    sourceFile(pluginId).writeAsStringSync(jsonEncode(sourceJson));
  }

  Future<Map<String, dynamic>> pendingJson(String pluginId) async {
    final decoded = jsonDecode(
      sourceFile(pluginId).readAsStringSync(),
    ) as Map<String, dynamic>;
    return Map<String, dynamic>.from(
      decoded['pendingUpdate'] as Map<String, dynamic>,
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('plugin_source_compat');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
    loader = await startLoader('0.9.5');
    service = PluginSourceService(loader!);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await loader?.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'manifests without a minimum install, update and load unchanged',
    () async {
      final github = _GitHubFixture(
        releaseArchive: pluginArchive(version: '1.0.0'),
      );
      await installRelease(github);
      expect(loader!.getPluginManifest(id)?.minDecaidVersion, isNull);

      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(version: '1.1.0');
      final report = await check(github: github);
      expect(report.results.single.status, RemoteUpdateStatus.updated);
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(loader!.getPluginManifest(id)?.minDecaidVersion, isNull);
      expect(service!.sourceFor(id)?.releaseTag, 'v1.1.0');
      expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
      await loader!.removePlugin(id);

      const branchId = 'branch.reaplugin';
      final branchGithub = _GitHubFixture(
        commit: 'first',
        branchArchive: pluginArchive(pluginId: branchId, version: '1.0.0'),
      );
      await http.runWithClient(
        () => service!.installFromGitHubBranch('acme/branch'),
        () => branchGithub.client,
      );
      branchGithub.commit = 'second';
      branchGithub.branchArchive = pluginArchive(
        pluginId: branchId,
        version: '1.1.0',
      );
      final branchReport = await http.runWithClient(
        () => service!.checkForPluginUpdates(),
        () => branchGithub.client,
      );
      expect(branchReport.results.single.status, RemoteUpdateStatus.updated);
      expect(loader!.getPluginManifest(branchId)?.version, '1.1.0');
      expect(service!.sourceFor(branchId)?.commit, 'second');
      expect(service!.sourceFor(branchId)?.incompatibleUpdate, isNull);

      const folderId = 'folder.reaplugin';
      await service!.installFromFolder(
        pluginFolder(pluginId: folderId, version: '1.0.0'),
      );
      await loader!.enablePlugin(folderId);
      expect(loader!.isPluginLoaded(folderId), isTrue);
      const zipId = 'zip.reaplugin';
      final zip = pluginZip(pluginId: zipId, version: '1.0.0');
      await service!.installFromZip(zip);
      expect(loader!.getPluginManifest(zipId)?.version, '1.0.0');
    },
  );

  test('every installation source accepts a compatible minimum', () async {
    await restartWithHost('0.9.6');

    final releaseId = 'release-min.reaplugin';
    final github = _GitHubFixture(
      releaseArchive: pluginArchive(
        pluginId: releaseId,
        minDecaidVersion: '0.9.6',
      ),
    );
    await http.runWithClient(
      () => service!.installFromGitHubRelease('acme/release-min'),
      () => github.client,
    );

    final branchId = 'branch-min.reaplugin';
    final branchGithub = _GitHubFixture(
      branchArchive: pluginArchive(
        pluginId: branchId,
        minDecaidVersion: '0.9.6',
      ),
    );
    await http.runWithClient(
      () => service!.installFromGitHubBranch('acme/branch-min'),
      () => branchGithub.client,
    );

    final zipId = 'zip-min.reaplugin';
    await service!.installFromZip(
      pluginZip(pluginId: zipId, minDecaidVersion: '0.9.6'),
    );

    final folderId = 'folder-min.reaplugin';
    await service!.installFromFolder(
      pluginFolder(pluginId: folderId, minDecaidVersion: '0.9.6'),
    );

    for (final pluginId in [releaseId, branchId, zipId, folderId]) {
      expect(
        loader!.getPluginManifest(pluginId)?.minDecaidVersion,
        '0.9.6',
        reason: pluginId,
      );
      expect(service!.sourceFor(pluginId)?.incompatibleUpdate, isNull);
    }
    expect(loader!.blockedPlugins, isEmpty);
  });

  test('every installation source rejects incompatible candidates', () async {
    const message =
        'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.';
    final incompatible = pluginArchive(minDecaidVersion: '0.9.6');

    await expectLater(
      http.runWithClient(
        () => service!.installFromGitHubRelease('acme/plugin'),
        () => _GitHubFixture(releaseArchive: incompatible).client,
      ),
      throwsA(
        isA<PluginIncompatibleException>().having(
          (e) => e.message,
          'message',
          message,
        ),
      ),
    );
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    expect(service!.sourceFor(id), isNull);

    await expectLater(
      http.runWithClient(
        () => service!.installFromGitHubBranch('acme/plugin'),
        () => _GitHubFixture(branchArchive: incompatible).client,
      ),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    expect(service!.sourceFor(id), isNull);

    await expectLater(
      service!.installFromZip(pluginZip(minDecaidVersion: '0.9.6')),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    expect(service!.sourceFor(id), isNull);

    await expectLater(
      service!.installFromFolder(pluginFolder(minDecaidVersion: '0.9.6')),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
    expect(service!.sourceFor(id), isNull);
    expect(loader!.getPluginManifest(id), isNull);
  });

  test('malformed minimum is rejected by every installation source', () async {
    await restartWithHost('0.9.6');
    const message =
        'The plugin manifest is invalid. Check the package and try again.';

    await expectLater(
      http.runWithClient(
        () => service!.installFromGitHubRelease('acme/plugin'),
        () => _GitHubFixture(
          releaseArchive: pluginArchive(minDecaidVersion: '0.9'),
        ).client,
      ),
      throwsA(
        isA<PluginPackageException>().having(
          (e) => e.message,
          'message',
          message,
        ),
      ),
    );
    await expectLater(
      http.runWithClient(
        () => service!.installFromGitHubBranch('acme/plugin'),
        () => _GitHubFixture(
          branchArchive: pluginArchive(minDecaidVersion: '0.9'),
        ).client,
      ),
      throwsA(isA<PluginPackageException>()),
    );
    await expectLater(
      service!.installFromZip(pluginZip(minDecaidVersion: '0.9')),
      throwsA(isA<PluginPackageException>()),
    );
    await expectLater(
      service!.installFromFolder(pluginFolder(minDecaidVersion: '0.9')),
      throwsA(isA<PluginPackageException>()),
    );
    expect(loader!.getPluginManifest(id), isNull);
    expect(Directory('${tempDir.path}/plugins/$id').existsSync(), isFalse);
  });

  test(
    'compatibility is evaluated before unsupported manifest features',
    () async {
      final unsupported = ['future.feature'];

      for (final install in <Future<void> Function(PluginSourceService)>[
        (service) => http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          () => _GitHubFixture(
            releaseArchive: pluginArchive(
              minDecaidVersion: '0.9.6',
              permissions: unsupported,
            ),
          ).client,
        ),
        (service) => http.runWithClient(
          () => service.installFromGitHubBranch('acme/plugin'),
          () => _GitHubFixture(
            branchArchive: pluginArchive(
              minDecaidVersion: '0.9.6',
              permissions: unsupported,
            ),
          ).client,
        ),
        (service) => service.installFromZip(
          pluginZip(minDecaidVersion: '0.9.6', permissions: unsupported),
        ),
        (service) => service.installFromFolder(
          pluginFolder(minDecaidVersion: '0.9.6', permissions: unsupported),
        ),
      ]) {
        await expectLater(
          install(service!),
          throwsA(isA<PluginIncompatibleException>()),
        );
      }

      await restartWithHost('0.9.6');
      for (final install in <Future<void> Function(PluginSourceService)>[
        (service) => http.runWithClient(
          () => service.installFromGitHubRelease('acme/plugin'),
          () => _GitHubFixture(
            releaseArchive: pluginArchive(
              minDecaidVersion: '0.9.6',
              permissions: unsupported,
            ),
          ).client,
        ),
        (service) => service.installFromFolder(
          pluginFolder(minDecaidVersion: '0.9.6', permissions: unsupported),
        ),
      ]) {
        await expectLater(
          install(service!),
          throwsA(isA<PluginPackageException>()),
        );
      }
      expect(loader!.getPluginManifest(id), isNull);
    },
  );

  test(
    'incompatible release update preserves working installation and state',
    () async {
      final settings = {
        'name': {'type': 'string', 'default': 'default'},
      };
      final github = _GitHubFixture(
        assetId: 100,
        assetDigest: 'sha256:a',
        assetUpdatedAt: '2026-12-20T10:00:00Z',
        releaseArchive: pluginArchive(settings: settings),
      );
      await installRelease(github);
      await loader!.savePluginSettings(id, {'name': 'kept'});
      await loader!.setMachineControlGrant(id, true);
      await loader!.enablePlugin(id);
      expect(loader!.isPluginLoaded(id), isTrue);
      final code = installedCode(id);
      final manifest = installedManifest(id);
      final permissions = installedPermissionSet(id);

      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.assetDigest = 'sha256:b';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
        permissions: const ['log', 'api'],
        marker: 'replacement',
        settings: settings,
      );

      final report = await check(github: github);
      expect(report.hasFailures, isFalse);
      expect(report.results.single.status, RemoteUpdateStatus.incompatible);
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(installedPermissionSet(id), permissions);
      expect(loader!.isPluginLoaded(id), isTrue);
      expect(loader!.machineControlGranted(id), isTrue);
      expect((await loader!.pluginSettings(id))['name'], 'kept');
      expect(installedCode(id), code);
      expect(installedManifest(id), manifest);

      final source = service!.sourceFor(id)!;
      expect(source.releaseTag, 'v1.0.0');
      expect(source.pendingUpdate, isNull);
      expect(source.lastError, isNull);
      final incompatible = source.incompatibleUpdate!;
      expect(incompatible.pluginId, id);
      expect(incompatible.version, '1.1.0');
      expect(incompatible.releaseTag, 'v1.1.0');
      expect(incompatible.assetName, 'plugin.zip');
      expect(incompatible.assetId, 200);
      expect(incompatible.assetDigest, 'sha256:b');
      expect(incompatible.minDecaidVersion, '0.9.6');
      expect(incompatible.hostVersion, '0.9.5');
      expect(
        (jsonDecode(sourceFile(id).readAsStringSync())
            as Map<String, dynamic>)['incompatibleUpdate'],
        isNotNull,
      );
      await expectLater(
        service!.approvePendingUpdate(id),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(installedPermissionSet(id), permissions);

      await restartWithHost('0.9.5');
      expect(service!.sourceFor(id)?.incompatibleUpdate?.assetId, 200);
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(loader!.isPluginLoaded(id), isTrue);
    },
  );

  test(
    'incompatible branch update preserves installation and branch routing',
    () async {
      final github = _GitHubFixture(
        commit: 'first',
        branchArchive: pluginArchive(
          version: '1.0.0',
          permissions: const ['log'],
        ),
      );
      await http.runWithClient(
        () => service!.installFromGitHubBranch('acme/plugin'),
        () => github.client,
      );
      await loader!.enablePlugin(id);
      final code = installedCode(id);
      github.branchRequests = 0;
      github.archiveDownloads = 0;
      github.commit = 'second';
      github.branchArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
        permissions: const ['log', 'api'],
        marker: 'replacement',
      );

      final first = await check(automatic: false, github: github);
      expect(first.results.single.status, RemoteUpdateStatus.incompatible);
      expect(first.hasFailures, isFalse);
      expect(github.branchRequests, 1);
      expect(github.archiveDownloads, 1);
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(installedCode(id), code);
      expect(installedPermissions(id), ['log']);
      expect(loader!.isPluginLoaded(id), isTrue);
      final source = service!.sourceFor(id)!;
      expect(source.branch, 'main');
      expect(source.commit, 'first');
      expect(source.pendingUpdate, isNull);
      expect(source.incompatibleUpdate?.commit, 'second');
      expect(source.incompatibleUpdate?.version, '1.1.0');
      expect(source.incompatibleUpdate?.hostVersion, '0.9.5');

      final second = await check(automatic: false, github: github);
      expect(second.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.branchRequests, 2);
      expect(github.archiveDownloads, 1);

      final automatic = await check(automatic: true, github: github);
      expect(automatic.results, isEmpty);
      expect(github.branchRequests, 2);
      expect(github.archiveDownloads, 1);

      await restartWithHost('0.9.6');
      final recovered = await check(automatic: false, github: github);
      expect(
        recovered.results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(service!.sourceFor(id)?.commit, 'first');
      expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
      expect(service!.sourceFor(id)?.pendingUpdate?.commit, 'second');
      expect(service!.sourceFor(id)?.pendingUpdate?.addedPermissions, ['api']);
      await http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      );
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(service!.sourceFor(id)?.commit, 'second');
      expect(service!.sourceFor(id)?.pendingUpdate, isNull);
    },
  );

  test(
    'repeated checks skip unchanged incompatible candidate downloads',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        assetDigest: 'sha256:a',
        assetUpdatedAt: '2026-12-20T10:00:00Z',
        releaseArchive: pluginArchive(),
      );
      await installRelease(github);
      github.assetDownloads = 0;
      github.releaseRequests = 0;
      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.assetDigest = 'sha256:b';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
      );

      final first = await check(github: github);
      expect(first.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 1);
      expect(
        service!.sourceFor(id)?.incompatibleUpdate?.minDecaidVersion,
        '0.9.6',
      );

      final second = await check(github: github);
      expect(second.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 1);
      expect(github.releaseRequests, 2);

      github.assetId = 201;
      github.assetDigest = 'sha256:c';
      github.assetUpdatedAt = '2026-12-21T11:00:00Z';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.7',
      );
      final changed = await check(github: github);
      expect(changed.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 2);
      expect(service!.sourceFor(id)?.incompatibleUpdate?.assetId, 201);
      expect(
        service!.sourceFor(id)?.incompatibleUpdate?.minDecaidVersion,
        '0.9.7',
      );

      final repeated = await check(github: github);
      expect(repeated.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 2);

      github.assetId = 202;
      github.assetDigest = 'sha256:d';
      github.assetUpdatedAt = '2026-12-21T12:00:00Z';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        marker: 'compatible',
      );
      final recovered = await check(github: github);
      expect(recovered.results.single.status, RemoteUpdateStatus.updated);
      expect(github.assetDownloads, 3);
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      final source = service!.sourceFor(id)!;
      expect(source.releaseTag, 'v1.1.0');
      expect(source.incompatibleUpdate, isNull);
      expect(source.pendingUpdate, isNull);
    },
  );

  test(
    'host upgrade and restart reevaluate a persisted incompatible candidate',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        releaseArchive: pluginArchive(),
      );
      await installRelease(github);
      github.assetDownloads = 0;
      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
      );

      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.incompatible,
      );
      expect(github.assetDownloads, 1);
      expect(service!.sourceFor(id)?.incompatibleUpdate?.hostVersion, '0.9.5');

      await restartWithHost('0.9.5');
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.incompatible,
      );
      expect(github.assetDownloads, 1);
      expect(service!.sourceFor(id)?.incompatibleUpdate?.hostVersion, '0.9.5');

      await restartWithHost('0.9.6');
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.updated,
      );
      expect(github.assetDownloads, 2);
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(service!.sourceFor(id)?.releaseTag, 'v1.1.0');
      expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
    },
  );

  test(
    'installed release tag short-circuits even when the asset is re-cut',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        assetDigest: 'sha256:a',
        assetUpdatedAt: '2026-12-20T10:00:00Z',
        releaseArchive: pluginArchive(marker: 'original'),
      );
      await installRelease(github);
      github.assetDownloads = 0;

      github.assetId = 200;
      github.assetDigest = 'sha256:b';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      github.releaseArchive = pluginArchive(
        minDecaidVersion: '0.9.6',
        marker: 'replacement',
      );
      final report = await check(github: github);
      expect(report.hasFailures, isFalse);
      expect(report.results.single.status, RemoteUpdateStatus.alreadyCurrent);
      expect(github.assetDownloads, 0);
      expect(installedCode(id), contains('original'));
      final source = service!.sourceFor(id)!;
      expect(source.releaseTag, 'v1.0.0');
      expect(source.incompatibleUpdate, isNull);
    },
  );

  test('blocked candidate identity is tracked from digest and updated_at without asset id', () async {
    final github = _GitHubFixture(releaseArchive: pluginArchive());
    await installRelease(github);
    github.assetDownloads = 0;
    github.tag = 'v1.1.0';
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-20T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
    );

    final first = await check(github: github);
    expect(first.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 1);
    expect(service!.sourceFor(id)?.incompatibleUpdate?.assetDigest, 'sha256:a');

    final repeated = await check(github: github);
    expect(repeated.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 1);

    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
      marker: 'replacement',
    );
    final byUpdatedAt = await check(github: github);
    expect(byUpdatedAt.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 2);
    expect(
      service!.sourceFor(id)?.incompatibleUpdate?.assetUpdatedAt,
      DateTime.parse('2026-12-21T10:00:00Z'),
    );

    github.assetDigest = 'sha256:b';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
      marker: 'replacement-2',
    );
    final byDigest = await check(github: github);
    expect(byDigest.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 3);
    expect(service!.sourceFor(id)?.incompatibleUpdate?.assetDigest, 'sha256:b');

    github.assetDigest = 'sha256:c';
    github.assetUpdatedAt = '2026-12-22T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      marker: 'compatible',
    );
    final recovered = await check(github: github);
    expect(recovered.results.single.status, RemoteUpdateStatus.updated);
    expect(github.assetDownloads, 4);
    expect(installedCode(id), contains('compatible'));
    expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
  });

  test('disappearing candidate identity reevaluates and the asset name is the fallback', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    github.assetDownloads = 0;
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
    );

    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.incompatible,
    );
    expect(github.assetDownloads, 1);
    expect(service!.sourceFor(id)?.incompatibleUpdate?.assetName, 'plugin.zip');

    final repeated = await check(github: github);
    expect(repeated.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 1);

    github.assetId = null;
    final disappeared = await check(github: github);
    expect(disappeared.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 2);
    final recorded = service!.sourceFor(id)!.incompatibleUpdate!;
    expect(recorded.assetId, isNull);
    expect(recorded.assetName, 'plugin.zip');

    final byName = await check(github: github);
    expect(byName.results.single.status, RemoteUpdateStatus.incompatible);
    expect(github.assetDownloads, 2);

    github.assetName = 'plugin-fixed.zip';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      marker: 'compatible',
    );
    final recovered = await check(github: github);
    expect(recovered.results.single.status, RemoteUpdateStatus.updated);
    expect(github.assetDownloads, 3);
    expect(installedCode(id), contains('compatible'));
    expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
  });

  test(
    'incompatible candidate suppression compares full asset identity',
    () async {
      final github = _GitHubFixture(releaseArchive: pluginArchive());
      await installRelease(github);
      github.assetDownloads = 0;
      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
      );

      final nameOnly = await check(github: github);
      expect(nameOnly.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 1);
      expect(service!.sourceFor(id)?.incompatibleUpdate?.assetId, isNull);

      github.assetId = 200;
      github.assetDigest = 'sha256:a';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      final identified = await check(github: github);
      expect(identified.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 2);
      final stored = service!.sourceFor(id)!.incompatibleUpdate!;
      expect(stored.assetName, 'plugin.zip');
      expect(stored.assetId, 200);
      expect(stored.assetDigest, 'sha256:a');
      expect(stored.assetUpdatedAt, DateTime.parse('2026-12-21T10:00:00Z'));

      final repeated = await check(github: github);
      expect(repeated.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 2);

      github.assetName = 'plugin-renamed.zip';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
        marker: 'renamed',
      );
      final renamed = await check(github: github);
      expect(renamed.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 3);
      expect(
        service!.sourceFor(id)?.incompatibleUpdate?.assetName,
        'plugin-renamed.zip',
      );
    },
  );

  test(
    'approval rechecks full asset identity against the reviewed snapshot',
    () async {
      final github = _GitHubFixture(
        releaseArchive: pluginArchive(permissions: const ['log']),
      );
      await installRelease(github);

      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api'],
      );
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      final legacy = service!.sourceFor(id)!.pendingUpdate!;
      expect(legacy.assetName, 'plugin.zip');
      expect(legacy.assetId, isNull);
      expect(legacy.assetDigest, isNull);
      expect(legacy.assetUpdatedAt, isNull);

      github.assetId = 200;
      github.assetDigest = 'sha256:a';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      final identified = service!.sourceFor(id)!.pendingUpdate!;
      expect(identified.assetId, 200);
      expect(identified.assetDigest, 'sha256:a');
      expect(identified.assetUpdatedAt, DateTime.parse('2026-12-21T10:00:00Z'));
      expect(identified.addedPermissions, ['api']);

      github.assetName = 'plugin-renamed.zip';
      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(
        service!.sourceFor(id)?.pendingUpdate?.assetName,
        'plugin-renamed.zip',
      );

      await http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      );
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(installedPermissions(id), unorderedEquals(['log', 'api']));
    },
  );

  Future<void> recordPendingV2(_GitHubFixture github) async {
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'approved',
    );
    final report = await check(github: github);
    expect(report.results.single.status, RemoteUpdateStatus.pendingApproval);
  }

  Future<void> prepareConcurrentPendingV3(_GitHubFixture github) async {
    github.onAssetDownload = null;
    github.tag = 'v1.3.0';
    github.assetId = 300;
    github.assetDigest = 'sha256:c';
    github.assetUpdatedAt = '2026-12-23T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.3.0',
      permissions: const ['log', 'api', 'network.tcp'],
      marker: 'v3',
    );
  }

  void expectPendingV3Intact(String sourceJson) {
    final decoded = jsonDecode(sourceJson) as Map<String, dynamic>;
    expect(decoded['releaseTag'], 'v1.0.0');
    expect(decoded['incompatibleUpdate'], isNull);
    final pending = decoded['pendingUpdate'] as Map<String, dynamic>;
    expect(pending['version'], '1.3.0');
    expect(pending['releaseTag'], 'v1.3.0');
    expect(pending['assetId'], 300);
    expect(pending['assetDigest'], 'sha256:c');
    expect(pending['addedPermissions'], ['api', 'network.tcp']);
    expect(pending['stagedDigest'], isA<String>());
  }

  test('approval refuses a reviewed candidate when the pending update changes during download', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    await recordPendingV2(github);
    String? sourceAfterConcurrentCheck;
    github.onAssetDownload = () async {
      await prepareConcurrentPendingV3(github);
      final concurrent = await check(github: github);
      expect(
        concurrent.results.single.status,
        RemoteUpdateStatus.pendingApproval,
        reason: '${concurrent.results.single.error}',
      );
      sourceAfterConcurrentCheck = sourceFile(id).readAsStringSync();
    };

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), contains('default'));
    expect(sourceFile(id).readAsStringSync(), sourceAfterConcurrentCheck);
    expectPendingV3Intact(sourceFile(id).readAsStringSync());

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.3.0');
    expect(installedCode(id), contains('v3'));
    expect(service!.sourceFor(id)?.releaseTag, 'v1.3.0');
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('stale approval incompatible failure does not overwrite a newer pending update', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    await recordPendingV2(github);
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      minDecaidVersion: '0.9.6',
      marker: 'now-incompatible',
    );
    String? sourceAfterConcurrentCheck;
    github.onAssetDownload = () async {
      await prepareConcurrentPendingV3(github);
      final concurrent = await check(github: github);
      expect(
        concurrent.results.single.status,
        RemoteUpdateStatus.pendingApproval,
        reason: '${concurrent.results.single.error}',
      );
      sourceAfterConcurrentCheck = sourceFile(id).readAsStringSync();
    };

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(sourceFile(id).readAsStringSync(), sourceAfterConcurrentCheck);
    expectPendingV3Intact(sourceFile(id).readAsStringSync());
  });

  test(
    'stale approval wrong-plugin failure does not clear a newer pending update',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        releaseArchive: pluginArchive(),
      );
      await installRelease(github);
      await recordPendingV2(github);
      github.releaseArchive = pluginArchive(
        pluginId: 'other.reaplugin',
        version: '1.1.0',
        permissions: const ['log', 'api'],
        minDecaidVersion: '0.9.6',
        marker: 'wrong-plugin',
      );
      String? sourceAfterConcurrentCheck;
      github.onAssetDownload = () async {
        await prepareConcurrentPendingV3(github);
        final concurrent = await check(github: github);
        expect(
          concurrent.results.single.status,
          RemoteUpdateStatus.pendingApproval,
          reason: '${concurrent.results.single.error}',
        );
        sourceAfterConcurrentCheck = sourceFile(id).readAsStringSync();
      };

      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginPackageException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      expect(sourceFile(id).readAsStringSync(), sourceAfterConcurrentCheck);
      expectPendingV3Intact(sourceFile(id).readAsStringSync());
    },
  );

  test('stale approval changed compatible candidate does not overwrite a newer pending update', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    await recordPendingV2(github);
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 're-cut-compatible',
    );
    String? sourceAfterConcurrentCheck;
    github.onAssetDownload = () async {
      await prepareConcurrentPendingV3(github);
      final concurrent = await check(github: github);
      expect(
        concurrent.results.single.status,
        RemoteUpdateStatus.pendingApproval,
        reason: '${concurrent.results.single.error}',
      );
      sourceAfterConcurrentCheck = sourceFile(id).readAsStringSync();
    };

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(sourceFile(id).readAsStringSync(), sourceAfterConcurrentCheck);
    expectPendingV3Intact(sourceFile(id).readAsStringSync());
  });

  test(
    'failed release candidate resolution clears a stale incompatible notice',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        releaseArchive: pluginArchive(),
      );
      await installRelease(github);
      github.assetDownloads = 0;
      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
      );
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.incompatible,
      );
      expect(service!.sourceFor(id)?.incompatibleUpdate, isNotNull);

      github.tag = 'v1.2.0';
      github.assetId = 300;
      github.omitReleaseAsset = true;
      final assetFailure = await check(github: github);
      expect(assetFailure.hasFailures, isTrue);
      expect(assetFailure.results.single.status, RemoteUpdateStatus.failed);
      var source = service!.sourceFor(id)!;
      expect(source.incompatibleUpdate, isNull);
      expect(source.releaseTag, 'v1.0.0');
      expect(source.lastError, contains('no .zip asset'));
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');

      github.omitReleaseAsset = false;
      github.assetStatus = 500;
      github.releaseArchive = pluginArchive(
        version: '1.2.0',
        minDecaidVersion: '0.9.6',
      );
      final downloadFailure = await check(github: github);
      expect(downloadFailure.hasFailures, isTrue);
      expect(downloadFailure.results.single.status, RemoteUpdateStatus.failed);
      source = service!.sourceFor(id)!;
      expect(source.incompatibleUpdate, isNull);
      expect(source.releaseTag, 'v1.0.0');
      expect(source.lastError, isNotNull);
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');

      github.tag = 'v1.2.0';
      github.assetId = 300;
      github.assetStatus = 200;
      github.releaseArchive = pluginArchive(version: '1.2.0', marker: 'fixed');
      final recovered = await check(github: github);
      expect(recovered.results.single.status, RemoteUpdateStatus.updated);
      expect(loader!.getPluginManifest(id)?.version, '1.2.0');
      expect(installedCode(id), contains('fixed'));
    },
  );

  test(
    'failed branch candidate download clears a stale incompatible notice',
    () async {
      final github = _GitHubFixture(
        commit: 'first',
        branchArchive: pluginArchive(version: '1.0.0'),
      );
      await http.runWithClient(
        () => service!.installFromGitHubBranch('acme/plugin'),
        () => github.client,
      );
      github.archiveDownloads = 0;
      github.commit = 'second';
      github.branchArchive = pluginArchive(
        version: '1.1.0',
        minDecaidVersion: '0.9.6',
      );
      expect(
        (await check(automatic: false, github: github)).results.single.status,
        RemoteUpdateStatus.incompatible,
      );
      expect(service!.sourceFor(id)?.incompatibleUpdate?.commit, 'second');

      github.commit = 'third';
      github.archiveStatus = 500;
      final downloadFailure = await check(automatic: false, github: github);
      expect(downloadFailure.hasFailures, isTrue);
      expect(downloadFailure.results.single.status, RemoteUpdateStatus.failed);
      final source = service!.sourceFor(id)!;
      expect(source.incompatibleUpdate, isNull);
      expect(source.commit, 'first');
      expect(source.lastError, isNotNull);
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');

      github.archiveStatus = 200;
      github.branchArchive = pluginArchive(version: '1.1.0', marker: 'fixed');
      final recovered = await check(automatic: false, github: github);
      expect(recovered.results.single.status, RemoteUpdateStatus.updated);
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(installedCode(id), contains('fixed'));
    },
  );

  test('incompatible candidate with a mismatched release tag is rejected as invalid', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    github.assetDownloads = 0;
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.2.0',
      minDecaidVersion: '0.9.6',
    );

    final report = await check(github: github);
    expect(report.hasFailures, isTrue);
    expect(report.results.single.status, RemoteUpdateStatus.failed);
    expect(github.assetDownloads, 1);
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final source = service!.sourceFor(id)!;
    expect(source.incompatibleUpdate, isNull);
    expect(source.lastError, contains('does not match manifest version'));
  });

  test('stale incompatible status is cleared when a different candidate is invalid', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    github.assetDownloads = 0;
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.incompatible,
    );
    expect(service!.sourceFor(id)?.incompatibleUpdate?.releaseTag, 'v1.1.0');

    github.tag = 'v1.2.0';
    github.assetId = 300;
    github.releaseArchive = pluginArchive(
      version: '1.3.0',
      minDecaidVersion: '0.9.6',
    );
    final report = await check(github: github);
    expect(report.hasFailures, isTrue);
    expect(report.results.single.status, RemoteUpdateStatus.failed);
    expect(github.assetDownloads, 2);
    final source = service!.sourceFor(id)!;
    expect(source.incompatibleUpdate, isNull);
    expect(source.lastError, contains('does not match manifest version'));
    expect(source.releaseTag, 'v1.0.0');
  });

  test('malformed persisted incompatible update is ignored without losing provenance', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    final base = Map<String, dynamic>.from(service!.sourceFor(id)!.toJson())
      ..remove('incompatibleUpdate');
    final malformedUpdates = <Object?>[
      'not a map',
      {
        'pluginId': id,
        'version': '1.1.0',
        'releaseTag': 'v1.1.0',
        'commit': null,
        'assetName': 'plugin.zip',
        'assetId': 200,
        'assetDigest': null,
        'assetUpdatedAt': null,
        'minDecaidVersion': '0.9',
        'hostVersion': '0.9.5',
        'detectedAt': '2026-12-21T10:00:00.000Z',
      },
      {
        'pluginId': id,
        'version': '1.1.0',
        'releaseTag': 'v1.1.0',
        'minDecaidVersion': 906,
        'hostVersion': '0.9.5',
        'detectedAt': '2026-12-21T10:00:00.000Z',
      },
    ];
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
    );

    for (final malformed in malformedUpdates) {
      sourceFile(id).writeAsStringSync(
        jsonEncode({...base, 'incompatibleUpdate': malformed}),
      );
      final source = service!.sourceFor(id);
      expect(source, isNotNull);
      expect(source!.repo, 'acme/plugin');
      expect(source.releaseTag, 'v1.0.0');
      expect(source.incompatibleUpdate, isNull);

      github.assetDownloads = 0;
      final report = await check(github: github);
      expect(report.results.single.status, RemoteUpdateStatus.incompatible);
      expect(github.assetDownloads, 1);
      expect(service!.sourceFor(id)?.incompatibleUpdate?.assetId, 200);
      expect(service!.sourceFor(id)?.releaseTag, 'v1.0.0');
    }
  });

  test('wrong plugin IDs cannot suppress updates', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(),
    );
    await installRelease(github);
    github.assetDownloads = 0;
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      pluginId: 'other.reaplugin',
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
    );

    final wrong = await check(github: github);
    expect(wrong.results.single.status, RemoteUpdateStatus.failed);
    expect(wrong.hasFailures, isTrue);
    expect(github.assetDownloads, 1);
    expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
    expect(service!.sourceFor(id)?.lastError, contains('other.reaplugin'));
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');

    github.releaseArchive = pluginArchive(version: '1.1.0', marker: 'fixed');
    final fixed = await check(github: github);
    expect(fixed.results.single.status, RemoteUpdateStatus.updated);
    expect(github.assetDownloads, 2);
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    await loader!.removePlugin(id);

    final tamperedId = 'tampered.reaplugin';
    final tamperedGithub = _GitHubFixture(
      assetId: 300,
      releaseArchive: pluginArchive(pluginId: tamperedId),
    );
    await http.runWithClient(
      () => service!.installFromGitHubRelease('acme/tampered'),
      () => tamperedGithub.client,
    );
    final source = service!.sourceFor(tamperedId)!;
    sourceFile(tamperedId).writeAsStringSync(
      jsonEncode(
        source
            .copyWith(
              incompatibleUpdate: PluginIncompatibleUpdate(
                pluginId: 'other.reaplugin',
                version: '1.1.0',
                releaseTag: 'v1.1.0',
                assetId: 301,
                minDecaidVersion: '0.9.6',
                hostVersion: '0.9.5',
                detectedAt: DateTime.utc(2026, 12, 21),
              ),
            )
            .toJson(),
      ),
    );
    tamperedGithub.assetDownloads = 0;
    tamperedGithub.tag = 'v1.1.0';
    tamperedGithub.assetId = 301;
    tamperedGithub.releaseArchive = pluginArchive(
      pluginId: tamperedId,
      version: '1.1.0',
      marker: 'fixed',
    );
    final tampered = await check(github: tamperedGithub);
    expect(tampered.results.single.status, RemoteUpdateStatus.updated);
    expect(tamperedGithub.assetDownloads, 1);
    expect(service!.sourceFor(tamperedId)?.incompatibleUpdate, isNull);
  });

  test('incompatible candidate clears stale pending approval and cannot grant access', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.assetDownloads = 0;

    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
    );
    final pending = await check(github: github);
    expect(pending.results.single.status, RemoteUpdateStatus.pendingApproval);
    final pendingUpdate = service!.sourceFor(id)!.pendingUpdate!;
    expect(pendingUpdate.version, '1.1.0');
    expect(pendingUpdate.addedPermissions, ['api']);
    expect(pendingUpdate.assetId, 200);

    github.assetId = 201;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
      permissions: const ['log', 'api'],
    );
    final blocked = await check(github: github);
    expect(blocked.results.single.status, RemoteUpdateStatus.incompatible);
    final source = service!.sourceFor(id)!;
    expect(source.pendingUpdate, isNull);
    expect(source.incompatibleUpdate?.assetId, 201);
    expect(installedPermissions(id), ['log']);
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    await expectLater(
      service!.approvePendingUpdate(id),
      throwsA(isA<PluginApprovalRequiredException>()),
    );

    github.assetId = 202;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.5',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    final needsApproval = await check(github: github);
    expect(
      needsApproval.results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    final reviewed = service!.sourceFor(id)!.pendingUpdate!;
    expect(reviewed.addedPermissions, ['api']);
    expect(service!.sourceFor(id)!.incompatibleUpdate, isNull);
    expect(installedPermissions(id), ['log']);

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedPermissions(id), unorderedEquals(['log', 'api']));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
    expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);
  });

  test('approval rechecks candidate compatibility and clears stale pending', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    final code = installedCode(id);

    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );

    github.assetId = 999;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      minDecaidVersion: '0.9.6',
      permissions: const ['log', 'api'],
    );
    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(
        isA<PluginIncompatibleException>().having(
          (e) => e.message,
          'message',
          'This plugin requires Decaid 0.9.6 or later. You are running 0.9.5.',
        ),
      ),
    );

    expect(installedCode(id), code);
    expect(installedPermissions(id), ['log']);
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final source = service!.sourceFor(id)!;
    expect(source.releaseTag, 'v1.0.0');
    expect(source.pendingUpdate, isNull);
    expect(source.incompatibleUpdate?.releaseTag, 'v1.1.0');
    expect(source.incompatibleUpdate?.assetId, 999);
    expect(source.incompatibleUpdate?.hostVersion, '0.9.5');
  });

  test('approval rejects a re-cut compatible candidate and records the new identity', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);

    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );

    github.assetId = 201;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 're-cut',
    );
    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final pending = service!.sourceFor(id)!.pendingUpdate!;
    expect(pending.version, '1.1.0');
    expect(pending.assetId, 201);
    expect(pending.addedPermissions, ['api']);
    expect(service!.sourceFor(id)?.incompatibleUpdate, isNull);

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedPermissions(id), unorderedEquals(['log', 'api']));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test(
    'approval rejects a renamed candidate recorded without asset ids',
    () async {
      final github = _GitHubFixture(
        releaseArchive: pluginArchive(permissions: const ['log']),
      );
      await installRelease(github);

      github.tag = 'v1.1.0';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api'],
      );
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      final pendingJson =
          (jsonDecode(sourceFile(id).readAsStringSync())
                  as Map<String, dynamic>)['pendingUpdate']
              as Map<String, dynamic>;
      expect(pendingJson['assetName'], 'plugin.zip');

      github.assetName = 'plugin-renamed.zip';
      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');
      final renamedPending = service!.sourceFor(id)!.pendingUpdate!;
      expect(renamedPending.version, '1.1.0');
      expect(renamedPending.addedPermissions, ['api']);

      await http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      );
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(installedPermissions(id), unorderedEquals(['log', 'api']));
      expect(service!.sourceFor(id)?.pendingUpdate, isNull);
    },
  );

  test('invalid UTF-8 manifest requires manual recovery and approval changes nothing', () async {
    final settings = {
      'name': {'type': 'string'},
    };
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(settings: settings),
    );
    await installRelease(github);
    await loader!.savePluginSettings(id, {'name': 'kept'});
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      settings: settings,
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    final sourceBefore = sourceFile(id).readAsStringSync();
    final scriptBefore = installedCode(id);
    final manifestFile = File('${tempDir.path}/plugins/$id/manifest.json');
    final invalidBytes = [0xff, 0xfe, 0xfd, 0x80];
    manifestFile.writeAsBytesSync(invalidBytes);

    await expectLater(
      service!.approvePendingUpdate(id),
      throwsA(isA<PluginManualRecoveryRequiredException>()),
    );
    expect(manifestFile.readAsBytesSync(), invalidBytes);
    expect(installedCode(id), scriptBefore);
    expect((await loader!.pluginSettings(id))['name'], 'kept');
    expect(sourceFile(id).readAsStringSync(), sourceBefore);
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
  });

  test('approval binds staged script bytes for the same published candidate identity', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'script-changed',
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), contains('default'));
    final fresh = service!.sourceFor(id)!.pendingUpdate!;
    expect(fresh.version, '1.1.0');
    expect(fresh.assetId, 200);
    expect(fresh.assetDigest, 'sha256:a');
    expect(fresh.addedPermissions, ['api']);
    expect(
      ((jsonDecode(sourceFile(id).readAsStringSync())
              as Map<String, dynamic>)['pendingUpdate']
          as Map<String, dynamic>)['stagedDigest'],
      isA<String>(),
    );

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedCode(id), contains('script-changed'));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('approval binds staged nested file bytes for the same published candidate identity', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(
        permissions: const ['log'],
        extraFiles: const {'lib/data.txt': 'one'},
      ),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
      extraFiles: const {'lib/data.txt': 'one'},
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
      extraFiles: const {'lib/data.txt': 'two'},
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), contains('default'));
    expect(service!.sourceFor(id)?.pendingUpdate?.version, '1.1.0');

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(
      File('${tempDir.path}/plugins/$id/lib/data.txt').readAsStringSync(),
      'two',
    );
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('repacked release ZIP with unchanged staged content approves', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(
        permissions: const ['log'],
        extraFiles: const {'lib/data.txt': 'nested'},
      ),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    final reviewed = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
      extraFiles: const {'lib/data.txt': 'nested'},
    );
    github.releaseArchive = reviewed;
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    final repacked = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
      extraFiles: const {'lib/data.txt': 'nested'},
      reverseFileOrder: true,
    );
    expect(repacked, isNot(equals(reviewed)));
    github.releaseArchive = repacked;

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(
      File('${tempDir.path}/plugins/$id/lib/data.txt').readAsStringSync(),
      'nested',
    );
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('historical branch pending update rejects a changed version at the same commit', () async {
    final github = _GitHubFixture(
      commit: 'first',
      branchArchive: pluginArchive(version: '1.0.0'),
    );
    await http.runWithClient(
      () => service!.installFromGitHubBranch('acme/plugin'),
      () => github.client,
    );
    github.commit = 'second';
    github.branchArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(automatic: false, github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    writeHistoricalPending(
      id,
      version: '1.1.0',
      commit: 'second',
      addedPermissions: const ['api'],
    );
    github.branchArchive = pluginArchive(
      version: '1.2.0',
      permissions: const ['log', 'api'],
      marker: 'changed-version',
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final refreshed = await pendingJson(id);
    expect(refreshed['version'], '1.2.0');
    expect(refreshed['commit'], 'second');
    expect(refreshed['stagedDigest'], isA<String>());

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.2.0');
    expect(installedCode(id), contains('changed-version'));
  });

  test(
    'historical pending updates still require a recorded release tag or commit',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        releaseArchive: pluginArchive(permissions: const ['log']),
      );
      await installRelease(github);
      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api'],
        marker: 'reviewed',
      );
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      writeHistoricalPending(
        id,
        version: '1.1.0',
        addedPermissions: const ['api'],
      );
      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.0.0');

      await loader!.removePlugin(id);
      github.commit = 'second';
      github.branchArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log'],
      );
      await http.runWithClient(
        () => service!.installFromGitHubBranch('acme/plugin'),
        () => github.client,
      );
      github.commit = 'third';
      github.branchArchive = pluginArchive(
        version: '1.2.0',
        permissions: const ['log', 'api'],
        marker: 'reviewed',
      );
      expect(
        (await check(automatic: false, github: github)).results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      writeHistoricalPending(
        id,
        version: '1.2.0',
        addedPermissions: const ['api'],
      );
      await expectLater(
        http.runWithClient(
          () => service!.approvePendingUpdate(id),
          () => github.client,
        ),
        throwsA(isA<PluginApprovalRequiredException>()),
      );
      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    },
  );

  test('partially bound pending update without staged digest still requires fresh review', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    final sourceJson =
        jsonDecode(sourceFile(id).readAsStringSync()) as Map<String, dynamic>;
    final pending = Map<String, dynamic>.from(
      sourceJson['pendingUpdate'] as Map,
    )..remove('stagedDigest');
    sourceJson['pendingUpdate'] = pending;
    sourceFile(id).writeAsStringSync(jsonEncode(sourceJson));

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final refreshed = await pendingJson(id);
    expect(refreshed['version'], '1.1.0');
    expect(refreshed['stagedDigest'], isA<String>());

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedCode(id), contains('reviewed'));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('historical release pending update approves an unchanged candidate without fresh review', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    writeHistoricalPending(
      id,
      version: '1.1.0',
      releaseTag: 'v1.1.0',
      addedPermissions: const ['api'],
    );
    expect(
      (await pendingJson(id)).keys,
      unorderedEquals([
        'version',
        'releaseTag',
        'commit',
        'addedPermissions',
        'handsOverSecureSettings',
        'detectedAt',
      ]),
    );

    github.assetId = 201;
    github.assetDigest = 'sha256:b';
    github.assetUpdatedAt = '2026-12-22T10:00:00Z';
    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );

    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedCode(id), contains('reviewed'));
    expect(installedPermissions(id), unorderedEquals(['log', 'api']));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test('historical branch pending update approves an unchanged commit without fresh review', () async {
    final github = _GitHubFixture(
      commit: 'first',
      branchArchive: pluginArchive(version: '1.0.0'),
    );
    await http.runWithClient(
      () => service!.installFromGitHubBranch('acme/plugin'),
      () => github.client,
    );
    github.commit = 'second';
    github.branchArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(automatic: false, github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    writeHistoricalPending(
      id,
      version: '1.1.0',
      commit: 'second',
      addedPermissions: const ['api'],
    );
    expect(
      (await pendingJson(id)).keys,
      unorderedEquals([
        'version',
        'releaseTag',
        'commit',
        'addedPermissions',
        'handsOverSecureSettings',
        'detectedAt',
      ]),
    );

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );

    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedCode(id), contains('reviewed'));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });

  test(
    'historical release pending update accepts a reduced permission set',
    () async {
      final github = _GitHubFixture(
        assetId: 100,
        releaseArchive: pluginArchive(permissions: const ['log']),
      );
      await installRelease(github);
      github.tag = 'v1.1.0';
      github.assetId = 200;
      github.assetDigest = 'sha256:a';
      github.assetUpdatedAt = '2026-12-21T10:00:00Z';
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api', 'network.tcp'],
        marker: 'reviewed',
      );
      expect(
        (await check(github: github)).results.single.status,
        RemoteUpdateStatus.pendingApproval,
      );
      writeHistoricalPending(
        id,
        version: '1.1.0',
        releaseTag: 'v1.1.0',
        addedPermissions: const ['api', 'network.tcp'],
      );
      github.releaseArchive = pluginArchive(
        version: '1.1.0',
        permissions: const ['log', 'api'],
        marker: 'reviewed',
      );

      await http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      );

      expect(loader!.getPluginManifest(id)?.version, '1.1.0');
      expect(installedCode(id), contains('reviewed'));
      expect(installedPermissions(id), unorderedEquals(['log', 'api']));
      expect(service!.sourceFor(id)?.pendingUpdate, isNull);
    },
  );

  test('historical pending update rejects an added unapproved permission and records a bound review', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.assetDigest = 'sha256:a';
    github.assetUpdatedAt = '2026-12-21T10:00:00Z';
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    writeHistoricalPending(
      id,
      version: '1.1.0',
      releaseTag: 'v1.1.0',
      addedPermissions: const ['api'],
    );
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api', 'network.tcp'],
      marker: 'expanded',
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    final refreshed = await pendingJson(id);
    expect(refreshed['addedPermissions'], ['api', 'network.tcp']);
    expect(refreshed['stagedDigest'], isA<String>());
    expect(service!.sourceFor(id)?.pendingUpdate?.assetName, 'plugin.zip');

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(
      installedPermissions(id),
      unorderedEquals(['log', 'api', 'network.tcp']),
    );
  });

  test('historical pending update still rejects a candidate that needs a newer host', () async {
    final github = _GitHubFixture(
      assetId: 100,
      releaseArchive: pluginArchive(permissions: const ['log']),
    );
    await installRelease(github);
    github.tag = 'v1.1.0';
    github.assetId = 200;
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    writeHistoricalPending(
      id,
      version: '1.1.0',
      releaseTag: 'v1.1.0',
      addedPermissions: const ['api'],
    );
    github.releaseArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      minDecaidVersion: '0.9.6',
      marker: 'future',
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginIncompatibleException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(installedCode(id), contains('default'));
    final source = service!.sourceFor(id)!;
    expect(source.pendingUpdate, isNull);
    expect(source.incompatibleUpdate?.releaseTag, 'v1.1.0');
    expect(source.incompatibleUpdate?.minDecaidVersion, '0.9.6');
  });

  test('branch approval binds staged content for the same commit', () async {
    final github = _GitHubFixture(
      commit: 'first',
      branchArchive: pluginArchive(version: '1.0.0'),
    );
    await http.runWithClient(
      () => service!.installFromGitHubBranch('acme/plugin'),
      () => github.client,
    );
    github.commit = 'second';
    github.branchArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'reviewed',
    );
    expect(
      (await check(automatic: false, github: github)).results.single.status,
      RemoteUpdateStatus.pendingApproval,
    );
    github.branchArchive = pluginArchive(
      version: '1.1.0',
      permissions: const ['log', 'api'],
      marker: 'changed',
    );

    await expectLater(
      http.runWithClient(
        () => service!.approvePendingUpdate(id),
        () => github.client,
      ),
      throwsA(isA<PluginApprovalRequiredException>()),
    );
    expect(loader!.getPluginManifest(id)?.version, '1.0.0');
    expect(service!.sourceFor(id)?.pendingUpdate?.commit, 'second');

    await http.runWithClient(
      () => service!.approvePendingUpdate(id),
      () => github.client,
    );
    expect(loader!.getPluginManifest(id)?.version, '1.1.0');
    expect(installedCode(id), contains('changed'));
    expect(service!.sourceFor(id)?.pendingUpdate, isNull);
  });
}
