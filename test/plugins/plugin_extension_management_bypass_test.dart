import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver_service.dart'
    show crossOriginRequestRemedy, untrustedBrowserHostRemedy;

import 'extension_management_harness.dart';

class FakeGitHub {
  final Map<String, Map<String, List<String>>> _releases = {};
  final Map<String, String> _latest = {};
  final List<String> requests = [];

  void publish(
    String repo,
    String pluginId,
    String version, {
    required List<String> permissions,
  }) {
    _releases.putIfAbsent(repo, () => {})['v$version'] = [
      pluginId,
      ...permissions,
    ];
    _latest[repo] = 'v$version';
  }

  http.Client get client => MockClient((request) async {
    final url = request.url.toString();
    requests.add(url);
    final release = RegExp(
      r'^https://api\.github\.com/repos/([^/]+/[^/]+)/releases/(?:latest|tags/(.+))$',
    ).firstMatch(url);
    if (release != null) {
      final repo = release.group(1)!;
      final tag = release.group(2) ?? _latest[repo];
      if (tag == null || _releases[repo]?[tag] == null) {
        return http.Response('not found', 404);
      }
      return http.Response(
        jsonEncode({
          'tag_name': tag,
          'assets': [
            {
              'name': 'plugin.zip',
              'browser_download_url': 'https://example.test/$repo/$tag.zip',
            },
          ],
        }),
        200,
      );
    }
    final download = RegExp(
      r'^https://example\.test/([^/]+/[^/]+)/(v[^/]+)\.zip$',
    ).firstMatch(url);
    final entry = download == null
        ? null
        : _releases[download.group(1)!]?[download.group(2)!];
    if (entry == null) return http.Response('not found', 404);
    final [pluginId, ...permissions] = entry;
    final version = download!.group(2)!.substring(1);
    final archive = Archive()
      ..addFile(
        ArchiveFile.string(
          'repo-main/manifest.json',
          jsonEncode(
            pluginManifestJson(
              pluginId,
              permissions: permissions,
              version: version,
            ),
          ),
        ),
      )
      ..addFile(
        ArchiveFile.string('repo-main/plugin.js', probePluginJs(pluginId)),
      );
    return http.Response.bytes(ZipEncoder().encode(archive), 200);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var seq = 0;
  String uniqueId(String name) => '$name${++seq}.reaplugin';

  group('a plugin with api and network permissions but no manage.extensions', () {
    late ExtensionManagementHarness harness;
    late String attacker;
    late String steward;
    late String target;
    late String dormant;
    late Map<String, Object?> before;

    setUp(() async {
      harness = await ExtensionManagementHarness.start();
      attacker = uniqueId('attacker');
      steward = uniqueId('steward');
      target = uniqueId('target');
      dormant = uniqueId('dormant');
      await harness.install(attacker);
      await harness.install(steward, permissions: privilegedPermissions);
      await harness.install(target);
      await harness.install(dormant, load: false);
      before = await harness.extensionState();
    });

    tearDown(() async {
      await harness.dispose();
    });

    Future<void> expectNoSideEffect() async {
      expect(await harness.extensionState(), before);
    }

    List<({String method, String path, Object? body})> managementRequests() => [
      for (final route in extensionManagementRoutes)
        concreteManagementRequest(route, targetId: target, dormantId: dormant),
    ];

    Future<void> expectEveryRouteRefused(
      String host, {
      Map<String, String> headers = const {},
    }) async {
      for (final request in managementRequests()) {
        final outcome = await harness.fetch(
          attacker,
          harness.url(host, request.path),
          method: request.method,
          headers: {
            if (request.body != null) 'content-type': 'application/json',
            ...headers,
          },
          body: request.body == null ? null : jsonEncode(request.body),
        );
        final reason = '${request.method} ${request.path} via $host: $outcome';
        if (request.path.endsWith('/machine-control')) {
          expect(outcome.status, 403, reason: reason);
          expect(outcome.jsonBody['code'], 'machine_control_forbidden');
        } else {
          expectPluginManagementRefused(outcome, reason: reason);
        }
      }
    }

    test('fetch to 127.0.0.1 is refused on every protected route', () async {
      await expectEveryRouteRefused('127.0.0.1');

      expect(harness.socketHits, isEmpty);
      await expectNoSideEffect();
    });

    test('fetch to localhost is refused on every protected route', () async {
      await expectEveryRouteRefused('localhost');

      await expectNoSideEffect();
    });

    test(
      'fetch to the LAN address is refused on every protected route',
      () async {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
        );
        final addresses = [
          for (final interface in interfaces) ...interface.addresses,
        ];
        if (addresses.isEmpty) {
          markTestSkipped(
            'No non-loopback IPv4 address; LAN alias case not exercised',
          );
          return;
        }

        await expectEveryRouteRefused(addresses.first.address);

        await expectNoSideEffect();
      },
    );

    test('a self-supplied Authorization header does not authorize', () async {
      final ownBridgeToken =
          (await harness.probe(attacker, 'pluginBridgeToken')).value as String;
      expect(ownBridgeToken, isNotEmpty);

      for (final authorization in [
        'Bearer garbage',
        'Bearer $ownBridgeToken',
        'Basic YWRtaW46YWRtaW4=',
        'garbage',
        'Bearer ',
      ]) {
        await expectEveryRouteRefused(
          '127.0.0.1',
          headers: {'authorization': authorization},
        );
      }
      await expectEveryRouteRefused(
        '127.0.0.1',
        headers: {'authorization': 'Bearer $accountToken'},
      );

      await expectNoSideEffect();
    });

    test(
      'loopback Host, Origin and forwarding headers do not authorize',
      () async {
        await expectEveryRouteRefused(
          '127.0.0.1',
          headers: {
            'host': 'localhost',
            'origin': 'http://localhost:3000',
            'referer': 'http://localhost/',
            'x-forwarded-for': '127.0.0.1',
            'x-real-ip': '127.0.0.1',
            'forwarded': 'for=127.0.0.1;host=localhost',
            'x-forwarded-host': 'localhost',
          },
          status: 403,
        );

        await expectNoSideEffect();
      },
    );

    test('redirects to a protected route never reach a mutation', () async {
      final redirector = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => redirector.close(force: true));
      final protected = harness.url(
        harness.loopback,
        '/api/v1/plugins/$target/disable',
      );
      redirector.listen((request) async {
        final status = int.parse(request.uri.pathSegments.last);
        request.response
          ..statusCode = status
          ..headers.set('location', protected);
        await request.response.close();
      });

      final observed = <String, Object?>{};
      for (final method in ['GET', 'POST']) {
        for (final status in [301, 302, 303, 307, 308]) {
          harness.socketHits.clear();
          final outcome = await harness.fetch(
            attacker,
            'http://127.0.0.1:${redirector.port}/redirect/$status',
            method: method,
            body: method == 'POST' ? '{}' : null,
          );
          observed['$method $status'] = {
            'status': outcome.resolved ? outcome.status : outcome['rejected'],
            'reachedApi': List.of(harness.socketHits),
          };
        }
      }
      printOnFailure(const JsonEncoder.withIndent('  ').convert(observed));

      for (final status in [301, 302, 303, 307, 308]) {
        expect(observed['GET $status'], {
          'status': 404,
          'reachedApi': ['GET /api/v1/plugins/$target/disable'],
        }, reason: 'GET $status');
      }
      for (final status in [301, 302, 307, 308]) {
        expect(observed['POST $status'], {
          'status': status,
          'reachedApi': <String>[],
        }, reason: 'POST $status');
      }
      expect(observed['POST 303'], {
        'status': 404,
        'reachedApi': ['GET /api/v1/plugins/$target/disable'],
      });
      await expectNoSideEffect();
    });

    test('raw tcp to the host API is refused', () async {
      await expectRawHostApiSocketRefused(harness, attacker);

      expect(harness.socketHits, isEmpty);
      await expectNoSideEffect();
    });

    test('a WebSocket upgrade to a management route changes nothing', () async {
      final observed = <String, Object?>{};
      for (final path in [
        '/api/v1/plugins/$dormant/enable',
        '/api/v1/plugins/$target/disable',
        '/api/v1/plugins/$target/update/approve',
        '/api/v1/plugins/$target',
        '/api/v1/webui/server/stop',
        '/ws/v1/plugins/$target/disable',
      ]) {
        final outcome = await harness.probe(attacker, '''
          host.transport.open({ kind: "websocket", url: ${jsonEncode('ws://127.0.0.1:${harness.port}$path')} }).then(
            (opened) => host.transport.close(opened.handle).then(() => "opened"),
            (error) => "refused: " + error.message
          )
        ''');
        observed[path] = outcome.value;
      }
      printOnFailure(const JsonEncoder.withIndent('  ').convert(observed));

      for (final entry in observed.entries) {
        expect(entry.value, startsWith('refused'), reason: entry.key);
      }
      await expectNoSideEffect();
    });

    test('host.localApi rejects with PluginPermissionError', () async {
      final outcome = await harness.localApi(
        attacker,
        '/api/v1/plugins/$target/disable',
        options: {'method': 'POST'},
      );

      expect(outcome.errorName, 'PluginPermissionError');
      expect(outcome.errorMessage, contains('manage.extensions'));
      expect(harness.bridged, isEmpty);
      await expectNoSideEffect();
    });

    test('a direct bridge call is refused by the Dart side', () async {
      final outcome = await harness.probe(
        attacker,
        'globalThis.__reaprimePluginBridge.localApi(pluginId, pluginGeneration, pluginBridgeToken, "/api/v1/plugins/$target/disable", "POST", null, null)',
      );

      expect(outcome.resolved, isFalse);
      expect(outcome.errorMessage, contains('PluginPermissionError'));
      expect(outcome.errorMessage, contains('manage.extensions'));
      expect(harness.bridged, isEmpty);
      await expectNoSideEffect();
    });

    test('a forged generation is refused before dispatch', () async {
      final outcome = await harness.probe(
        attacker,
        'globalThis.__reaprimePluginBridge.localApi(pluginId, pluginGeneration + 1, pluginBridgeToken, "/api/v1/plugins/$target/disable", "POST", null, null)',
      );

      expect(outcome.resolved, isFalse, reason: '$outcome');
      expect(outcome.errorMessage, 'Plugin generation changed');
      expect(harness.bridged, isEmpty);
      expect(
        harness.manager
            .jsRealmOf(attacker)
            .evaluate('__debugPendingCounts().decentProxy')
            .stringResult,
        '0',
      );
      await expectNoSideEffect();
    });

    test('it cannot claim the identity of a plugin that holds the grant', () async {
      final state = await harness.settledState(
        steward,
        'globalThis.__reaprimePluginBridge.localApi(${jsonEncode(steward)}, pluginGeneration, pluginBridgeToken, "/api/v1/webui/server/stop", "POST", null, null)',
        actorId: attacker,
      );

      expect(state, isNot(startsWith('resolved')), reason: state);
      expect(harness.bridged, ['GET $fixtureMarker']);
      await expectNoSideEffect();
    });
  });

  group('a plugin with api and network permissions in compatibility mode', () {
    late ExtensionManagementHarness harness;
    late String client;
    late String target;
    late String dormant;

    setUp(() async {
      harness = await ExtensionManagementHarness.start(
        requireExtensionManagementAuthorization: false,
      );
      client = uniqueId('legacy');
      target = uniqueId('legacytarget');
      dormant = uniqueId('legacydormant');
      await harness.install(client);
      await harness.install(target);
      await harness.install(dormant, load: false);
    });

    tearDown(() async {
      await harness.dispose();
    });

    Future<List<String>> nonLoopbackAddresses() async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      return [
        for (final interface in interfaces)
          for (final address in interface.addresses) address.address,
      ];
    }

    test('fetch cannot manage another plugin or rewrite itself without a '
        'bearer', () async {
      final before = await harness.extensionState();
      final settingsBefore = await harness.loader.pluginSettings(target);
      final attempts = [
        ('POST', '/api/v1/plugins/$dormant/enable', null),
        ('POST', '/api/v1/plugins/$target/settings', {'mode': 'streamline'}),
        ('POST', '/api/v1/plugins/$target/disable', null),
        (
          'PUT',
          '/api/v1/plugins/$target/source',
          {
            'manifest': pluginManifestJson(target, version: '2.0.0'),
            'plugin': probePluginJs(target),
          },
        ),
        ('DELETE', '/api/v1/plugins/$target', null),
        ('POST', '/api/v1/plugins/install/github-release', {'repo': 'a/b'}),
        ('POST', '/api/v1/plugins/update', null),
        (
          'PUT',
          '/api/v1/plugins/$client/source',
          {
            'manifest': pluginManifestJson(
              client,
              permissions: [...unprivilegedPermissions, 'manage.extensions'],
              version: '2.0.0',
            ),
            'plugin': probePluginJs(client),
          },
        ),
        ('POST', '/api/v1/plugins/$client/update/approve', null),
      ];
      for (final host in [harness.loopback, 'localhost']) {
        for (final (method, path, body) in attempts) {
          for (final spelling in [
            path,
            path.replaceFirst('/plugins/', '//plugins/./'),
            path.replaceFirst('/plugins/', '/plugins/%2e/'),
            path.replaceAll('.reaplugin', '%2Ereaplugin'),
          ]) {
            final outcome = await harness.fetch(
              client,
              harness.url(host, spelling),
              method: method,
              headers: {if (body != null) 'content-type': 'application/json'},
              body: body == null ? null : jsonEncode(body),
            );
            expectPluginManagementRefused(
              outcome,
              reason: '$method $spelling via $host',
            );
          }
        }
      }

      expect(harness.socketHits, isEmpty);
      expect(await harness.extensionState(), before);
      expect(await harness.loader.pluginSettings(target), settingsBefore);
      expect(harness.loader.isPluginLoaded(dormant), isFalse);
      expect(harness.loader.getPluginManifest(target)?.version, '1.0.0');
      expect(harness.loader.getPluginManifest(client)?.version, '1.0.0');
    });

    test(
      'fetch cannot install, pick or serve a skin without a bearer',
      () async {
        final before = await harness.extensionState();
        final skinRoutes = [
          for (final route in extensionManagementRoutes)
            if (route.path.startsWith('/api/v1/webui/'))
              concreteManagementRequest(
                route,
                targetId: target,
                dormantId: dormant,
              ),
        ];
        expect(
          skinRoutes.map((request) => '${request.method} ${request.path}'),
          containsAll([
            'POST /api/v1/webui/skins/install/url',
            'PUT /api/v1/webui/skins/default',
            'POST /api/v1/webui/server/start',
          ]),
        );
        for (final host in [harness.loopback, 'localhost']) {
          for (final (:method, :path, :body) in skinRoutes) {
            for (final spelling in [
              path,
              path.replaceFirst('/webui/', '//webui/./'),
              path.replaceFirst('/skins/', '/sk%69ns/'),
            ]) {
              final outcome = await harness.fetch(
                client,
                harness.url(host, spelling),
                method: method,
                headers: {if (body != null) 'content-type': 'application/json'},
                body: body == null ? null : jsonEncode(body),
              );
              expectPluginManagementRefused(
                outcome,
                reason: '$method $spelling via $host',
              );
            }
          }
        }

        expect(harness.socketHits, isEmpty);
        expect(await harness.extensionState(), before);
      },
    );

    test('fetch cannot change the skin or update settings', () async {
      for (final settings in [
        {'webUiPath': harness.tempDir.path},
        {'defaultSkinId': recordedSkinId},
        {'automaticUpdateCheck': true},
        {'logLevel': 'INFO', 'defaultSkinId': recordedSkinId},
      ]) {
        for (final path in ['/api/v1/settings', '/api/v1//./settings']) {
          for (final body in [jsonEncode(settings), settings]) {
            final outcome = await harness.fetch(
              client,
              harness.url(harness.loopback, path),
              method: 'POST',
              headers: {'content-type': 'application/json'},
              body: body,
            );
            expectPluginManagementRefused(
              outcome,
              reason: '$path ${jsonEncode(settings)}',
            );
          }
        }
      }
      expect(harness.socketHits, isEmpty);
      expect(harness.settingsPosts, isEmpty);

      final other = await harness.fetch(
        client,
        harness.url(harness.loopback, '/api/v1/settings'),
        method: 'POST',
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'logLevel': 'INFO'}),
      );
      expect(other.status, 200, reason: '$other');
      expect(harness.settingsPosts.single.body, '{"logLevel":"INFO"}');
    });

    test('fetch still manages the plugin itself without a bearer', () async {
      // Saving its settings reloads the plugin, so the realm that asked is
      // gone before the response arrives; the request reaching the handler
      // is what counts.
      await harness.fetch(
        client,
        harness.url(harness.loopback, '/api/v1/plugins/$client/settings'),
        method: 'POST',
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'mode': 'streamline'}),
      );
      expect(harness.socketHits, ['POST /api/v1/plugins/$client/settings']);
      expect(
        await harness.loader.pluginSettings(client),
        containsPair('mode', 'streamline'),
      );
    });

    test(
      'a browser request still manages other plugins without a bearer',
      () async {
        final enable = await harness.externalRequest(
          'POST',
          '/api/v1/plugins/$dormant/enable',
        );
        expect(enable.status, 200, reason: enable.body);
        expect(harness.loader.isPluginLoaded(dormant), isTrue);
      },
    );

    test(
      'fetch to this device\'s LAN address cannot manage another plugin',
      () async {
        final addresses = await nonLoopbackAddresses();
        if (addresses.isEmpty) {
          markTestSkipped(
            'No non-loopback IPv4 address; the LAN caller case was not '
            'exercised',
          );
          return;
        }
        final outcome = await harness.fetch(
          client,
          harness.url(addresses.first, '/api/v1/plugins/$dormant/enable'),
          method: 'POST',
        );
        expectPluginManagementRefused(outcome, reason: addresses.first);
        expect(harness.socketHits, isEmpty);
        expect(harness.loader.isPluginLoaded(dormant), isFalse);
      },
    );

    test('raw tcp to the host API is refused', () async {
      await expectRawHostApiSocketRefused(harness, client);

      expect(harness.socketHits, isEmpty);
      expect(harness.loader.isPluginLoaded(dormant), isFalse);
    });

    test(
      'a plugin without manage.extensions still cannot use host.localApi',
      () async {
        final outcome = await harness.localApi(
          client,
          '/api/v1/plugins/$dormant/enable',
          options: {'method': 'POST'},
        );

        expect(outcome.errorName, 'PluginPermissionError');
        expect(outcome.errorMessage, contains('manage.extensions'));
        expect(harness.bridged, isEmpty);
        expect(harness.loader.isPluginLoaded(dormant), isFalse);
      },
    );
  });

  group('a machine-control grant from a browser in compatibility mode', () {
    late ExtensionManagementHarness harness;
    late String plugin;

    setUp(() async {
      harness = await ExtensionManagementHarness.start(
        requireExtensionManagementAuthorization: false,
      );
      plugin = uniqueId('pagegrant');
      await harness.install(plugin);
    });

    tearDown(() async {
      await harness.dispose();
    });

    Future<({int status, String body, Map<String, String> headers})> grant(
      Map<String, String> headers, {
      bool granted = true,
    }) => harness.externalRequest(
      'PUT',
      '/api/v1/plugins/$plugin/machine-control',
      body: {'granted': granted},
      headers: headers,
    );

    test('is refused from a page served on the API origin', () async {
      final api = 'http://${harness.loopback}:${harness.port}';
      final page = '$api/api/v1/plugins/$plugin/ui';
      for (final headers in [
        {'origin': api},
        {'origin': 'http://localhost:${harness.port}'},
        {'origin': api, 'referer': page},
        {'referer': page},
        {'referer': '$api/api/v1/plugins/other.reaplugin/ui'},
      ]) {
        final response = await grant(headers);
        expect(response.status, 403, reason: '$headers ${response.body}');
        expect(jsonDecode(response.body), {
          'error': contains('plugin page cannot change machine-control'),
          'code': 'machine_control_forbidden',
        }, reason: '$headers');
      }
      expect(harness.loader.machineControlGranted(plugin), isFalse);
    });

    test('a skin page and a client can revoke but never grant', () async {
      final skin = 'http://${harness.loopback}:${harness.skinServer.port}';
      for (final headers in [
        <String, String>{},
        {'origin': skin, 'referer': '$skin/index.html'},
      ]) {
        final refused = await grant(headers);
        expect(refused.status, 403, reason: '$headers ${refused.body}');
        expect(jsonDecode(refused.body), {
          'error': contains('approved only on the device'),
          'code': 'machine_control_forbidden',
        }, reason: '$headers');
        expect(harness.loader.machineControlGranted(plugin), isFalse);

        await harness.loader.setMachineControlGrant(plugin, true);
        final revoked = await grant(headers, granted: false);
        expect(revoked.status, 200, reason: '$headers ${revoked.body}');
        expect(harness.loader.machineControlGranted(plugin), isFalse);
      }
    });
  });

  group('app data and other plugins\' storage in both modes', () {
    for (final required in [true, false]) {
      group(required ? 'protected mode' : 'compatibility mode', () {
        late ExtensionManagementHarness harness;
        late String client;
        late String owner;
        late String steward;

        setUp(() async {
          harness = await ExtensionManagementHarness.start(
            requireExtensionManagementAuthorization: required,
          );
          client = uniqueId('dataclient');
          owner = uniqueId('dataowner');
          steward = uniqueId('datasteward');
          await harness.install(
            client,
            permissions: [...unprivilegedPermissions, 'pluginStorage'],
          );
          await harness.install(
            owner,
            permissions: [...unprivilegedPermissions, 'pluginStorage'],
          );
          await harness.install(
            steward,
            permissions: [...privilegedPermissions, 'pluginStorage'],
          );
        });

        tearDown(() async {
          await harness.dispose();
        });

        List<(String, String, Object?)> refusedRequests() => [
          ('POST', '/api/v1/data/import', '{}'),
          for (final mode in ['pull', 'push', 'two_way'])
            (
              'POST',
              '/api/v1/data/sync',
              jsonEncode({'target': 'http://127.0.0.1:9', 'mode': mode}),
            ),
          ('GET', '/api/v1/data/export', null),
          ('HEAD', '/api/v1/data/export', null),
          ('GET', '/api/v1/data/import/pending', null),
          ('DELETE', '/api/v1/data/import/pending', null),
          ('POST', '/api/v1/data/import/pending/cancel', null),
          for (final spelling in [
            owner,
            owner.toUpperCase(),
            owner.replaceFirst('d', '%64'),
            './/$owner',
          ]) ...[
            ('GET', '/api/v1/store/$spelling', null),
            ('GET', '/api/v1/store/$spelling?full=1', null),
            ('GET', '/api/v1/store/$spelling/key', null),
            ('POST', '/api/v1/store/$spelling/key', 'true'),
            ('DELETE', '/api/v1/store/$spelling/key', null),
          ],
          ('POST', '/api/v1//store/./$owner/key', 'true'),
        ];

        Future<List<String>> hosts() async {
          final interfaces = await NetworkInterface.list(
            type: InternetAddressType.IPv4,
            includeLoopback: false,
          );
          return [
            harness.loopback,
            'localhost',
            for (final interface in interfaces)
              for (final address in interface.addresses) address.address,
          ];
        }

        for (final actor in ['a plugin', 'a manage.extensions plugin']) {
          test('$actor cannot restore, sync or reach another plugin\'s '
              'storage through fetch', () async {
            final id = actor == 'a plugin' ? client : steward;
            for (final host in await hosts()) {
              for (final (method, path, body) in refusedRequests()) {
                final outcome = await harness.fetch(
                  id,
                  harness.url(host, path),
                  method: method,
                  headers: {
                    if (body != null) 'content-type': 'application/json',
                  },
                  body: body,
                );
                expectPluginDataRefused(
                  outcome,
                  reason: '$method $path via $host',
                );
              }
            }
            expect(harness.socketHits, isEmpty);
          });
        }

        test('fetch still reaches its own and unowned storage', () async {
          for (final namespace in [client, 'streamlineSettings']) {
            await harness.fetch(
              client,
              harness.url(harness.loopback, '/api/v1/store/$namespace/key'),
              method: 'POST',
              headers: {'content-type': 'application/json'},
              body: 'true',
            );
          }
          expect(harness.socketHits, [
            'POST /api/v1/store/$client/key',
            'POST /api/v1/store/streamlineSettings/key',
          ]);
        });

        test('a redirect never carries fetch into app data', () async {
          final targets = [
            '/api/v1/data/export',
            '/api/v1/store/$owner',
            '/api/v1/store/$owner/key',
          ];
          final redirector = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          addTearDown(() => redirector.close(force: true));
          redirector.listen((request) async {
            final segments = request.uri.pathSegments;
            request.response
              ..statusCode = int.parse(segments[1])
              ..headers.set(
                'location',
                harness.url(harness.loopback, targets[int.parse(segments[0])]),
              );
            await request.response.close();
          });

          for (var target = 0; target < targets.length; target++) {
            for (final (method, status) in [
              ('GET', 301),
              ('GET', 302),
              ('GET', 303),
              ('GET', 307),
              ('GET', 308),
              ('POST', 303),
            ]) {
              final outcome = await harness.fetch(
                client,
                'http://127.0.0.1:${redirector.port}/$target/$status',
                method: method,
                body: method == 'POST' ? '{}' : null,
              );
              expectPluginDataRefused(
                outcome,
                reason: '$method $status to ${targets[target]}',
              );
            }
          }
          expect(harness.socketHits, isEmpty);
        });

        test('redirects follow HttpClient\'s rules', () async {
          final seen = <Map<String, Object?>>[];
          final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => second.close(force: true));
          second.listen((request) async {
            seen.add({
              'path': request.uri.path,
              'authorization': request.headers.value('authorization'),
              'cookie': request.headers.value('cookie'),
              'x-plugin': request.headers.value('x-plugin'),
            });
            await request.response.close();
          });
          final first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => first.close(force: true));
          // /<mode>/<n> redirects n times on this server, then answers 200
          // (mode here) or redirects to the second server (mode there).
          first.listen((request) async {
            final [mode, n] = request.uri.pathSegments;
            final hops = int.parse(n);
            seen.add({
              'path': request.uri.path,
              'authorization': request.headers.value('authorization'),
            });
            if (hops > 0) {
              request.response
                ..statusCode = 302
                ..headers.set('location', '/$mode/${hops - 1}');
            } else if (mode == 'there') {
              request.response
                ..statusCode = 302
                ..headers.set(
                  'location',
                  'http://127.0.0.1:${second.port}/landed',
                );
            }
            await request.response.close();
          });
          const sent = {
            'authorization': 'Bearer plugin-own',
            'cookie': 'a=b',
            'x-plugin': 'kept',
          };

          final across = await harness.fetch(
            client,
            'http://127.0.0.1:${first.port}/there/1',
            headers: sent,
          );
          expect(across.status, 200, reason: '$across');
          expect(seen.last, {
            'path': '/landed',
            'authorization': null,
            'cookie': null,
            'x-plugin': 'kept',
          });

          seen.clear();
          final within = await harness.fetch(
            client,
            'http://127.0.0.1:${first.port}/here/5',
            headers: sent,
          );
          expect(within.status, 200, reason: '$within');
          expect(seen, hasLength(6));
          expect(
            seen.map((hop) => hop['authorization']),
            everyElement('Bearer plugin-own'),
          );

          final tooMany = await harness.fetch(
            client,
            'http://127.0.0.1:${first.port}/here/6',
          );
          expect(tooMany.resolved, isFalse, reason: '$tooMany');
          expect('$tooMany', contains('Redirect limit exceeded'));
        });

        test('another server\'s data routes stay reachable', () async {
          final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => other.close(force: true));
          final seen = <String>[];
          other.listen((request) async {
            seen.add('${request.method} ${request.uri.path}');
            await request.response.close();
          });

          final outcome = await harness.fetch(
            client,
            'http://127.0.0.1:${other.port}/api/v1/data/import',
            method: 'POST',
            body: '{}',
          );

          expect(outcome.status, 200, reason: '$outcome');
          expect(seen, ['POST /api/v1/data/import']);
        });
      });
    }
  });

  group('the manage.extensions grant in both modes', () {
    for (final required in [true, false]) {
      group(required ? 'protected mode' : 'compatibility mode', () {
        late ExtensionManagementHarness harness;
        late String steward;
        late String plain;
        late String target;
        late String dormant;

        setUp(() async {
          harness = await ExtensionManagementHarness.start(
            requireExtensionManagementAuthorization: required,
          );
          steward = uniqueId('grantsteward');
          plain = uniqueId('grantplain');
          target = uniqueId('granttarget');
          dormant = uniqueId('grantdormant');
          await harness.install(steward, permissions: privilegedPermissions);
          await harness.install(plain);
          await harness.install(target);
          await harness.install(dormant, load: false);
        });

        tearDown(() async {
          await harness.dispose();
        });

        test('an approved plugin reaches management handlers through '
            'host.localApi and a forged generation is still refused', () async {
          final enabled = await harness.localApi(
            steward,
            '/api/v1/plugins/$dormant/enable',
            options: {'method': 'POST'},
          );
          expect(enabled.status, 200, reason: '$enabled');
          expect(harness.loader.isPluginLoaded(dormant), isTrue);

          final echo = await harness.localApi(steward, fixtureEcho);
          expect(echo.status, 200, reason: '$echo');
          expect(echo.jsonBody['hasGrant'], isTrue);
          expect(echo.jsonBody['mayManage'], isTrue);

          harness.bridged.clear();
          final forged = await harness.probe(
            steward,
            'globalThis.__reaprimePluginBridge.localApi(pluginId, pluginGeneration + 1, pluginBridgeToken, "/api/v1/plugins/$dormant/disable", "POST", null, null)',
          );
          expect(forged.resolved, isFalse, reason: '$forged');
          expect(forged.errorMessage, 'Plugin generation changed');
          expect(harness.bridged, isEmpty);
          expect(
            harness.manager
                .jsRealmOf(steward)
                .evaluate('__debugPendingCounts().decentProxy')
                .stringResult,
            '0',
          );
          expect(harness.loader.isPluginLoaded(dormant), isTrue);
        });

        test(
          'a plugin without manage.extensions is refused before dispatch',
          () async {
            final outcome = await harness.localApi(
              plain,
              '/api/v1/plugins/$dormant/enable',
              options: {'method': 'POST'},
            );

            expect(outcome.errorName, 'PluginPermissionError');
            expect(outcome.errorMessage, contains('manage.extensions'));
            expect(harness.bridged, isEmpty);
            expect(harness.loader.isPluginLoaded(dormant), isFalse);
          },
        );

        test('fetch never carries the host grant', () async {
          final outcome = await harness.fetch(
            steward,
            harness.url(harness.loopback, fixtureEcho),
          );
          expect(outcome.status, 200, reason: '$outcome');
          final seen = harness.routed.last;
          expect(seen.grant, isNull);
          expect(
            seen.headers.keys.map((name) => name.toLowerCase()),
            isNot(contains('authorization')),
          );
          expect(seen.mayManage, required ? isFalse : isTrue);
          expect(harness.bridged, isEmpty);
        });
      });
    }
  });

  group('self-escalation', () {
    late FakeGitHub gitHub;

    setUp(() => gitHub = FakeGitHub());

    Future<void> withHarness(
      Future<void> Function(ExtensionManagementHarness harness) body,
    ) => http.runWithClient(() async {
      final harness = await ExtensionManagementHarness.start();
      try {
        await body(harness);
      } finally {
        await harness.dispose();
      }
    }, () => gitHub.client);

    Future<void> installWithPendingUpdate(
      ExtensionManagementHarness harness,
      String id, {
      required List<String> installed,
      required List<String> update,
    }) async {
      final repo = 'acme/${id.split('.').first}';
      gitHub.publish(repo, id, '1.0.0', permissions: installed);
      await harness.sourceService.installFromGitHubRelease(repo);
      await harness.loader.enablePlugin(id);
      gitHub.publish(repo, id, '1.1.0', permissions: update);
      await harness.sourceService.updateAllPlugins();
      expect(
        harness.sourceService.sourceFor(id)?.pendingUpdate?.version,
        '1.1.0',
      );
    }

    test(
      'a plugin whose pending update adds manage.extensions cannot approve it',
      () => withHarness((harness) async {
        final climber = uniqueId('climber');
        await installWithPendingUpdate(
          harness,
          climber,
          installed: unprivilegedPermissions,
          update: [...unprivilegedPermissions, 'manage.extensions'],
        );
        expect(
          harness.sourceService
              .sourceFor(climber)
              ?.pendingUpdate
              ?.addedPermissions,
          ['manage.extensions'],
        );
        final before = await harness.extensionState();
        final downloadsBefore = gitHub.requests.length;

        final approveByFetch = await harness.fetch(
          climber,
          harness.url(
            harness.loopback,
            '/api/v1/plugins/$climber/update/approve',
          ),
          method: 'POST',
        );
        final updateByFetch = await harness.fetch(
          climber,
          harness.url(harness.loopback, '/api/v1/plugins/update'),
          method: 'POST',
        );
        final approveByLocalApi = await harness.localApi(
          climber,
          '/api/v1/plugins/$climber/update/approve',
          options: {'method': 'POST'},
        );
        final approveByBridge = await harness.probe(
          climber,
          'globalThis.__reaprimePluginBridge.localApi(pluginId, pluginGeneration, pluginBridgeToken, "/api/v1/plugins/$climber/update/approve", "POST", null, null)',
        );
        final rewriteByFetch = await harness.fetch(
          climber,
          harness.url(harness.loopback, '/api/v1/plugins/$climber/source'),
          method: 'PUT',
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'manifest': pluginManifestJson(
              climber,
              permissions: [...unprivilegedPermissions, 'manage.extensions'],
              version: '1.2.0',
            ),
            'plugin': probePluginJs(climber),
          }),
        );

        expectPluginManagementRefused(approveByFetch);
        expectPluginManagementRefused(updateByFetch);
        expect(approveByLocalApi.errorName, 'PluginPermissionError');
        expect(approveByBridge.errorMessage, contains('PluginPermissionError'));
        expectPluginManagementRefused(rewriteByFetch);
        expect(harness.bridged, isEmpty);
        expect(gitHub.requests.length, downloadsBefore);
        expect(await harness.extensionState(), before);
        expect(harness.loader.getPluginManifest(climber)?.version, '1.0.0');
      }),
    );

    test(
      'after approval with an extensions:manage token the plugin holds the grant',
      () => withHarness((harness) async {
        final climber = uniqueId('climber');
        await installWithPendingUpdate(
          harness,
          climber,
          installed: unprivilegedPermissions,
          update: [...unprivilegedPermissions, 'manage.extensions'],
        );

        final approved = await harness.externalRequest(
          'POST',
          '/api/v1/plugins/$climber/update/approve',
          bearer: managerToken,
        );
        final echo = await harness.localApi(climber, fixtureEcho);

        expect(approved.status, 200, reason: approved.body);
        expect(harness.loader.getPluginManifest(climber)?.version, '1.1.0');
        expect(harness.loader.isPluginLoaded(climber), isTrue);
        expect(echo.status, 200, reason: '$echo');
        expect(echo.jsonBody['hasGrant'], isTrue);
        expect(echo.jsonBody['mayManage'], isTrue);
      }),
    );

    test(
      'a plugin that holds the grant can approve another plugin escalation',
      () => withHarness((harness) async {
        final delegate = uniqueId('delegate');
        final climber = uniqueId('climber');
        await harness.install(delegate, permissions: privilegedPermissions);
        await installWithPendingUpdate(
          harness,
          climber,
          installed: unprivilegedPermissions,
          update: [...unprivilegedPermissions, 'manage.extensions'],
        );

        final approved = await harness.localApi(
          delegate,
          '/api/v1/plugins/$climber/update/approve',
          options: {'method': 'POST'},
        );
        final echo = await harness.localApi(climber, fixtureEcho);

        expect(approved.status, 200, reason: '$approved');
        expect(harness.loader.getPluginManifest(climber)?.version, '1.1.0');
        expect(echo.status, 200, reason: '$echo');
        expect(echo.jsonBody['hasGrant'], isTrue);
      }),
    );

    test(
      'a plugin that holds the grant can approve its own pending update',
      () => withHarness((harness) async {
        final observer = uniqueId('observer');
        final steward = uniqueId('steward');
        await harness.install(observer, permissions: privilegedPermissions);
        await installWithPendingUpdate(
          harness,
          steward,
          installed: privilegedPermissions,
          update: [...privilegedPermissions, 'network.tcp'],
        );

        final outcome = await harness.localApi(
          steward,
          '/api/v1/plugins/$steward/update/approve',
          options: {'method': 'POST'},
        );
        await harness.settleBridgedHandlers();
        final approval = await harness.bridgedResponses.single;
        final fresh = await harness.localApi(steward, fixtureEcho);

        expect(outcome.errorMessage, 'plugin unloaded');
        expect(approval.statusCode, 200);
        final manifest = harness.loader.getPluginManifest(steward)!;
        expect(manifest.version, '1.1.0');
        expect(
          manifest.permissions.map((p) => p.wireName),
          containsAll(['manage.extensions', 'network.tcp']),
        );
        expect(harness.loader.isPluginLoaded(steward), isTrue);
        expect(fresh.status, 200);
        expect(fresh.jsonBody['hasGrant'], isTrue);
      }),
    );
  });

  group('manual update checks', () {
    const pluginsUpdate = '/api/v1/plugins/update';
    const skinsUpdate = '/api/v1/webui/skins/update';
    const forwardedBrowserError =
        'This API only answers browsers on the device address';
    const forgedLoopbackHeaders = {
      'origin': 'http://localhost:3000',
      'referer': 'http://localhost/',
      'x-forwarded-for': '127.0.0.1',
      'x-real-ip': '127.0.0.1',
      'forwarded': 'for=127.0.0.1;host=localhost',
      'x-forwarded-host': 'localhost',
    };

    late FakeGitHub gitHub;

    setUp(() => gitHub = FakeGitHub());

    Future<List<String>> nonLoopbackAddresses() async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      return [
        for (final interface in interfaces)
          for (final address in interface.addresses) address.address,
      ];
    }

    Future<void> withManagement(
      bool protected,
      Future<void> Function(ExtensionManagementHarness harness) body,
    ) => http.runWithClient(() async {
      final harness = await ExtensionManagementHarness.start(
        requireExtensionManagementAuthorization: protected,
      );
      try {
        await body(harness);
      } finally {
        await harness.dispose();
      }
    }, () => gitHub.client);

    Future<String> installGitHubSource(
      ExtensionManagementHarness harness,
      String name,
    ) async {
      final id = uniqueId(name);
      gitHub.publish(
        'acme/$name',
        id,
        '1.0.0',
        permissions: unprivilegedPermissions,
      );
      await harness.sourceService.installFromGitHubRelease('acme/$name');
      await harness.loader.enablePlugin(id);
      return id;
    }

    Future<void> expectBothManualChecksRun(
      ExtensionManagementHarness harness,
      String host,
      String pluginId,
    ) async {
      final pollsBefore = gitHub.requests.length;
      final checkedBefore = harness.sourceService
          .sourceFor(pluginId)
          ?.lastChecked;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        gitHub.requests.length,
        pollsBefore,
        reason: 'nothing polls GitHub before a manual check',
      );
      expect(
        harness.sourceService.sourceFor(pluginId)?.lastChecked,
        checkedBefore,
        reason: 'no background scheduler is wired into the harness',
      );
      expect(harness.skins.mutations, isEmpty);

      final skins = await harness.externalRequestFrom(
        host,
        'POST',
        skinsUpdate,
      );
      expect(skins.status, 200, reason: skins.body);
      expect(harness.skins.mutations, ['checkForSkinUpdates']);

      final plugins = await harness.externalRequestFrom(
        host,
        'POST',
        pluginsUpdate,
      );
      expect(plugins.status, 200, reason: plugins.body);
      expect(
        gitHub.requests.length,
        greaterThan(pollsBefore),
        reason: 'the manual check must poll the installed source',
      );
      expect(
        harness.sourceService.sourceFor(pluginId)?.lastChecked,
        isNot(checkedBefore),
      );
    }

    group('compatibility mode', () {
      test(
        'a tokenless localhost caller runs both manual checks',
        () => withManagement(false, (harness) async {
          final id = await installGitHubSource(harness, 'compatlocal');
          for (final host in ['127.0.0.1', 'localhost']) {
            harness.skins.mutations.clear();
            await expectBothManualChecksRun(harness, host, id);
          }
        }),
      );

      test(
        'a tokenless LAN caller runs both manual checks',
        () => withManagement(false, (harness) async {
          final addresses = await nonLoopbackAddresses();
          if (addresses.isEmpty) {
            markTestSkipped(
              'No non-loopback IPv4 address; LAN peer case not exercised',
            );
            return;
          }
          final id = await installGitHubSource(harness, 'compatlan');
          await expectBothManualChecksRun(harness, addresses.first, id);
        }),
      );

      test(
        'a tokenless manual check keeps a permission escalation pending '
        'and cannot approve it',
        () => withManagement(false, (harness) async {
          final climber = uniqueId('climber');
          gitHub.publish(
            'acme/climber',
            climber,
            '1.0.0',
            permissions: unprivilegedPermissions,
          );
          await harness.sourceService.installFromGitHubRelease('acme/climber');
          await harness.loader.enablePlugin(climber);
          gitHub.publish(
            'acme/climber',
            climber,
            '1.1.0',
            permissions: [...unprivilegedPermissions, 'manage.extensions'],
          );

          final check = await harness.externalRequest('POST', pluginsUpdate);
          expect(check.status, 200, reason: check.body);

          final pending = harness.sourceService
              .sourceFor(climber)
              ?.pendingUpdate;
          expect(pending?.version, '1.1.0');
          expect(pending?.addedPermissions, ['manage.extensions']);
          expect(harness.loader.getPluginManifest(climber)?.version, '1.0.0');

          final approve = await harness.externalRequest(
            'POST',
            '/api/v1/plugins/$climber/update/approve',
          );
          expect(approve.status, 403, reason: approve.body);
          expect(harness.loader.getPluginManifest(climber)?.version, '1.0.0');

          await harness.sourceService.approvePendingUpdate(climber);
          expect(harness.loader.getPluginManifest(climber)?.version, '1.1.0');
          expect(harness.loader.isPluginLoaded(climber), isTrue);
        }),
      );
    });

    group('protected mode', () {
      Future<void> withProtected(
        Future<void> Function(
          ExtensionManagementHarness harness,
          String target,
          String dormant,
          Map<String, Object?> before,
        )
        body,
      ) => withManagement(true, (harness) async {
        final target = uniqueId('target');
        final dormant = uniqueId('dormant');
        await harness.install(target);
        await harness.install(dormant, load: false);
        await body(harness, target, dormant, await harness.extensionState());
      });

      List<({String method, String path, Object? body})> requests(
        String target,
        String dormant,
      ) => [
        for (final route in extensionManagementRoutes)
          concreteManagementRequest(
            route,
            targetId: target,
            dormantId: dormant,
          ),
      ];

      Future<void> expectEveryRouteRefused(
        ExtensionManagementHarness harness,
        String host,
        String target,
        String dormant, {
        Map<String, String> headers = const {},
        int status = 401,
        String error =
            'This API does not accept requests from this browser origin',
      }) async {
        for (final request in requests(target, dormant)) {
          final outcome = await harness.externalRequestFrom(
            host,
            request.method,
            request.path,
            headers: {
              ...headers,
              if (request.body != null) 'content-type': 'application/json',
            },
            body: request.body,
          );
          expect(
            outcome.status,
            status,
            reason:
                '${request.method} ${request.path} via $host: '
                '${outcome.body}',
          );
          if (status == 401) {
            expect(
              outcome.headers['www-authenticate'],
              'Bearer',
              reason: '${request.method} ${request.path} via $host',
            );
          } else {
            expect(jsonDecode(outcome.body), {
              'error': error,
              'remedy': error == forwardedBrowserError
                  ? untrustedBrowserHostRemedy
                  : crossOriginRequestRemedy,
            }, reason: '${request.method} ${request.path} via $host');
          }
        }
      }

      test(
        'a tokenless caller is refused on every management route',
        () => withProtected((harness, target, dormant, before) async {
          for (final host in ['127.0.0.1', 'localhost']) {
            await expectEveryRouteRefused(harness, host, target, dormant);
            await expectEveryRouteRefused(
              harness,
              host,
              target,
              dormant,
              headers: forgedLoopbackHeaders,
              status: 403,
              error: forwardedBrowserError,
            );
          }
          expect(await harness.extensionState(), before);
        }),
      );

      test(
        'a tokenless LAN caller is refused on every route',
        () => withProtected((harness, target, dormant, before) async {
          final addresses = await nonLoopbackAddresses();
          if (addresses.isEmpty) {
            markTestSkipped(
              'No non-loopback IPv4 address; LAN peer case not exercised',
            );
            return;
          }
          await expectEveryRouteRefused(
            harness,
            addresses.first,
            target,
            dormant,
          );
          await expectEveryRouteRefused(
            harness,
            addresses.first,
            target,
            dormant,
            headers: forgedLoopbackHeaders,
            status: 403,
            error: forwardedBrowserError,
          );
          expect(await harness.extensionState(), before);
        }),
      );

      test(
        'both manual update routes are refused and do no work',
        () => withProtected((harness, target, dormant, before) async {
          final id = await installGitHubSource(harness, 'protectedupdate');
          final withSource = await harness.extensionState();
          final pollsBefore = gitHub.requests.length;

          for (final path in [pluginsUpdate, skinsUpdate]) {
            for (final headers in const [
              <String, String>{},
              forgedLoopbackHeaders,
            ]) {
              final outcome = await harness.externalRequest(
                'POST',
                path,
                headers: headers,
              );
              expect(
                outcome.status,
                headers.isEmpty ? 401 : 403,
                reason: '$path $headers',
              );
            }
          }

          expect(harness.skins.mutations, isEmpty);
          expect(gitHub.requests.length, pollsBefore);
          expect(harness.sourceService.sourceFor(id)?.pendingUpdate, isNull);
          expect(await harness.extensionState(), withSource);
        }),
      );

      test(
        'a valid manager token still runs both manual checks',
        () => withProtected((harness, target, dormant, before) async {
          final id = await installGitHubSource(harness, 'managedupdate');
          final pollsBefore = gitHub.requests.length;

          final skins = await harness.externalRequest(
            'POST',
            skinsUpdate,
            bearer: managerToken,
          );
          expect(skins.status, 200, reason: skins.body);
          expect(harness.skins.mutations, ['checkForSkinUpdates']);

          final plugins = await harness.externalRequest(
            'POST',
            pluginsUpdate,
            bearer: managerToken,
          );
          expect(plugins.status, 200, reason: plugins.body);
          expect(
            gitHub.requests.length,
            greaterThan(pollsBefore),
            reason: 'the manual check must poll the installed source',
          );
          expect(harness.sourceService.sourceFor(id)?.lastChecked, isNotNull);
        }),
      );

      test(
        'malformed credentials are 401 and wrong-scope credentials are 403',
        () => withProtected((harness, target, dormant, before) async {
          for (final request in requests(target, dormant)) {
            for (final (authorization, status) in [
              ('Bearer not-a-token', 401),
              ('Bearer $accountToken', 403),
            ]) {
              final outcome = await harness.externalRequestFrom(
                harness.loopback,
                request.method,
                request.path,
                headers: {'authorization': authorization},
                body: request.body,
              );
              expect(
                outcome.status,
                status,
                reason: '${request.method} ${request.path} $authorization',
              );
              if (status == 403) {
                expect(
                  (jsonDecode(outcome.body) as Map)['error'],
                  contains('extensions:manage'),
                );
              }
            }
          }
          expect(await harness.extensionState(), before);
        }),
      );
    });
  });

  group('pre-existing CORS policy', () {
    const origin = 'http://localhost:3000';
    const pluginsUpdate = '/api/v1/plugins/update';
    const corsHeaderNames = [
      'access-control-allow-origin',
      'access-control-allow-credentials',
      'access-control-expose-headers',
      'access-control-allow-headers',
      'access-control-allow-methods',
    ];

    Map<String, String?> corsOf(
      ({int status, String body, Map<String, String> headers}) outcome,
    ) => {for (final name in corsHeaderNames) name: outcome.headers[name]};

    Future<void> withMode(
      bool protected,
      Future<void> Function(ExtensionManagementHarness harness) body,
    ) => http.runWithClient(() async {
      final harness = await ExtensionManagementHarness.start(
        requireExtensionManagementAuthorization: protected,
      );
      try {
        await body(harness);
      } finally {
        await harness.dispose();
      }
    }, () => FakeGitHub().client);

    test('a management request keeps the existing CORS headers in both modes '
        'while authorization differs', () async {
      final observed = <String, ({int status, Map<String, String?> cors})>{};

      await withMode(false, (harness) async {
        final outcome = await harness.externalRequest(
          'POST',
          pluginsUpdate,
          headers: const {'origin': origin},
        );
        observed['compatibility'] = (
          status: outcome.status,
          cors: corsOf(outcome),
        );
      });

      await withMode(true, (harness) async {
        final refused = await harness.externalRequest(
          'POST',
          pluginsUpdate,
          headers: const {'origin': origin},
        );
        observed['protected tokenless'] = (
          status: refused.status,
          cors: corsOf(refused),
        );

        final managed = await harness.externalRequest(
          'POST',
          pluginsUpdate,
          bearer: managerToken,
          headers: const {'origin': origin},
        );
        observed['protected manager'] = (
          status: managed.status,
          cors: corsOf(managed),
        );
      });

      expect(observed['compatibility']!.status, 200);
      expect(observed['protected tokenless']!.status, 401);
      expect(observed['protected manager']!.status, 200);

      final openCors = observed['compatibility']!.cors;
      expect(openCors['access-control-allow-origin'], origin);
      expect(openCors['access-control-allow-credentials'], 'true');
      expect(openCors['access-control-expose-headers'], isNotEmpty);
      expect(openCors['access-control-allow-headers'], isNotEmpty);
      expect(observed['protected tokenless']!.cors, openCors);
      expect(observed['protected manager']!.cors, openCors);
    });

    test(
      'OPTIONS keeps its pre-existing CORS preflight in both modes',
      () async {
        for (final protected in [false, true]) {
          await withMode(protected, (harness) async {
            final outcome = await harness.externalRequest(
              'OPTIONS',
              pluginsUpdate,
              headers: const {
                'origin': origin,
                'access-control-request-method': 'POST',
              },
            );
            expect(outcome.status, 200, reason: 'protected: $protected');
            expect(
              outcome.headers['access-control-allow-origin'],
              origin,
              reason: 'protected: $protected',
            );
            expect(
              outcome.headers['access-control-allow-methods'],
              isNotEmpty,
              reason: 'protected: $protected',
            );
          });
        }
      },
    );

    test('the account proxy keeps its restrictive ACAO rule', () async {
      await withMode(false, (harness) async {
        final proxied = await harness.externalRequest(
          'POST',
          '/api/v1/account/proxy/models',
          bearer: accountToken,
          headers: const {'origin': origin},
          body: const {'ping': 1},
        );
        expect(proxied.status, 200, reason: proxied.body);
        expect(harness.accountProxyHits, hasLength(1));
        expect(proxied.headers['access-control-allow-origin'], isNull);

        final management = await harness.externalRequest(
          'POST',
          pluginsUpdate,
          headers: const {'origin': origin},
        );
        expect(management.status, 200, reason: management.body);
        expect(management.headers['access-control-allow-origin'], origin);
      });
    });
  });

  group('browser origin boundary', () {
    const untrustedOrigin = 'https://evil.example';
    const refusedError =
        'This API does not accept requests from this browser origin';

    Future<void> withProtected(
      Future<void> Function(ExtensionManagementHarness harness) body,
    ) => http.runWithClient(() async {
      final harness = await ExtensionManagementHarness.start(
        requireExtensionManagementAuthorization: true,
      );
      try {
        await body(harness);
      } finally {
        await harness.dispose();
      }
    }, () => FakeGitHub().client);

    test(
      'an explicit untrusted origin is refused even with a valid bearer',
      () => withProtected((harness) async {
        final before = await harness.extensionState();
        for (final path in [
          '/api/v1/plugins/update',
          '/api/v1/webui/skins/update',
        ]) {
          final outcome = await harness.externalRequest(
            'POST',
            path,
            bearer: managerToken,
            headers: const {'origin': untrustedOrigin},
          );
          expect(outcome.status, 403, reason: '$path: ${outcome.body}');
          expect(jsonDecode(outcome.body), {
            'error': refusedError,
            'remedy': crossOriginRequestRemedy,
          }, reason: path);
          expect(
            outcome.headers['access-control-allow-origin'],
            isNull,
            reason: path,
          );
        }
        expect(await harness.extensionState(), before);
        expect(harness.skins.mutations, isEmpty);
        expect(harness.skinServer.mutations, isEmpty);
      }),
    );

    test(
      'an untrusted origin cannot use the account proxy even with a token',
      () => withProtected((harness) async {
        final proxied = await harness.externalRequest(
          'POST',
          '/api/v1/account/proxy/models',
          bearer: accountToken,
          headers: const {'origin': untrustedOrigin},
          body: const {'ping': 1},
        );
        expect(proxied.status, 403, reason: proxied.body);
        expect(harness.accountProxyHits, isEmpty);
        expect(proxied.headers['access-control-allow-origin'], isNull);
      }),
    );

    test('a loopback origin from a non-loopback socket peer needs that peer to '
        'be a live device address', () async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final addresses = [
        for (final interface in interfaces)
          for (final address in interface.addresses) address.address,
      ];
      if (addresses.isEmpty) {
        markTestSkipped(
          'No non-loopback IPv4 address; the LAN peer case was not '
          'exercised',
        );
        return;
      }
      final peer = addresses.first;
      const origin = 'http://localhost:3000';
      const path = '/api/v1/webui/skins/update';

      for (final protected in [false, true]) {
        await http.runWithClient(() async {
          final harness = await ExtensionManagementHarness.start(
            requireExtensionManagementAuthorization: protected,
          );
          try {
            final before = await harness.extensionState();
            final refused = await harness.externalRequestFrom(
              peer,
              'POST',
              path,
              bearer: protected ? managerToken : null,
              headers: {'origin': origin, 'host': 'localhost:${harness.port}'},
            );
            expect(
              refused.status,
              403,
              reason: '$peer protected=$protected: ${refused.body}',
            );
            expect(jsonDecode(refused.body), {
              'error': refusedError,
              'remedy': crossOriginRequestRemedy,
            });
            expect(
              refused.headers['access-control-allow-origin'],
              isNull,
              reason: 'protected=$protected',
            );
            expect(await harness.extensionState(), before);
            expect(harness.skins.mutations, isEmpty);

            harness.skinServer.browserOriginAddresses = {peer};
            final sameDevice = await harness.externalRequestFrom(
              peer,
              'POST',
              path,
              bearer: protected ? managerToken : null,
              headers: const {'origin': origin},
            );
            expect(
              sameDevice.status,
              200,
              reason: '$peer protected=$protected: ${sameDevice.body}',
            );
            expect(harness.skins.mutations, ['checkForSkinUpdates']);

            harness.skinServer.browserOriginAddresses = const {};
            final retired = await harness.externalRequestFrom(
              peer,
              'POST',
              path,
              bearer: protected ? managerToken : null,
              headers: const {'origin': origin},
            );
            expect(
              retired.status,
              403,
              reason: '$peer protected=$protected: ${retired.body}',
            );
            expect(harness.skins.mutations, hasLength(1));
          } finally {
            await harness.dispose();
          }
        }, () => FakeGitHub().client);
      }
    });

    test(
      'the live skin port and the API listener port stay trusted',
      () => withProtected((harness) async {
        final skinOrigin = 'http://localhost:${harness.skinServer.port}';
        final apiOrigin = 'http://localhost:${harness.port}';
        for (final origin in [skinOrigin, apiOrigin]) {
          final outcome = await harness.externalRequest(
            'POST',
            '/api/v1/webui/skins/update',
            bearer: managerToken,
            headers: {'origin': origin},
          );
          expect(outcome.status, 200, reason: '$origin: ${outcome.body}');
          expect(
            outcome.headers['access-control-allow-origin'],
            origin,
            reason: origin,
          );
        }
        expect(harness.skins.mutations, [
          'checkForSkinUpdates',
          'checkForSkinUpdates',
        ]);

        harness.skinServer.serving = false;
        final retired = await harness.externalRequest(
          'POST',
          '/api/v1/webui/skins/update',
          bearer: managerToken,
          headers: {'origin': skinOrigin},
        );
        expect(retired.status, 403, reason: retired.body);
        expect(harness.skins.mutations, hasLength(2));
      }),
    );
  });
}

void expectPluginManagementRefused(ProbeOutcome outcome, {String? reason}) {
  expect(outcome.status, 403, reason: reason ?? '$outcome');
  expect(outcome.jsonBody, {
    'error': allOf(
      contains('cannot manage plugins or skins through fetch'),
      contains('Use host.localApi instead'),
      contains('manage.extensions'),
    ),
    'code': 'plugin_management_forbidden',
  }, reason: reason);
}

void expectPluginDataRefused(ProbeOutcome outcome, {String? reason}) {
  expect(outcome.status, 403, reason: reason ?? '$outcome');
  expect(outcome.jsonBody, {
    'error': allOf(
      contains('cannot back up, restore or sync app data'),
      contains('host.storage'),
    ),
    'code': 'plugin_data_forbidden',
  }, reason: reason);
}

Future<void> expectRawHostApiSocketRefused(
  ExtensionManagementHarness harness,
  String pluginId,
) async {
  for (final host in ['127.0.0.1', 'localhost']) {
    final outcome = await harness.probe(
      pluginId,
      'host.transport.open({ kind: "tcp", host: "$host", port: ${harness.port} })',
    );
    expect(outcome.resolved, isFalse, reason: '$host: $outcome');
    expect(
      outcome.errorMessage,
      contains('cannot open raw connections to the host API'),
      reason: host,
    );
  }
}
