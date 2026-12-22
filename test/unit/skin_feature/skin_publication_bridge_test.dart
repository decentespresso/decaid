import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/skin_feature/skin_publication_bridge.dart';
import 'package:reaprime/src/skin_feature/skin_webview_composition.dart';
import 'package:reaprime/src/skin_feature/skin_webview_settings.dart';

import '../../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

void main() {
  group('publication host platform support', () {
    test('only platforms with native message provenance are supported', () {
      expect(isSkinPublicationHostPlatform(TargetPlatform.android), isTrue);
      expect(isSkinPublicationHostPlatform(TargetPlatform.iOS), isTrue);
      expect(isSkinPublicationHostPlatform(TargetPlatform.macOS), isTrue);
      expect(isSkinPublicationHostPlatform(TargetPlatform.windows), isFalse);
      expect(isSkinPublicationHostPlatform(TargetPlatform.linux), isFalse);
    });

    test('unverified platforms never call the Android feature check', () async {
      var called = false;
      for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
        final supported = await resolveSkinPublicationHostSupport(
          platform: platform,
          androidWebMessageListenerSupported: () async {
            called = true;
            return true;
          },
        );
        expect(supported, isFalse);
      }
      expect(called, isFalse);
    });

    test('Android requires the runtime WEB_MESSAGE_LISTENER feature', () async {
      expect(
        await resolveSkinPublicationHostSupport(
          platform: TargetPlatform.android,
          androidWebMessageListenerSupported: () async => false,
        ),
        isFalse,
      );
      expect(
        await resolveSkinPublicationHostSupport(
          platform: TargetPlatform.android,
          androidWebMessageListenerSupported: () async => true,
        ),
        isTrue,
      );
      expect(
        await resolveSkinPublicationHostSupport(
          platform: TargetPlatform.android,
          androidWebMessageListenerSupported: () async =>
              throw StateError('no platform'),
        ),
        isFalse,
      );
    });

    test('iOS and macOS rely on the plugin native frame information', () async {
      for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
        expect(
          await resolveSkinPublicationHostSupport(
            platform: platform,
            androidWebMessageListenerSupported: () async => false,
          ),
          isTrue,
        );
      }
    });

    test('publication host does not force plugin scripts main-frame only', () {
      final settings = createSkinWebViewSettings(
        platform: TargetPlatform.macOS,
        textureComposition: false,
      );

      expect(settings.pluginScriptsForMainFrameOnly, isFalse);
    });
  });

  group('document-bound host sessions', () {
    const port = 3001;
    const boundView = ShotPublicationHostView(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      installationId: 'install-1',
      port: port,
      servingGeneration: 1,
    );
    late ShotPublicationGrantStore grants;
    late ShotPublicationHostView? activeView;
    late bool live;
    late List<ShotPublicationPromptDetails> prompts;
    late Future<ShotPublicationChoice?> Function() answer;
    late Future<String?> Function() accountId;

    setUp(() {
      grants = ShotPublicationGrantStore(
        credentialStore: FakeCredentialStore(),
      );
      activeView = boundView;
      live = true;
      prompts = [];
      answer = () async => ShotPublicationChoice.publishOnce;
      accountId = () async => 'acct-1';
    });

    ShotPublicationAuthorizer build() => ShotPublicationAuthorizer(
      grants: grants,
      prompt: (details) {
        prompts.add(details);
        return answer();
      },
      currentAccountId: () => accountId(),
      accountGeneration: () => 1,
      resolveToken: (_) => null,
      activeHostView: () => activeView,
    );

    ShotPublicationHostSession session({
      String? installationId = 'install-1',
    }) => ShotPublicationHostSession(
      port: port,
      isLive: () => live,
      boundView: ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: installationId,
        port: port,
        servingGeneration: 1,
      ),
    );

    Future<ShotPublicationAuthorization> authorize(
      ShotPublicationAuthorizer authorizer, {
      String shotId = '1700000000',
      ShotPublicationHostSession? hostSession,
    }) => authorizer.authorizeFromHost(
      session: hostSession ?? session(),
      serial: 'DE1-123',
      shotId: shotId,
    );

    test('a bound document rejects a replacement installation', () async {
      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-2',
        port: port,
        servingGeneration: 1,
      );

      await expectLater(
        authorize(build()),
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(prompts, isEmpty);
      expect(await grants.list('acct-1'), isEmpty);
    });

    test('a bound document rejects a new serving generation', () async {
      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-1',
        port: port,
        servingGeneration: 2,
      );

      await expectLater(
        authorize(build()),
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(prompts, isEmpty);
    });

    test(
      'a bound document without an identity never adopts one later',
      () async {
        activeView = boundView;
        answer = () async => ShotPublicationChoice.alwaysAllow;

        final authorization = await authorize(
          build(),
          hostSession: session(installationId: null),
        );

        expect(prompts.single.offerAlwaysAllow, isFalse);
        expect(authorization.installationId, isNull);
        expect(await grants.list('acct-1'), isEmpty);
      },
    );

    test('a matching bound document uses and stores a grant', () async {
      answer = () async => ShotPublicationChoice.alwaysAllow;
      final authorizer = build();

      await authorize(authorizer);
      await authorize(authorizer, shotId: '1700000001');

      expect(prompts, hasLength(1));
      expect(
        await grants.has('skin:streamline', 'install-1', 'acct-1'),
        isTrue,
      );
    });

    test('a served-view change during authorization check refuses before '
        'prompting', () async {
      final accountRead = Completer<String?>();
      accountId = () => accountRead.future;
      final authorizer = build();

      final pending = authorize(authorizer);
      await Future<void>.delayed(Duration.zero);
      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-2',
        port: port,
        servingGeneration: 1,
      );
      accountRead.complete('acct-1');

      await expectLater(
        pending,
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(prompts, isEmpty);
      expect(await grants.list('acct-1'), isEmpty);
    });

    test('a revocation during the awaited account read refuses a grant '
        'approval instead of re-minting it', () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
        installationId: 'install-1',
      );
      var reads = 0;
      final secondRead = Completer<void>();
      final pendingRead = Completer<String?>();
      final authorizer = ShotPublicationAuthorizer(
        grants: grants,
        prompt: (details) {
          prompts.add(details);
          return answer();
        },
        currentAccountId: () {
          reads++;
          if (reads == 1) return Future.value('acct-1');
          if (!secondRead.isCompleted) secondRead.complete();
          return pendingRead.future;
        },
        accountGeneration: () => 1,
        resolveToken: (_) => null,
        activeHostView: () => activeView,
      );

      final approving = authorize(authorizer);
      final expectation = expectLater(
        approving,
        throwsA(isA<ShotPublicationChangedException>()),
      );
      await secondRead.future;
      await grants.revoke('skin:other', 'acct-9');
      pendingRead.complete('acct-1');

      await expectation;
      expect(prompts, isEmpty);
    });

    for (final choice in [
      ShotPublicationChoice.publishOnce,
      ShotPublicationChoice.alwaysAllow,
    ]) {
      test('a revocation during the post-prompt check refuses '
          '${choice.name} instead of re-minting it', () async {
        answer = () async => choice;
        var reads = 0;
        final secondRead = Completer<void>();
        final pendingRead = Completer<String?>();
        final authorizer = ShotPublicationAuthorizer(
          grants: grants,
          prompt: (details) {
            prompts.add(details);
            return answer();
          },
          currentAccountId: () {
            reads++;
            if (reads == 1) return Future.value('acct-1');
            if (!secondRead.isCompleted) secondRead.complete();
            return pendingRead.future;
          },
          accountGeneration: () => 1,
          resolveToken: (_) => null,
          activeHostView: () => activeView,
        );

        final approving = authorize(authorizer);
        final expectation = expectLater(
          approving,
          throwsA(isA<ShotPublicationChangedException>()),
        );
        await secondRead.future;
        await grants.revoke('skin:other', 'acct-9');
        pendingRead.complete('acct-1');

        await expectation;
        expect(prompts, hasLength(1));
        expect(await grants.list('acct-1'), isEmpty);
      });
    }

    test('publishFromHost reports authorization_changed when context '
        'disappears during setup with zero upstream calls', () async {
      final store = FakeCredentialStore();
      await store.write(key: 'email', value: 'user@example.com');
      await store.write(key: 'password', value: 'secret');
      final upstream = <http.Request>[];
      final proxy = DecentProxyService(
        httpClient: MockClient((request) async {
          upstream.add(request);
          return http.Response(
            '{"url":"https://decentespresso.com/shot/DE1-123/1700000123"}',
            200,
          );
        }),
        credentialStore: store,
        requireConsent: (_) async => fail('read consent must not be asked'),
      );
      final setUp = Completer<void>();
      final release = Completer<void>();
      final service = ShotPublicationService(
        authorizer: build(),
        proxy: proxy,
        beforeHostAuthorization: () async {
          setUp.complete();
          await release.future;
          live = false;
        },
      );

      final publishing = service.publishFromHost(
        session: session(),
        serial: 'DE1-123',
        shotId: '1700000000',
      );
      await setUp.future;
      release.complete();

      final result = await publishing;
      expect(result.statusCode, 409);
      expect(result.body['code'], 'authorization_changed');
      expect(upstream, isEmpty);
      expect(prompts, isEmpty);
    });
  });

  group('native host message validation', () {
    const port = 3001;
    late List<ShotPublicationHostSession> publishedSessions;
    late String? publishedSerial;
    late String? publishedShotId;
    late ShotPublicationHostSession? session;
    late Future<ShotPublicationResult> Function() result;

    setUp(() {
      publishedSessions = [];
      publishedSerial = null;
      publishedShotId = null;
      session = ShotPublicationHostSession(port: port, isLive: () => true);
      result = () async => const ShotPublicationResult(200, {
        'shared': true,
        'url': 'https://decentespresso.com/shot/DE1-123/1700000123',
      });
    });

    SkinPublicationBridge bridge() => SkinPublicationBridge(
      port: port,
      currentSession: () => session,
      publish: (hostSession, {required serial, required shotId}) {
        publishedSessions.add(hostSession);
        publishedSerial = serial;
        publishedShotId = shotId;
        return result();
      },
    );

    String envelope({
      int id = 1,
      Object? serial = 'DE1-123',
      Object? shotId = '1700000000',
    }) => jsonEncode({'id': id, 'serial': serial, 'shotId': shotId});

    Future<Map<String, dynamic>> send({
      Object? data,
      WebUri? sourceOrigin,
      bool omitOrigin = false,
      bool isMainFrame = true,
    }) async {
      final replies = <String>[];
      final origin = omitOrigin
          ? null
          : sourceOrigin ?? WebUri('http://localhost:$port');
      await bridge().handleNativeMessage(
        data: data ?? envelope(),
        sourceOrigin: origin,
        isMainFrame: isMainFrame,
        reply: replies.add,
      );
      expect(replies, hasLength(1));
      return jsonDecode(replies.single) as Map<String, dynamic>;
    }

    test('accepts a live main frame on the served skin origin', () async {
      final reply = await send();

      expect(reply['id'], 1);
      expect(reply['status'], 200);
      expect(reply['body'], {
        'shared': true,
        'url': 'https://decentespresso.com/shot/DE1-123/1700000123',
      });
      expect(publishedSessions, hasLength(1));
      expect(publishedSerial, 'DE1-123');
      expect(publishedShotId, '1700000000');
    });

    test('rejects a subframe message', () async {
      final reply = await send(isMainFrame: false);

      expect(reply['status'], 403);
      expect((reply['body'] as Map)['code'], 'not_permitted');
      expect(publishedSessions, isEmpty);
    });

    for (final origin in [
      null,
      WebUri('http://localhost:3002'),
      WebUri('http://127.0.0.1:3001'),
      WebUri('https://localhost:3001'),
      WebUri('http://localhost:3001/path'),
      WebUri('http://user@localhost:3001'),
      WebUri('http://localhost:3001?x=1'),
    ]) {
      test('rejects native origin $origin', () async {
        final reply = await send(
          sourceOrigin: origin,
          omitOrigin: origin == null,
        );

        expect(reply['status'], 403);
        expect((reply['body'] as Map)['code'], 'not_permitted');
        expect(publishedSessions, isEmpty);
      });
    }

    test('rejects a stale or missing live session', () async {
      session = null;
      expect((await send())['status'], 409);
      expect(publishedSessions, isEmpty);

      session = ShotPublicationHostSession(port: port, isLive: () => false);
      final reply = await send();
      expect(reply['status'], 409);
      expect((reply['body'] as Map)['code'], 'authorization_changed');
      expect(publishedSessions, isEmpty);
    });

    test('rejects a session for another port', () async {
      session = ShotPublicationHostSession(port: port + 1, isLive: () => true);

      final reply = await send();

      expect(reply['status'], 409);
      expect(publishedSessions, isEmpty);
    });

    for (final data in [
      'null',
      17,
      '',
      'not json',
      '[]',
      '{"serial":"DE1-123"}',
      '{"id":-1,"serial":"DE1-123","shotId":"1700000000"}',
      '{"id":"1","serial":"DE1-123","shotId":"1700000000"}',
      '{"id":1,"serial":17,"shotId":"1700000000"}',
      '{"id":1,"serial":"DE1-123","shotId":"1700000000","extra":true}',
    ]) {
      test('rejects malformed native payload $data', () async {
        final reply = await send(data: data, omitOrigin: true);

        expect(reply['status'], 400);
        expect((reply['body'] as Map)['code'], 'invalid_request');
        expect(publishedSessions, isEmpty);
      });
    }

    test('rejects a missing message payload', () async {
      final replies = <String>[];
      await bridge().handleNativeMessage(
        data: null,
        sourceOrigin: WebUri('http://localhost:$port'),
        isMainFrame: true,
        reply: replies.add,
      );

      expect(replies, hasLength(1));
      final reply = jsonDecode(replies.single) as Map<String, dynamic>;
      expect(reply['status'], 400);
      expect(publishedSessions, isEmpty);
    });

    test('passes an uncertain outcome through without retrying', () async {
      var calls = 0;
      result = () async {
        calls++;
        return const ShotPublicationResult(502, {
          'error': 'unknown',
          'code': 'outcome_unknown',
        });
      };

      final reply = await send();

      expect(reply['status'], 502);
      expect((reply['body'] as Map)['code'], 'outcome_unknown');
      expect(calls, 1);
    });

    test(
      'fails closed without fallback when the host callback throws',
      () async {
        var calls = 0;
        result = () async {
          calls++;
          throw StateError('internal');
        };

        final reply = await send();

        expect(reply['status'], 500);
        expect((reply['body'] as Map)['code'], 'error');
        expect(calls, 1);
      },
    );
  });

  group('verified bridge publication results', () {
    const port = 3001;
    const validUrl = 'https://decentespresso.com/shot/DE1-123/1700000123';
    const boundView = ShotPublicationHostView(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      installationId: 'install-1',
      port: port,
      servingGeneration: 1,
    );
    late FakeCredentialStore accountStore;
    late ShotPublicationGrantStore grants;
    late List<http.Request> upstream;
    late Future<http.Response> Function(http.Request) respond;
    late int promptCount;
    late bool live;
    late ShotPublicationHostView activeView;
    late SkinPublicationBridge bridge;

    setUp(() async {
      accountStore = FakeCredentialStore();
      await accountStore.write(key: 'email', value: 'user@example.com');
      await accountStore.write(key: 'password', value: 'secret');
      grants = ShotPublicationGrantStore(
        credentialStore: FakeCredentialStore(),
      );
      upstream = [];
      respond = (_) async => http.Response('{"url":"$validUrl"}', 200);
      promptCount = 0;
      live = true;
      activeView = boundView;
      final proxy = DecentProxyService(
        httpClient: MockClient((request) {
          upstream.add(request);
          return respond(request);
        }),
        credentialStore: accountStore,
        requireConsent: (_) async => fail('read consent must not be asked'),
      );
      final authorizer = ShotPublicationAuthorizer(
        grants: grants,
        prompt: (_) async {
          promptCount++;
          return ShotPublicationChoice.publishOnce;
        },
        currentAccountId: () async => await accountStore.read(key: 'email'),
        accountGeneration: () => 1,
        resolveToken: (_) => null,
        activeHostView: () => activeView,
      );
      final service = ShotPublicationService(
        authorizer: authorizer,
        proxy: proxy,
      );
      bridge = SkinPublicationBridge(
        port: port,
        currentSession: () => ShotPublicationHostSession(
          port: port,
          isLive: () => live,
          boundView: boundView,
        ),
        publish: (session, {required serial, required shotId}) => service
            .publishFromHost(session: session, serial: serial, shotId: shotId),
      );
    });

    Future<Map<String, dynamic>> send({
      Object? data,
      WebUri? sourceOrigin,
      bool omitOrigin = false,
      bool isMainFrame = true,
    }) async {
      final replies = <String>[];
      final origin = omitOrigin
          ? null
          : sourceOrigin ?? WebUri('http://localhost:$port');
      await bridge.handleNativeMessage(
        data:
            data ??
            jsonEncode({'id': 1, 'serial': 'DE1-123', 'shotId': '1700000000'}),
        sourceOrigin: origin,
        isMainFrame: isMainFrame,
        reply: replies.add,
      );
      expect(replies, hasLength(1));
      return jsonDecode(replies.single) as Map<String, dynamic>;
    }

    for (final entry in {
      'JSON': '{"url":"$validUrl"}',
      'plain-text': '  $validUrl\n',
    }.entries) {
      test(
        'delivers a ${entry.key} upstream link once through the bridge',
        () async {
          respond = (_) async => http.Response(entry.value, 200);

          final reply = await send();

          expect(reply['status'], 200);
          expect(reply['body'], {'shared': true, 'url': validUrl});
          expect(upstream, hasLength(1));
          expect(promptCount, 1);
        },
      );
    }

    for (final (label, response, leaked) in [
      ('missing', http.Response('{"ok":true}', 200), null),
      ('malformed', http.Response('{"url":"not a url"}', 200), 'not a url'),
      (
        'untrusted host',
        http.Response(
          '{"url":"https://evil.example/shot/DE1-123/1700000123"}',
          200,
        ),
        'https://evil.example/shot/DE1-123/1700000123',
      ),
      (
        'dot segment',
        http.Response(
          '{"url":"https://decentespresso.com/shot/DE1-123/.."}',
          200,
        ),
        'https://decentespresso.com/shot/DE1-123/..',
      ),
      ('invalid UTF-8', http.Response.bytes([0xff, 0xfe, 0x7b], 200), null),
    ]) {
      test(
        'maps an upstream 2xx with $label link to outcome_unknown',
        () async {
          respond = (_) async => response;
          final reply = await send();

          expect(reply['status'], 502);
          final body = reply['body'] as Map<String, dynamic>;
          expect(body['code'], 'outcome_unknown');
          expect(body['error'], contains('may already be public'));
          expect(body.containsKey('url'), isFalse);
          if (leaked != null) {
            expect(jsonEncode(reply), isNot(contains(leaked)));
          }
          expect(upstream, hasLength(1));
          expect(promptCount, 1);
        },
      );
    }

    test(
      'an active grant publishes once through the verified bridge',
      () async {
        await grants.grant(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          accountId: 'user@example.com',
          installationId: 'install-1',
        );

        final reply = await send();

        expect(reply['status'], 200);
        expect(reply['body'], {'shared': true, 'url': validUrl});
        expect(promptCount, 0);
        expect(upstream, hasLength(1));
        expect(await grants.list('user@example.com'), hasLength(1));
      },
    );

    test('a stale or untrusted frame cannot use the active grant', () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'user@example.com',
        installationId: 'install-1',
      );

      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-2',
        port: port,
        servingGeneration: 1,
      );
      final replaced = await send();
      activeView = boundView;
      live = false;
      final stale = await send();
      final subframe = await send(isMainFrame: false);
      final wrongOrigin = await send(
        sourceOrigin: WebUri('http://localhost:3002'),
      );
      final missingOrigin = await send(omitOrigin: true);

      for (final reply in [replaced, stale]) {
        expect(reply['status'], 409);
        expect((reply['body'] as Map)['code'], 'authorization_changed');
      }
      for (final reply in [subframe, wrongOrigin, missingOrigin]) {
        expect(reply['status'], 403);
        expect((reply['body'] as Map)['code'], 'not_permitted');
      }
      expect(promptCount, 0);
      expect(upstream, isEmpty);
    });
  });
}
