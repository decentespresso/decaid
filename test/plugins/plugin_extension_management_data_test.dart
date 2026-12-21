import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'extension_management_harness.dart';
import 'plugin_test_helpers.dart' show useEmptyAssetBundle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useEmptyAssetBundle);

  var seq = 0;
  String uniqueId(String name) => '$name${++seq}.reaplugin';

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
