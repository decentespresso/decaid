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
import 'plugin_test_helpers.dart' show useEmptyAssetBundle;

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
  setUp(useEmptyAssetBundle);

  var seq = 0;
  String uniqueId(String name) => '$name${++seq}.reaplugin';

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
      final marker = await harness.externalRequestFrom(
        host,
        'GET',
        fixtureMarker,
      );
      expect(marker.status, 200, reason: marker.body);
      expect(marker.body, 'marker');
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
      expect(gitHub.requests.length, pollsBefore);
      expect(
        harness.sourceService.sourceFor(pluginId)?.lastChecked,
        checkedBefore,
      );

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
