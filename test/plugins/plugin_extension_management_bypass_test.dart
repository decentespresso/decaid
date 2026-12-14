import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';

import 'extension_management_harness.dart';
import 'plugin_test_helpers.dart' show useEmptyAssetBundle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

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
