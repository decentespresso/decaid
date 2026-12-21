import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';

import 'helpers/mock_settings_service.dart';

const _sourcesAsset = 'skin_sources.json';
const _bundledManifestAsset = 'assets/bundled_skins/manifest.json';

const _configuredSources = [
  {'type': 'github_release', 'repo': 'acme/release-skin', 'skinId': 'alpha'},
];

Uint8List _skinZip({
  required String id,
  required String version,
  required String html,
}) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        '$id/skin-manifest.json',
        jsonEncode({'id': id, 'name': id, 'version': version}),
      ),
    )
    ..addFile(ArchiveFile.string('$id/index.html', '<html>$html</html>'));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void _seedArchivePackage(Directory root, String skinId, Uint8List bytes) {
  final prefix = '$skinId/';
  for (final entry in ZipDecoder().decodeBytes(bytes).files) {
    if (!entry.isFile) continue;
    final relative = entry.name.startsWith(prefix)
        ? entry.name.substring(prefix.length)
        : entry.name;
    final file = File(p.joinAll([root.path, skinId, ...relative.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(entry.content as List<int>);
  }
}

Map<String, String> _snapshot(Directory directory) {
  if (!directory.existsSync()) return const {};
  final entries = <String, String>{};
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File) continue;
    final stat = entity.statSync();
    entries[p.relative(entity.path, from: directory.path)] =
        '${stat.size}|${stat.modified.microsecondsSinceEpoch}|'
        '${base64Encode(entity.readAsBytesSync())}';
  }
  return entries;
}

final class _Package {
  _Package({
    required this.tag,
    required this.id,
    required this.version,
    required this.html,
  });

  final String tag;
  final String id;
  final String version;
  final String html;
}

final class _RemotePackages {
  final Map<String, _Package> releases = {};

  MockClient get client => MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    final url = request.url.toString();
    final api = RegExp(
      r'^https://api\.github\.com/repos/([^/]+)/([^/]+)/releases/latest$',
    ).firstMatch(url);
    if (api != null) {
      final package = releases[_repoKey(api.group(1)!, api.group(2)!)];
      if (package == null) return http.Response('not found', 404);
      final repo = '${api.group(1)}/${api.group(2)}';
      return http.Response(
        jsonEncode({
          'tag_name': package.tag,
          'name': '${package.id} ${package.tag}',
          'published_at': '2026-01-01T00:00:00Z',
          'assets': [
            {
              'name': 'skin.zip',
              'browser_download_url':
                  'https://github.com/$repo/releases/download/'
                  '${package.tag}/skin.zip',
              'size': 1234,
            },
          ],
        }),
        200,
      );
    }

    final asset = RegExp(
      r'^https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/(.+)$',
    ).firstMatch(url);
    if (asset != null) {
      final package = releases[_repoKey(asset.group(1)!, asset.group(2)!)];
      if (package == null) return http.Response('not found', 404);
      return http.Response.bytes(
        _skinZip(id: package.id, version: package.version, html: package.html),
        200,
      );
    }

    return http.Response('not found: $url', 404);
  }

  static String _repoKey(String owner, String repo) =>
      '${owner.toLowerCase()}/${repo.toLowerCase()}';
}

final class _Stack {
  _Stack({required this.storage, required this.server})
    : base = 'http://127.0.0.1:${server.port}';

  final WebUIStorage storage;
  final HttpServer server;
  final String base;

  Future<void> close() => server.close(force: true);
}

final class _RestResponse {
  const _RestResponse(this.statusCode, this.body);

  final int statusCode;
  final Object? body;

  String get errorText => jsonEncode(body);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;
  late Directory tempRoot;
  late Directory webUIDir;
  late List<Map<String, dynamic>> configuredSources;
  late List<String> bundledAssetSkinIds;
  late Map<String, Uint8List> bundledAssetArchives;

  setUp(() {
    HttpOverrides.global = null;
    tmpRoot = Directory.systemTemp.createTempSync('decaid_cross_source_rest');
    tempRoot = Directory('${tmpRoot.path}/tmp')..createSync();
    webUIDir = Directory('${tmpRoot.path}/web-ui');
    configuredSources = [..._configuredSources];
    bundledAssetSkinIds = <String>[];
    bundledAssetArchives = <String, Uint8List>{};
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = const StringCodec().decodeMessage(message);
          final archive = bundledAssetArchives[key];
          if (archive != null) return ByteData.sublistView(archive);
          final Object? payload;
          switch (key) {
            case _sourcesAsset:
              payload = configuredSources;
            case _bundledManifestAsset:
              payload = bundledAssetSkinIds;
            default:
              payload = null;
          }
          if (payload == null) return null;
          return ByteData.sublistView(
            Uint8List.fromList(utf8.encode(jsonEncode(payload))),
          );
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempRoot.path,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    rootBundle.evict(_sourcesAsset);
    rootBundle.evict(_bundledManifestAsset);
    if (tmpRoot.existsSync()) tmpRoot.deleteSync(recursive: true);
  });

  String sanitize(String text) => text
      .replaceAll(webUIDir.path, '<webui>')
      .replaceAll(tempRoot.path, '<tmp>')
      .replaceAll(tmpRoot.path, '<tmp>');

  Object? sanitizeJson(Object? value) {
    if (value is String) return sanitize(value);
    if (value is List) return value.map(sanitizeJson).toList();
    if (value is Map) {
      return {
        for (final entry in value.entries)
          '${entry.key}': sanitizeJson(entry.value),
      };
    }
    return value;
  }

  void printTrace(List<Map<String, dynamic>> trace) {
    // ignore: avoid_print
    print(
      'REST TRACE (sanitized)\n${const JsonEncoder.withIndent('  ').convert(sanitizeJson(trace))}',
    );
  }

  Future<_RestResponse> request(
    http.Client client,
    String method,
    String url, {
    Object? body,
    List<Map<String, dynamic>>? trace,
  }) async {
    final message = http.Request(method, Uri.parse(url));
    if (body != null) {
      message.headers['content-type'] = 'application/json';
      message.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(await client.send(message));
    final decoded = response.body.isEmpty ? null : jsonDecode(response.body);
    trace?.add({
      'request': {'method': method, 'url': sanitize(url), 'body': body},
      'response': {'status': response.statusCode, 'body': decoded},
    });
    return _RestResponse(response.statusCode, decoded);
  }

  Future<_Stack> startStack({
    required WebUIStorage storage,
    required Directory root,
  }) async {
    final app = Router().plus;
    WebUIHandler(storage: storage, service: WebUIService()).addRoutes(app);
    final server = await shelf_io.serve(
      app.call,
      InternetAddress.loopbackIPv4,
      0,
    );
    return _Stack(storage: storage, server: server);
  }

  test('REST rejects a same-id fork from another source, keeps the original '
      'selection and files, and keeps removal protection', () async {
    final remote = _RemotePackages();
    remote.releases['acme/release-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'original-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());

    await http.runWithClient(() async {
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: webUIDir,
      );
      await storage.initialize(downloadRemote: true);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });

      expect(
        storage.getSkin('alpha')!.isBundled,
        isTrue,
        reason: 'the configured release installs the remotely bundled original',
      );

      final selected = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'alpha'},
        trace: trace,
      );
      expect(selected.statusCode, 200);

      remote.releases['acme/fork-skin'] = _Package(
        tag: 'v9.0.0',
        id: 'alpha',
        version: '9.0.0',
        html: 'fork-9',
      );

      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/fork-skin'},
        trace: trace,
      );
      expect(
        install.statusCode,
        isNot(200),
        reason:
            'the fork install is rejected instead of replacing the original',
      );
      expect(
        install.errorText,
        allOf(
          contains('alpha'),
          contains('acme/release-skin'),
          contains('acme/fork-skin'),
        ),
        reason: 'the manual conflict error names the skin id and both sources',
      );

      final original = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(original.statusCode, 200);
      final originalSkin = original.body! as Map<String, dynamic>;
      expect(originalSkin['version'], '1.0.0');
      expect(originalSkin['isBundled'], isTrue);
      expect(
        (originalSkin['reaMetadata'] as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/release-skin@v1.0.0',
        reason: 'the original keeps its files and source metadata',
      );

      final defaultSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultSkin.statusCode, 200);
      expect((defaultSkin.body! as Map<String, dynamic>)['id'], 'alpha');

      final list = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins',
        trace: trace,
      );
      expect(list.statusCode, 200);
      expect((list.body! as List).map((skin) => (skin as Map)['id']), [
        'alpha',
      ], reason: 'the rejected fork installs no second skin');

      final removal = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(
        removal.statusCode,
        403,
        reason: 'the remotely bundled original stays removal protected',
      );
      final stillThere = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(stillThere.statusCode, 200);
      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>original-1</html>',
      );
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });

  test('a user-installed fork keeps its selection and own updates while the '
      'canonical bundled install reports a REST conflict', () async {
    configuredSources = [
      ..._configuredSources,
      {'type': 'github_release', 'repo': 'acme/other-skin', 'skinId': 'gamma'},
    ];
    final remote = _RemotePackages();
    remote.releases['acme/fork-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'fork-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());

    await http.runWithClient(() async {
      final forkStorage = WebUIStorage(settings, webUIDir: webUIDir);
      await forkStorage.initialize(downloadRemote: false);
      final forkStack = await startStack(storage: forkStorage, root: webUIDir);
      addTearDown(() async {
        await forkStack.close();
        restClient.close();
      });

      final forkInstall = await request(
        restClient,
        'POST',
        '${forkStack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/fork-skin'},
        trace: trace,
      );
      expect(forkInstall.statusCode, 200);
      expect(forkStorage.getSkin('alpha')!.isBundled, isFalse);
      final selected = await request(
        restClient,
        'PUT',
        '${forkStack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'alpha'},
        trace: trace,
      );
      expect(selected.statusCode, 200);
      await forkStack.close();

      remote.releases['acme/release-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'alpha',
        version: '2.0.0',
        html: 'canonical-2',
      );
      remote.releases['acme/other-skin'] = _Package(
        tag: 'v1.0.0',
        id: 'gamma',
        version: '1.0.0',
        html: 'gamma-1',
      );

      final storage = WebUIStorage(settings, webUIDir: webUIDir);
      await storage.initialize(downloadRemote: true);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(stack.close);

      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>fork-1</html>',
        reason: 'startup keeps the fork files instead of the canonical package',
      );
      expect(
        storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
        'github_release:acme/fork-skin@v1.0.0',
        reason: 'startup keeps the fork source metadata',
      );
      expect(
        storage.getSkin('alpha')!.isBundled,
        isFalse,
        reason: 'startup does not mark the user-installed fork as bundled',
      );
      expect(
        storage.getSkin('gamma')!.isBundled,
        isTrue,
        reason: 'the unrelated bundled skin installs at startup',
      );

      remote.releases['acme/fork-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'alpha',
        version: '2.0.0',
        html: 'fork-2',
      );
      remote.releases['acme/other-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'gamma',
        version: '2.0.0',
        html: 'gamma-2',
      );

      final update = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      final results = (update.body! as Map<String, dynamic>)['results'] as List;
      Map<String, dynamic> resultFor(String item) => results
          .cast<Map<String, dynamic>>()
          .singleWhere((result) => result['item'] == item);

      final canonical = resultFor('acme/release-skin');
      expect(
        canonical['status'],
        'failed',
        reason:
            'the canonical bundled install reports a conflict instead of '
            'overwriting the fork',
      );
      expect(
        jsonEncode(canonical),
        allOf(
          contains('alpha'),
          contains('acme/fork-skin'),
          contains('acme/release-skin'),
        ),
        reason: 'the reported conflict names the skin id and both sources',
      );
      expect(
        resultFor('alpha')['status'],
        'updated',
        reason: 'the fork still updates from its own source',
      );
      expect(
        resultFor('acme/other-skin')['status'],
        'updated',
        reason: 'an unrelated bundled skin updates normally',
      );

      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>fork-2</html>',
        reason: 'the fork update changes only its own files',
      );
      expect(storage.getSkin('alpha')!.version, '2.0.0');
      expect(
        storage.getSkin('alpha')!.reaMetadata!.sourceUrl,
        'github_release:acme/fork-skin@v2.0.0',
      );
      expect(storage.getSkin('alpha')!.isBundled, isFalse);
      expect(storage.getSkin('gamma')!.version, '2.0.0');

      final defaultSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultSkin.statusCode, 200);
      expect(
        (defaultSkin.body! as Map<String, dynamic>)['id'],
        'alpha',
        reason: 'the fork retains selection after the canonical conflict',
      );

      final removal = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(
        removal.statusCode,
        200,
        reason: 'the user-installed fork remains removable',
      );
      expect(Directory('${webUIDir.path}/alpha').existsSync(), isFalse);
      expect(storage.getSkin('alpha'), isNull);
      expect(
        Directory('${webUIDir.path}/gamma').existsSync(),
        isTrue,
        reason: 'the bundled skin is untouched by the fork removal',
      );
    }, () => remote.client);

    printTrace(trace);
  });

  test('a local copy without recovery proof keeps its files, selection and '
      'removability while the canonical source is refused, and the explicit '
      'removal lets it install', () async {
    final remote = _RemotePackages();
    remote.releases['acme/release-skin'] = _Package(
      tag: 'v2.0.0',
      id: 'alpha',
      version: '2.0.0',
      html: 'canonical-2',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());
    final localDirectory = Directory('${webUIDir.path}/alpha')
      ..createSync(recursive: true);
    File('${localDirectory.path}/skin-manifest.json').writeAsStringSync(
      jsonEncode({'id': 'alpha', 'name': 'alpha', 'version': '0.9.0'}),
    );
    File('${localDirectory.path}/index.html')
        .writeAsStringSync('<html>local-detached-0.9</html>');

    await http.runWithClient(() async {
      final storage = WebUIStorage(settings, webUIDir: webUIDir);
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });
      final selected = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'alpha'},
        trace: trace,
      );
      expect(selected.statusCode, 200);
      await stack.close();

      final restarted = WebUIStorage(settings, webUIDir: webUIDir);
      await restarted.initialize(downloadRemote: true);
      final restartedStack = await startStack(
        storage: restarted,
        root: webUIDir,
      );
      addTearDown(restartedStack.close);

      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>local-detached-0.9</html>',
        reason:
            'startup reports the canonical conflict instead of replacing the '
            'local copy that carries no recovery proof',
      );
      final metadataFile = File('${webUIDir.path}/.rea_metadata.json');
      expect(
        metadataFile.existsSync() ? metadataFile.readAsStringSync() : '{}',
        isNot(contains('acme/release-skin')),
        reason: 'the refused source records nothing for the local copy',
      );

      final local = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(local.statusCode, 200);
      final localSkin = local.body! as Map<String, dynamic>;
      expect(localSkin['version'], '0.9.0');
      expect(localSkin['isBundled'], isFalse);

      final defaultSkin = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultSkin.statusCode, 200);
      expect(
        (defaultSkin.body! as Map<String, dynamic>)['id'],
        'alpha',
        reason: 'the refused install keeps the existing selection',
      );

      final update = await request(
        restClient,
        'POST',
        '${restartedStack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      final results = (update.body! as Map<String, dynamic>)['results'] as List;
      expect(
        jsonEncode(results),
        allOf(
          contains('alpha'),
          contains('acme/release-skin'),
          contains('local package that this app does not track'),
        ),
        reason:
            'the canonical source reports a conflict that names the skin id, '
            'the source and the untracked local copy',
      );
      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>local-detached-0.9</html>',
        reason: 'the failed update check leaves the local copy in place',
      );

      final manual = await request(
        restClient,
        'POST',
        '${restartedStack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/release-skin'},
        trace: trace,
      );
      expect(
        manual.statusCode,
        500,
        reason:
            'the manual install carries recovery permission but this copy has '
            'no proof, so it reports the same conflict',
      );
      expect(
        manual.errorText,
        allOf(
          contains('alpha'),
          contains('acme/release-skin'),
          contains('local package that this app does not track'),
        ),
        reason:
            'the refused manual install names the id, the source and the '
            'untracked local copy',
      );
      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>local-detached-0.9</html>',
        reason: 'the refused manual install leaves the local files in place',
      );
      expect(
        metadataFile.existsSync() ? metadataFile.readAsStringSync() : '{}',
        isNot(contains('acme/release-skin')),
        reason: 'the refused manual install records nothing for the local copy',
      );
      expect(
        settings.defaultSkinId,
        'alpha',
        reason: 'the refused manual install keeps the existing selection',
      );

      final removal = await request(
        restClient,
        'DELETE',
        '${restartedStack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(
        removal.statusCode,
        200,
        reason: 'the untracked local copy stays ordinarily removable',
      );
      expect(Directory('${webUIDir.path}/alpha').existsSync(), isFalse);

      final install = await request(
        restClient,
        'POST',
        '${restartedStack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/release-skin'},
        trace: trace,
      );
      expect(
        install.statusCode,
        200,
        reason: 'the canonical source installs after the explicit removal',
      );
      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>canonical-2</html>',
      );
      expect(
        restarted.getSkin('alpha')!.isBundled,
        isFalse,
        reason:
            'the explicit install records the canonical source and stays an '
            'ordinary removable installation',
      );
      expect(
        restarted.getSkin('alpha')!.reaMetadata!.sourceUrl,
        'github_release:acme/release-skin@v2.0.0',
      );
      final installedDefault = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(installedDefault.statusCode, 200);
      expect(
        (installedDefault.body! as Map<String, dynamic>)['id'],
        'alpha',
        reason: 'the reinstalled skin is selected again',
      );
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });

  test('REST recognises a genuinely installed package whose bundled archive is '
      'named after its repository, protects it at offline startup, serves the '
      'canonical update, refuses the same-id fork and keeps selection and '
      'removal protection', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/streamline-release',
        'skinId': 'streamline.js',
      },
    ];
    bundledAssetSkinIds = ['streamline-js'];
    final assetArchive = _skinZip(
      id: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] =
        assetArchive;
    _seedArchivePackage(webUIDir, 'streamline.js', assetArchive);
    final installedFiles = _snapshot(
      Directory('${webUIDir.path}/streamline.js'),
    );
    final remote = _RemotePackages();
    remote.releases['acme/streamline-release'] = _Package(
      tag: 'v1.0.0',
      id: 'streamline.js',
      version: '1.0.0',
      html: 'canonical-1',
    );
    remote.releases['acme/streamline-fork'] = _Package(
      tag: 'v9.0.0',
      id: 'streamline.js',
      version: '9.0.0',
      html: 'fork-9',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());
    await settings.setDefaultSkinId('streamline.js');

    await http.runWithClient(() async {
      final storage = WebUIStorage(settings, webUIDir: webUIDir);
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });

      final protectedSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(protectedSkin.statusCode, 200);
      final protectedBody = protectedSkin.body! as Map<String, dynamic>;
      expect(
        protectedBody['isBundled'],
        isTrue,
        reason:
            'P2-ARCHIVE-STARTUP: offline startup recognises the installed '
            'package whose bundled archive is named after its repository',
      );
      expect(
        protectedBody['reaMetadata'],
        isNull,
        reason: 'the recognised original has no recorded source yet',
      );
      expect(protectedBody['version'], '0.9.0');
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        installedFiles,
        reason: 'startup leaves the recognised installation unchanged',
      );
      expect(
        Directory('${webUIDir.path}/streamline-js').existsSync(),
        isFalse,
        reason: 'the repository name of the archive is not a skin id',
      );
      final defaultBefore = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultBefore.statusCode, 200);
      expect(
        (defaultBefore.body! as Map<String, dynamic>)['id'],
        'streamline.js',
      );
      final protectedRemoval = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(
        protectedRemoval.statusCode,
        403,
        reason:
            'the recognised original is removal protected before any '
            'canonical request',
      );

      final update = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      final results = (update.body! as Map<String, dynamic>)['results'] as List;
      final canonical = results.cast<Map<String, dynamic>>().singleWhere(
        (result) => result['item'] == 'acme/streamline-release',
      );
      expect(
        canonical['status'],
        'updated',
        reason:
            'the configured publisher updates the installation recognised '
            'from its repository-named archive',
      );
      expect(
        File('${webUIDir.path}/streamline.js/index.html').readAsStringSync(),
        '<html>canonical-1</html>',
      );
      final canonicalFiles = _snapshot(
        Directory('${webUIDir.path}/streamline.js'),
      );
      final canonicalSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(canonicalSkin.statusCode, 200);
      final canonicalBody = canonicalSkin.body! as Map<String, dynamic>;
      expect(canonicalBody['version'], '1.0.0');
      expect(canonicalBody['isBundled'], isTrue);
      expect(
        (canonicalBody['reaMetadata'] as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/streamline-release@v1.0.0',
      );

      final fork = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/streamline-fork'},
        trace: trace,
      );
      expect(
        fork.statusCode,
        isNot(200),
        reason:
            'the same-id fork is rejected instead of replacing the original',
      );
      expect(
        fork.errorText,
        allOf(
          contains('streamline.js'),
          contains('acme/streamline-release'),
          contains('acme/streamline-fork'),
        ),
        reason: 'the conflict names the skin id and both sources',
      );
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        canonicalFiles,
        reason: 'the rejected fork leaves the original files unchanged',
      );

      final defaultAfter = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultAfter.statusCode, 200);
      expect(
        (defaultAfter.body! as Map<String, dynamic>)['id'],
        'streamline.js',
        reason: 'the rejected fork keeps the selection',
      );
      final removal = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(
        removal.statusCode,
        403,
        reason: 'the original stays removal protected after the rejection',
      );
      expect(
        File('${webUIDir.path}/streamline.js/index.html').readAsStringSync(),
        '<html>canonical-1</html>',
      );
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });
}
