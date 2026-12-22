import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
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

void _seedLocalSkin(
  Directory root,
  String id, {
  String? directory,
  String version = '0.9.0',
  String? html,
}) {
  final skinDirectory = Directory('${root.path}/${directory ?? id}')
    ..createSync(recursive: true);
  File(
    '${skinDirectory.path}/skin-manifest.json',
  ).writeAsStringSync(jsonEncode({'id': id, 'name': id, 'version': version}));
  File('${skinDirectory.path}/index.html')
      .writeAsStringSync('<html>${html ?? id}</html>');
}

Map<String, dynamic> _readMetadata(Directory root) {
  final file = File('${root.path}/.rea_metadata.json');
  if (!file.existsSync()) return const {};
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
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
  final Map<String, _Package> branches = {};
  final Map<String, _Package> urls = {};
  final Map<String, int> failures = {};
  final Map<String, Object> thrownErrors = {};

  MockClient get client => MockClient(_handle);

  int? _failureFor(String url, String key) => failures[url] ?? failures[key];

  Future<http.Response> _handle(http.Request request) async {
    final url = request.url.toString();

    final thrown = thrownErrors[url];
    if (thrown != null) throw thrown;

    final direct = urls[url];
    if (direct != null) {
      if (request.method == 'HEAD') {
        return http.Response('', 200);
      }
      final failure = _failureFor(url, url);
      if (failure != null) return http.Response('failed', failure);
      return http.Response.bytes(
        _skinZip(id: direct.id, version: direct.version, html: direct.html),
        200,
      );
    }

    final api = RegExp(
      r'^https://api\.github\.com/repos/([^/]+)/([^/]+)/releases/latest$',
    ).firstMatch(url);
    if (api != null) {
      final key = _repoKey(api.group(1)!, api.group(2)!);
      final package = releases[key];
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
      final key = _repoKey(asset.group(1)!, asset.group(2)!);
      final package = releases[key];
      if (package == null) return http.Response('not found', 404);
      final failure = _failureFor(url, key);
      if (failure != null) return http.Response('failed', failure);
      return http.Response.bytes(
        _skinZip(id: package.id, version: package.version, html: package.html),
        200,
      );
    }

    final archive = RegExp(
      r'^https://github\.com/([^/]+)/([^/]+)/archive/refs/heads/(.+)\.zip$',
    ).firstMatch(url);
    if (archive != null) {
      final key =
          '${_repoKey(archive.group(1)!, archive.group(2)!)}'
          '@${archive.group(3)!}';
      final package = branches[key];
      if (package == null) return http.Response('not found', 404);
      if (request.method == 'HEAD') return http.Response('', 200);
      final failure = _failureFor(url, key);
      if (failure != null) return http.Response('failed', failure);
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

  Map<String, dynamic> get map => body as Map<String, dynamic>;

  List<dynamic> get list => body as List<dynamic>;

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
    configuredSources = <Map<String, dynamic>>[];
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
    final text = response.body;
    Object? decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        decoded = text;
      }
    }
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

  Map<String, dynamic> resultFor(_RestResponse update, String item) {
    final results = (update.map['results'] as List)
        .cast<Map<String, dynamic>>();
    return results.singleWhere((result) => result['item'] == item);
  }

  test('a remotely bundled original and a same-id fork coexist through REST '
      'selection, cross-skin assets, fork updates, restart, removal and '
      'fallback', () async {
    configuredSources = [
      {
        'type': 'github_release',
        'repo': 'acme/release-skin',
        'skinId': 'alpha',
      },
    ];
    final remote = _RemotePackages();
    remote.releases['acme/release-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'original-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());

    await http.runWithClient(() async {
      final storage = WebUIStorage(settings, webUIDir: webUIDir);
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
      final originalFiles = _snapshot(Directory('${webUIDir.path}/alpha'));
      final selectedOriginal = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'alpha'},
        trace: trace,
      );
      expect(selectedOriginal.statusCode, 200);

      remote.releases['acme/fork-skin'] = _Package(
        tag: 'v1.0.0',
        id: 'alpha',
        version: '1.0.0',
        html: 'fork-1',
      );
      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/fork-skin'},
        trace: trace,
      );
      expect(install.statusCode, 200, reason: install.errorText);
      final forkId = install.map['id'] as String;
      expect(forkId, isNot('alpha'));
      expect(install.map['manifestId'], 'alpha');

      final original = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(original.statusCode, 200);
      expect(original.map['id'], 'alpha');
      expect(original.map['manifestId'], 'alpha');
      expect(original.map['version'], '1.0.0');
      expect(original.map['isBundled'], isTrue);
      expect(
        (original.map['reaMetadata'] as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/release-skin@v1.0.0',
      );

      final fork = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/$forkId',
        trace: trace,
      );
      expect(fork.statusCode, 200);
      expect(fork.map['id'], forkId);
      expect(fork.map['manifestId'], 'alpha');
      expect(fork.map['isBundled'], isFalse);
      expect(fork.map['version'], '1.0.0');
      expect(
        (fork.map['reaMetadata'] as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/fork-skin@v1.0.0',
      );
      expect(
        _snapshot(Directory('${webUIDir.path}/alpha')),
        originalFiles,
        reason: 'installing the fork leaves the original files untouched',
      );
      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>original-1</html>',
      );
      expect(
        File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
        '<html>fork-1</html>',
      );

      final list = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins',
        trace: trace,
      );
      expect(list.statusCode, 200);
      final entries = list.list.cast<Map<String, dynamic>>();
      expect(entries.map((skin) => skin['id']), containsAll(['alpha', forkId]));
      expect(
        entries.singleWhere((skin) => skin['id'] == 'alpha')['manifestId'],
        'alpha',
      );
      expect(
        entries.singleWhere((skin) => skin['id'] == forkId)['manifestId'],
        'alpha',
      );

      final defaultAfterInstall = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultAfterInstall.statusCode, 200);
      expect(
        defaultAfterInstall.map['id'],
        'alpha',
        reason: 'installing the fork does not automatically select it',
      );

      final originalAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/alpha/index.html',
        trace: trace,
      );
      expect(originalAsset.statusCode, 200);
      expect(originalAsset.body, '<html>original-1</html>');
      final forkAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/$forkId/index.html',
        trace: trace,
      );
      expect(forkAsset.statusCode, 200);
      expect(forkAsset.body, '<html>fork-1</html>');

      final selectFork = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': forkId},
        trace: trace,
      );
      expect(selectFork.statusCode, 200);
      final defaultFork = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultFork.statusCode, 200);
      expect(defaultFork.map['id'], forkId);
      expect(defaultFork.map['manifestId'], 'alpha');
      expect(defaultFork.map['path'], '${webUIDir.path}/$forkId');

      remote.releases['acme/fork-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'alpha',
        version: '2.0.0',
        html: 'fork-2',
      );
      final update = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      final canonicalResult = resultFor(update, 'acme/release-skin');
      expect(canonicalResult['status'], 'alreadyCurrent');
      expect(canonicalResult['id'], 'alpha');
      expect(canonicalResult['manifestId'], 'alpha');
      final forkResult = resultFor(update, forkId);
      expect(forkResult['status'], 'updated');
      expect(forkResult['id'], forkId);
      expect(forkResult['manifestId'], 'alpha');

      expect(
        File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
        '<html>fork-2</html>',
      );
      expect(
        _snapshot(Directory('${webUIDir.path}/alpha')),
        originalFiles,
        reason: 'updating the fork leaves the original files untouched',
      );
      final originalAfterUpdate = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(originalAfterUpdate.map['version'], '1.0.0');
      expect(originalAfterUpdate.map['isBundled'], isTrue);
      expect(
        (originalAfterUpdate.map['reaMetadata']
            as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/release-skin@v1.0.0',
      );
      final forkAfterUpdate = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/$forkId',
        trace: trace,
      );
      expect(forkAfterUpdate.map['version'], '2.0.0');
      expect(forkAfterUpdate.map['isBundled'], isFalse);

      await stack.close();
      final restarted = WebUIStorage(settings, webUIDir: webUIDir);
      await restarted.initialize(downloadRemote: false);
      final restartedStack = await startStack(
        storage: restarted,
        root: webUIDir,
      );
      addTearDown(restartedStack.close);

      final restartedDefault = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(restartedDefault.statusCode, 200);
      expect(restartedDefault.map['id'], forkId);
      expect(restartedDefault.map['manifestId'], 'alpha');
      final restartedFork = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/$forkId',
        trace: trace,
      );
      expect(restartedFork.statusCode, 200);
      expect(restartedFork.map['version'], '2.0.0');
      expect(
        (restartedFork.map['reaMetadata'] as Map<String, dynamic>)['sourceUrl'],
        'github_release:acme/fork-skin@v2.0.0',
      );
      final restartedOriginal = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(restartedOriginal.statusCode, 200);
      expect(restartedOriginal.map['isBundled'], isTrue);
      expect(restartedOriginal.map['version'], '1.0.0');
      expect(_snapshot(Directory('${webUIDir.path}/alpha')), originalFiles);

      final removal = await request(
        restClient,
        'DELETE',
        '${restartedStack.base}/api/v1/webui/skins/$forkId',
        trace: trace,
      );
      expect(removal.statusCode, 200, reason: 'the fork is removable');
      final fallback = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(fallback.statusCode, 200);
      expect(
        fallback.map['id'],
        'alpha',
        reason: 'removing the selected fork leaves the bundled original',
      );
      expect(fallback.map['manifestId'], 'alpha');
      expect(_snapshot(Directory('${webUIDir.path}/alpha')), originalFiles);
      final protected = await request(
        restClient,
        'DELETE',
        '${restartedStack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(protected.statusCode, 403);

      for (final stale in [
        () => request(
          restClient,
          'GET',
          '${restartedStack.base}/api/v1/webui/skins/$forkId',
          trace: trace,
        ),
        () => request(
          restClient,
          'GET',
          '${restartedStack.base}/api/v1/webui/skin-assets/$forkId/index.html',
          trace: trace,
        ),
        () => request(
          restClient,
          'PUT',
          '${restartedStack.base}/api/v1/webui/skins/default',
          body: {'skinId': forkId},
          trace: trace,
        ),
        () => request(
          restClient,
          'DELETE',
          '${restartedStack.base}/api/v1/webui/skins/$forkId',
          trace: trace,
        ),
      ]) {
        final response = await stale();
        expect(response.statusCode, 404, reason: response.errorText);
      }
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });

  test(
    'a user fork keeps its selection and own update while the configured '
    'original and an unrelated bundled skin install and update beside it',
    () async {
      configuredSources = [
        {
          'type': 'github_release',
          'repo': 'acme/release-skin',
          'skinId': 'alpha',
        },
        {
          'type': 'github_release',
          'repo': 'acme/other-skin',
          'skinId': 'gamma',
        },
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
        final forkStack = await startStack(
          storage: forkStorage,
          root: webUIDir,
        );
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
        expect(forkInstall.statusCode, 200, reason: forkInstall.errorText);
        final forkId = forkInstall.map['id'] as String;
        expect(forkId, isNot('alpha'));
        expect(forkInstall.map['manifestId'], 'alpha');
        expect(forkStorage.getSkin(forkId)!.isBundled, isFalse);
        final selected = await request(
          restClient,
          'PUT',
          '${forkStack.base}/api/v1/webui/skins/default',
          body: {'skinId': forkId},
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
          File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
          '<html>fork-1</html>',
          reason: 'startup keeps the fork files beside the configured original',
        );
        expect(
          storage.getSkin(forkId)!.reaMetadata!.sourceUrl,
          'github_release:acme/fork-skin@v1.0.0',
        );
        expect(storage.getSkin(forkId)!.isBundled, isFalse);
        expect(storage.getSkin('alpha')!.isBundled, isTrue);
        expect(
          File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
          '<html>canonical-2</html>',
        );
        expect(storage.getSkin('gamma')!.isBundled, isTrue);
        expect(storage.defaultSkin!.id, forkId);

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
        final canonical = resultFor(update, 'acme/release-skin');
        expect(canonical['status'], 'alreadyCurrent');
        expect(canonical['id'], 'alpha');
        expect(canonical['manifestId'], 'alpha');
        final fork = resultFor(update, forkId);
        expect(fork['status'], 'updated');
        expect(fork['id'], forkId);
        expect(fork['manifestId'], 'alpha');
        final gamma = resultFor(update, 'acme/other-skin');
        expect(gamma['status'], 'updated');
        expect(gamma['id'], 'gamma');
        expect(gamma['manifestId'], 'gamma');

        expect(
          File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
          '<html>fork-2</html>',
        );
        expect(
          File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
          '<html>canonical-2</html>',
          reason: 'the original copy keeps its own files',
        );
        expect(
          File('${webUIDir.path}/gamma/index.html').readAsStringSync(),
          '<html>gamma-2</html>',
        );
        expect(storage.getSkin(forkId)!.version, '2.0.0');
        expect(storage.getSkin('alpha')!.version, '2.0.0');
        expect(storage.getSkin('gamma')!.version, '2.0.0');
        expect(storage.getSkin('alpha')!.isBundled, isTrue);
        expect(storage.getSkin(forkId)!.isBundled, isFalse);

        final defaultSkin = await request(
          restClient,
          'GET',
          '${stack.base}/api/v1/webui/skins/default',
          trace: trace,
        );
        expect(defaultSkin.statusCode, 200);
        expect(defaultSkin.map['id'], forkId);

        final removal = await request(
          restClient,
          'DELETE',
          '${stack.base}/api/v1/webui/skins/$forkId',
          trace: trace,
        );
        expect(removal.statusCode, 200);
        final fallback = await request(
          restClient,
          'GET',
          '${stack.base}/api/v1/webui/skins/default',
          trace: trace,
        );
        expect(fallback.statusCode, 200);
        expect(fallback.map['id'], 'alpha');
        expect(storage.getSkin('alpha')!.isBundled, isTrue);
        expect(storage.getSkin('gamma')!.isBundled, isTrue);
        expect(
          Directory('${webUIDir.path}/alpha').existsSync(),
          isTrue,
          reason: 'the bundled original is untouched by fork removal',
        );
        expect(
          Directory('${webUIDir.path}/gamma').existsSync(),
          isTrue,
          reason: 'the unrelated bundled skin is untouched by fork removal',
        );
      }, () => remote.client);

      printTrace(trace);
    },
  );

  test('a local detached skin coexists with a same-id remote copy, serves '
      'its own files and falls back when removed', () async {
    _seedLocalSkin(
      webUIDir,
      'alpha',
      version: '0.9.0',
      html: 'local-detached-0.9',
    );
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

      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/release-skin'},
        trace: trace,
      );
      expect(install.statusCode, 200, reason: install.errorText);
      final remoteId = install.map['id'] as String;
      expect(remoteId, isNot('alpha'));
      expect(install.map['manifestId'], 'alpha');

      expect(
        File('${webUIDir.path}/alpha/index.html').readAsStringSync(),
        '<html>local-detached-0.9</html>',
        reason: 'the local copy keeps its files and directory',
      );
      expect(storage.getSkin('alpha')!.reaMetadata, isNull);
      expect(storage.getSkin('alpha')!.version, '0.9.0');
      expect(storage.getSkin(remoteId)!.version, '2.0.0');
      expect(storage.getSkin(remoteId)!.isBundled, isFalse);
      expect(
        storage.getSkin(remoteId)!.reaMetadata!.sourceUrl,
        'github_release:acme/release-skin@v2.0.0',
      );
      final defaultSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultSkin.map['id'], 'alpha');
      expect(
        (defaultSkin.map['reaMetadata']),
        isNull,
        reason: 'the local copy stays selected without source metadata',
      );

      final localAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/alpha/index.html',
        trace: trace,
      );
      expect(localAsset.body, '<html>local-detached-0.9</html>');
      final remoteAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/$remoteId/index.html',
        trace: trace,
      );
      expect(remoteAsset.body, '<html>canonical-2</html>');

      final removal = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/alpha',
        trace: trace,
      );
      expect(
        removal.statusCode,
        200,
        reason: 'the untracked local copy stays ordinarily removable',
      );
      expect(Directory('${webUIDir.path}/alpha').existsSync(), isFalse);
      final fallback = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(fallback.statusCode, 200);
      expect(fallback.map['id'], remoteId);
      expect(
        File('${webUIDir.path}/$remoteId/index.html').readAsStringSync(),
        '<html>canonical-2</html>',
      );
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });

  test('explicit adoption through release, branch and URL routes retains the '
      'target id, selection and subsequent updates', () async {
    _seedLocalSkin(
      webUIDir,
      'release-orphan',
      version: '0.1.0',
      html: 'local-release',
    );
    _seedLocalSkin(
      webUIDir,
      'branch-orphan',
      version: '0.1.0',
      html: 'local-branch',
    );
    _seedLocalSkin(webUIDir, 'url-orphan', version: '0.1.0', html: 'local-url');
    final remote = _RemotePackages();
    remote.urls['https://skins.example.test/adopt-url.zip'] = _Package(
      tag: 'latest',
      id: 'url-orphan',
      version: '1.0.0',
      html: 'adopted-url-1',
    );
    remote.branches['acme/adopt-branch@dist'] = _Package(
      tag: 'dist',
      id: 'branch-orphan',
      version: '1.0.0',
      html: 'adopted-branch-1',
    );
    remote.releases['acme/adopt-release'] = _Package(
      tag: 'v1.0.0',
      id: 'release-orphan',
      version: '1.0.0',
      html: 'adopted-release-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());

    await http.runWithClient(() async {
      final storage = WebUIStorage(settings, webUIDir: webUIDir);
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });

      await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'release-orphan'},
        trace: trace,
      );
      final releasePaths = {
        'release-orphan': storage.getSkin('release-orphan')!.path,
        'branch-orphan': storage.getSkin('branch-orphan')!.path,
        'url-orphan': storage.getSkin('url-orphan')!.path,
      };

      final releaseAdopt = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {
          'repo': 'acme/adopt-release',
          'adoptInstallationId': 'release-orphan',
        },
        trace: trace,
      );
      expect(releaseAdopt.statusCode, 200, reason: releaseAdopt.errorText);
      expect(releaseAdopt.map['id'], 'release-orphan');
      expect(releaseAdopt.map['manifestId'], 'release-orphan');
      expect(
        storage.getSkin('release-orphan')!.path,
        releasePaths['release-orphan'],
      );
      expect(settings.defaultSkinId, 'release-orphan');
      expect(
        File('${webUIDir.path}/release-orphan/index.html').readAsStringSync(),
        '<html>adopted-release-1</html>',
      );
      expect(
        storage.getSkin('release-orphan')!.reaMetadata!.sourceUrl,
        'github_release:acme/adopt-release@v1.0.0',
      );

      await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'branch-orphan'},
        trace: trace,
      );
      final branchAdopt = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-branch',
        body: {
          'repo': 'acme/adopt-branch',
          'branch': 'dist',
          'adoptInstallationId': 'branch-orphan',
        },
        trace: trace,
      );
      expect(branchAdopt.statusCode, 200, reason: branchAdopt.errorText);
      expect(branchAdopt.map['id'], 'branch-orphan');
      expect(branchAdopt.map['manifestId'], 'branch-orphan');
      expect(
        storage.getSkin('branch-orphan')!.path,
        releasePaths['branch-orphan'],
      );
      expect(settings.defaultSkinId, 'branch-orphan');
      expect(
        File('${webUIDir.path}/branch-orphan/index.html').readAsStringSync(),
        '<html>adopted-branch-1</html>',
      );
      expect(
        storage.getSkin('branch-orphan')!.reaMetadata!.sourceUrl,
        'github_branch:acme/adopt-branch@dist',
      );

      await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'url-orphan'},
        trace: trace,
      );
      final urlAdopt = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/url',
        body: {
          'url': 'https://skins.example.test/adopt-url.zip',
          'adoptInstallationId': 'url-orphan',
        },
        trace: trace,
      );
      expect(urlAdopt.statusCode, 200, reason: urlAdopt.errorText);
      expect(urlAdopt.map['id'], 'url-orphan');
      expect(urlAdopt.map['manifestId'], 'url-orphan');
      expect(storage.getSkin('url-orphan')!.path, releasePaths['url-orphan']);
      expect(settings.defaultSkinId, 'url-orphan');
      expect(
        File('${webUIDir.path}/url-orphan/index.html').readAsStringSync(),
        '<html>adopted-url-1</html>',
      );
      expect(
        storage.getSkin('url-orphan')!.reaMetadata!.sourceUrl,
        'https://skins.example.test/adopt-url.zip',
      );

      remote.releases['acme/adopt-release'] = _Package(
        tag: 'v2.0.0',
        id: 'release-orphan',
        version: '2.0.0',
        html: 'adopted-release-2',
      );
      remote.branches['acme/adopt-branch@dist'] = _Package(
        tag: 'dist',
        id: 'branch-orphan',
        version: '2.0.0',
        html: 'adopted-branch-2',
      );
      remote.urls['https://skins.example.test/adopt-url.zip'] = _Package(
        tag: 'latest',
        id: 'url-orphan',
        version: '2.0.0',
        html: 'adopted-url-2',
      );
      final update = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      for (final entry in {
        'release-orphan': 'adopted-release-2',
        'branch-orphan': 'adopted-branch-2',
        'url-orphan': 'adopted-url-2',
      }.entries) {
        final id = entry.key;
        final result = resultFor(update, id);
        expect(result['status'], 'updated');
        expect(result['id'], id);
        expect(result['manifestId'], id);
        expect(storage.getSkin(id)!.path, releasePaths[id]);
        expect(storage.getSkin(id)!.version, '2.0.0');
        expect(
          File('${webUIDir.path}/$id/index.html').readAsStringSync(),
          '<html>${entry.value}</html>',
          reason: 'the adopted copy updates in place',
        );
      }
      expect(settings.defaultSkinId, 'url-orphan');
      expect(storage.defaultSkin!.id, 'url-orphan');
    }, () => remote.client);

    printTrace(trace);
  });

  test('failed, mismatched, claimed, stale and invalid adoptions preserve the '
      'local installation through REST', () async {
    _seedLocalSkin(webUIDir, 'orphan', version: '0.3.0', html: 'orphan-local');
    final remote = _RemotePackages();
    remote.releases['acme/adopt-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'orphan',
      version: '1.0.0',
      html: 'adopted-1',
    );
    remote.releases['acme/wrong-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'different',
      version: '1.0.0',
      html: 'different-1',
    );
    remote.releases['acme/claim-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'other',
      version: '1.0.0',
      html: 'other-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());

    await http.runWithClient(() async {
      final storage = WebUIStorage(settings, webUIDir: webUIDir);
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });
      await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'orphan'},
        trace: trace,
      );
      final localFiles = _snapshot(Directory('${webUIDir.path}/orphan'));
      final localManifest = File('${webUIDir.path}/orphan/skin-manifest.json')
          .readAsStringSync();

      for (final invalid in [
        (
          '/api/v1/webui/skins/install/github-release',
          {'repo': 'acme/adopt-skin', 'adoptInstallationId': '../escape'},
        ),
        (
          '/api/v1/webui/skins/install/github-branch',
          {
            'repo': 'acme/adopt-skin',
            'branch': 'main',
            'adoptInstallationId': 'a/b',
          },
        ),
        (
          '/api/v1/webui/skins/install/url',
          {
            'url': 'https://skins.example.test/adopt.zip',
            'adoptInstallationId': 7,
          },
        ),
      ]) {
        final invalidResponse = await request(
          restClient,
          'POST',
          '${stack.base}${invalid.$1}',
          body: invalid.$2,
          trace: trace,
        );
        expect(
          invalidResponse.statusCode,
          400,
          reason: invalidResponse.errorText,
        );
        expect(_snapshot(Directory('${webUIDir.path}/orphan')), localFiles);
        expect(storage.getSkin('orphan')!.reaMetadata, isNull);
      }

      final assetUrl =
          'https://github.com/acme/adopt-skin/releases/download/v1.0.0/'
          'skin.zip';
      remote.failures[assetUrl] = 500;
      final failedDownload = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/adopt-skin', 'adoptInstallationId': 'orphan'},
        trace: trace,
      );
      expect(failedDownload.statusCode, isNot(200));
      expect(_snapshot(Directory('${webUIDir.path}/orphan')), localFiles);
      expect(storage.getSkin('orphan')!.reaMetadata, isNull);
      expect(settings.defaultSkinId, 'orphan');
      remote.failures.clear();

      final mismatch = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/wrong-skin', 'adoptInstallationId': 'orphan'},
        trace: trace,
      );
      expect(mismatch.statusCode, isNot(200));
      expect(
        mismatch.errorText,
        allOf(contains('orphan'), contains('different')),
        reason: 'the rejected adoption names both declared ids',
      );
      expect(_snapshot(Directory('${webUIDir.path}/orphan')), localFiles);
      expect(
        File('${webUIDir.path}/orphan/skin-manifest.json').readAsStringSync(),
        localManifest,
      );
      expect(storage.getSkin('orphan')!.reaMetadata, isNull);

      final claimInstall = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/claim-skin'},
        trace: trace,
      );
      expect(claimInstall.statusCode, 200, reason: claimInstall.errorText);
      final otherId = claimInstall.map['id'] as String;
      remote.releases['acme/claim-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'orphan',
        version: '2.0.0',
        html: 'claimed-orphan',
      );
      final claimed = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/claim-skin', 'adoptInstallationId': 'orphan'},
        trace: trace,
      );
      expect(claimed.statusCode, isNot(200));
      expect(claimed.errorText, contains('already associated'));
      expect(claimed.errorText, contains(otherId));
      expect(_snapshot(Directory('${webUIDir.path}/orphan')), localFiles);
      expect(storage.getSkin('orphan')!.reaMetadata, isNull);
      expect(storage.getSkin(otherId)!.version, '1.0.0');

      final missing = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/adopt-skin', 'adoptInstallationId': 'absent-id'},
        trace: trace,
      );
      expect(missing.statusCode, isNot(200));
      expect(missing.errorText, contains('Skin not found: absent-id'));
      expect(_snapshot(Directory('${webUIDir.path}/orphan')), localFiles);
      expect(storage.getSkin('orphan')!.reaMetadata, isNull);
      expect(settings.defaultSkinId, 'orphan');
      expect(_readMetadata(webUIDir).containsKey('orphan'), isFalse);
    }, () => remote.client);

    printTrace(trace);
  });

  test('a different manifest id from an associated source is rejected through '
      'REST without changing the installation', () async {
    final remote = _RemotePackages();
    remote.releases['acme/one-skin'] = _Package(
      tag: 'v1.0.0',
      id: 'alpha',
      version: '1.0.0',
      html: 'alpha-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());

    await http.runWithClient(() async {
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: webUIDir,
      );
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });

      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/one-skin'},
        trace: trace,
      );
      expect(install.statusCode, 200, reason: install.errorText);
      final installedId = install.map['id'] as String;
      expect(installedId, isNot('alpha'));
      expect(install.map['manifestId'], 'alpha');
      final alphaFiles = _snapshot(Directory('${webUIDir.path}/$installedId'));
      final alphaMetadata = _readMetadata(webUIDir)[installedId];

      remote.releases['acme/one-skin'] = _Package(
        tag: 'v2.0.0',
        id: 'beta',
        version: '2.0.0',
        html: 'beta-2',
      );
      final rejected = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/one-skin'},
        trace: trace,
      );
      expect(rejected.statusCode, isNot(200));
      expect(
        rejected.errorText,
        allOf(contains('alpha'), contains('beta'), contains('acme/one-skin')),
      );
      expect(_snapshot(Directory('${webUIDir.path}/$installedId')), alphaFiles);
      expect(_readMetadata(webUIDir)[installedId], alphaMetadata);
      final list = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins',
        trace: trace,
      );
      expect(list.list, hasLength(1));
      expect((list.list.single as Map<String, dynamic>)['id'], installedId);
      expect((list.list.single as Map<String, dynamic>)['version'], '1.0.0');
      final defaultSkin = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(defaultSkin.map['id'], installedId);

      remote.releases['acme/one-skin'] = _Package(
        tag: 'v3.0.0',
        id: 'alpha',
        version: '3.0.0',
        html: 'alpha-3',
      );
      final sameId = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/one-skin'},
        trace: trace,
      );
      expect(sameId.statusCode, 200, reason: sameId.errorText);
      expect(sameId.map['id'], installedId);
      expect(sameId.map['manifestId'], 'alpha');
      expect(storage.getSkin(installedId)!.version, '3.0.0');
      expect(list.list, hasLength(1));
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });

  test('URL query secrets stay out of URL install logs and errors', () async {
    const secretUrl =
        'https://skins.example.test/secret-skin.zip?token=super-secret-token';
    final remote = _RemotePackages();
    remote.urls[secretUrl] = _Package(
      tag: 'latest',
      id: 'alpha',
      version: '1.0.0',
      html: 'url-alpha-1',
    );
    final records = <String>[];
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen((record) {
      records.add('${record.message} ${record.error ?? ''}');
    });
    addTearDown(() async {
      await subscription.cancel();
      Logger.root.level = previousLevel;
    });
    final restClient = IOClient(HttpClient());

    await http.runWithClient(() async {
      final storage = WebUIStorage(
        SettingsController(MockSettingsService()),
        webUIDir: webUIDir,
      );
      await storage.initialize(downloadRemote: false);
      final stack = await startStack(storage: storage, root: webUIDir);
      addTearDown(() async {
        await stack.close();
        restClient.close();
      });

      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/url',
        body: {'url': secretUrl},
      );
      expect(install.statusCode, 200, reason: install.errorText);
      final installedId = install.map['id'] as String;
      expect(installedId, isNot('alpha'));
      expect(install.map['manifestId'], 'alpha');
      expect(records, isNot(contains(contains('super-secret-token'))));

      remote.urls[secretUrl] = _Package(
        tag: 'latest',
        id: 'beta',
        version: '2.0.0',
        html: 'url-beta-2',
      );
      final rejected = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/url',
        body: {'url': secretUrl},
      );
      expect(rejected.statusCode, isNot(200));
      expect(
        rejected.errorText,
        allOf(
          contains('alpha'),
          contains('beta'),
          contains('skins.example.test'),
        ),
      );
      expect(rejected.errorText, isNot(contains('super-secret-token')));
      expect(records, isNot(contains(contains('super-secret-token'))));

      remote.thrownErrors[secretUrl] = http.ClientException(
        'network failed',
        Uri.parse(secretUrl),
      );
      final networkFailure = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/url',
        body: {'url': secretUrl},
      );
      expect(networkFailure.statusCode, isNot(200));
      expect(networkFailure.errorText, isNot(contains('super-secret-token')));
      expect(records, isNot(contains(contains('super-secret-token'))));
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);
  });

  test('an asset-bundled original and a same-id fork coexist through REST '
      'selection, cross-skin assets, fork updates, restart, removal and '
      'fallback', () async {
    bundledAssetSkinIds = ['streamline-js'];
    final assetArchive = _skinZip(
      id: 'streamline.js',
      version: '0.9.0',
      html: 'asset-0.9',
    );
    bundledAssetArchives['assets/bundled_skins/streamline-js.zip'] =
        assetArchive;
    _seedArchivePackage(webUIDir, 'streamline.js', assetArchive);
    final remote = _RemotePackages();
    remote.releases['acme/streamline-fork'] = _Package(
      tag: 'v1.0.0',
      id: 'streamline.js',
      version: '1.0.0',
      html: 'fork-1',
    );
    final trace = <Map<String, dynamic>>[];
    final restClient = IOClient(HttpClient());
    final settings = SettingsController(MockSettingsService());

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
      expect(protectedSkin.map['id'], 'streamline.js');
      expect(protectedSkin.map['manifestId'], 'streamline.js');
      expect(protectedSkin.map['isBundled'], isTrue);
      expect(protectedSkin.map['reaMetadata'], isNull);
      expect(protectedSkin.map['version'], '0.9.0');
      final originalFiles = _snapshot(
        Directory('${webUIDir.path}/streamline.js'),
      );
      final selectedOriginal = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': 'streamline.js'},
        trace: trace,
      );
      expect(selectedOriginal.statusCode, 200);
      final protectedRemoval = await request(
        restClient,
        'DELETE',
        '${stack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(protectedRemoval.statusCode, 403);

      final install = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/install/github-release',
        body: {'repo': 'acme/streamline-fork'},
        trace: trace,
      );
      expect(install.statusCode, 200, reason: install.errorText);
      final forkId = install.map['id'] as String;
      expect(forkId, isNot('streamline.js'));
      expect(install.map['manifestId'], 'streamline.js');
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        originalFiles,
      );
      expect(
        File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
        '<html>fork-1</html>',
      );
      expect(storage.getSkin(forkId)!.isBundled, isFalse);
      expect(settings.defaultSkinId, 'streamline.js');

      final originalAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/streamline.js/index.html',
        trace: trace,
      );
      expect(originalAsset.body, '<html>asset-0.9</html>');
      final forkAsset = await request(
        restClient,
        'GET',
        '${stack.base}/api/v1/webui/skin-assets/$forkId/index.html',
        trace: trace,
      );
      expect(forkAsset.body, '<html>fork-1</html>');

      final selectFork = await request(
        restClient,
        'PUT',
        '${stack.base}/api/v1/webui/skins/default',
        body: {'skinId': forkId},
        trace: trace,
      );
      expect(selectFork.statusCode, 200);

      remote.releases['acme/streamline-fork'] = _Package(
        tag: 'v2.0.0',
        id: 'streamline.js',
        version: '2.0.0',
        html: 'fork-2',
      );
      final update = await request(
        restClient,
        'POST',
        '${stack.base}/api/v1/webui/skins/update',
        trace: trace,
      );
      expect(update.statusCode, 200);
      final forkResult = resultFor(update, forkId);
      expect(forkResult['status'], 'updated');
      expect(forkResult['id'], forkId);
      expect(forkResult['manifestId'], 'streamline.js');
      expect(storage.getSkin(forkId)!.version, '2.0.0');
      expect(
        File('${webUIDir.path}/$forkId/index.html').readAsStringSync(),
        '<html>fork-2</html>',
      );
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        originalFiles,
      );
      expect(storage.getSkin('streamline.js')!.version, '0.9.0');
      expect(storage.getSkin('streamline.js')!.isBundled, isTrue);

      await stack.close();
      final restarted = WebUIStorage(settings, webUIDir: webUIDir);
      await restarted.initialize(downloadRemote: false);
      final restartedStack = await startStack(
        storage: restarted,
        root: webUIDir,
      );
      addTearDown(restartedStack.close);
      expect(restarted.getSkin('streamline.js')!.isBundled, isTrue);
      expect(restarted.getSkin('streamline.js')!.version, '0.9.0');
      expect(restarted.getSkin(forkId)!.version, '2.0.0');
      expect(restarted.getSkin(forkId)!.manifestId, 'streamline.js');
      expect(restarted.defaultSkin!.id, forkId);
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        originalFiles,
      );

      final removal = await request(
        restClient,
        'DELETE',
        '${restartedStack.base}/api/v1/webui/skins/$forkId',
        trace: trace,
      );
      expect(removal.statusCode, 200);
      final fallback = await request(
        restClient,
        'GET',
        '${restartedStack.base}/api/v1/webui/skins/default',
        trace: trace,
      );
      expect(fallback.statusCode, 200);
      expect(fallback.map['id'], 'streamline.js');
      expect(fallback.map['isBundled'], isTrue);
      expect(
        _snapshot(Directory('${webUIDir.path}/streamline.js')),
        originalFiles,
      );
      final protectedAfterRemoval = await request(
        restClient,
        'DELETE',
        '${restartedStack.base}/api/v1/webui/skins/streamline.js',
        trace: trace,
      );
      expect(protectedAfterRemoval.statusCode, 403);
      expect(tempRoot.listSync(), isEmpty);
    }, () => remote.client);

    printTrace(trace);
  });
}
