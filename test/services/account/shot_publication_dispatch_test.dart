import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

class _FailingCredentialStore extends FakeCredentialStore {
  String? failingWriteKey;
  int? remainingWriteFailures;

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == failingWriteKey && (remainingWriteFailures ?? 0) > 0) {
      remainingWriteFailures = remainingWriteFailures! - 1;
      throw StateError('write failed');
    }
    await super.write(key: key, value: value);
  }
}

class _GatedCredentialStore extends FakeCredentialStore {
  Future<void> Function(String key)? onRead;

  @override
  Future<String?> read({required String key}) async {
    final value = await super.read(key: key);
    await onRead?.call(key);
    return value;
  }
}

class _ResponseBodyFailureClient extends http.BaseClient {
  int sends = 0;
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    requests.add(request);
    final body = StreamController<List<int>>();
    scheduleMicrotask(() {
      body.add(utf8.encode('{"partial":true}'));
      body.addError(StateError('response body failed'));
      body.close();
    });
    return http.StreamedResponse(body.stream, 200, request: request);
  }

  @override
  void close() {}
}

class _NoBrowser implements OAuthBrowserAdapter {
  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}
}

void main() {
  group('legacy account-service dispatch', () {
    late _GatedCredentialStore store;
    late DecentAccountService account;
    late DecentProxyService proxy;
    late ShotPublicationGrantStore grants;
    late _FailingCredentialStore grantStore;
    late Map<String, ProxyCaller> tokens;
    late List<http.Request> shareRequests;
    late bool live;
    late ShotPublicationHostView activeView;
    late int promptCount;

    ShotPublicationHostSession session() =>
        ShotPublicationHostSession(port: 3001, isLive: () => live);

    ShotPublicationAuthorizer authorizer() => ShotPublicationAuthorizer(
      grants: grants,
      prompt: (_) async {
        promptCount++;
        return ShotPublicationChoice.publishOnce;
      },
      currentAccountId: account.currentAccountId,
      accountGeneration: () => account.authenticationGeneration,
      resolveToken: (token) => tokens[token],
      activeHostView: () => activeView,
    );

    late ShotPublicationService service;

    setUp(() async {
      store = _GatedCredentialStore();
      await store.write(key: 'email', value: 'user@example.com');
      await store.write(key: 'password', value: 'stable-token');
      shareRequests = [];
      promptCount = 0;
      final accountClient = MockClient((request) async {
        switch (request.url.path) {
          case '/support/api/login_test':
            return http.Response('stable-token', 200);
          case '/support/api/sn':
            return http.Response('6262 DE-DE1PRO', 200);
          case '/support/api/shot_share':
            shareRequests.add(request);
            return http.Response(
              '{"url":"https://decentespresso.com/shot/DE1-123/1700000123"}',
              200,
            );
          default:
            return http.Response('{}', 200);
        }
      });
      addTearDown(accountClient.close);
      account = DecentAccountService(
        httpClient: accountClient,
        credentialStore: store,
      );
      expect(await account.login('user@example.com', 'password'), isTrue);

      final proxyClient = MockClient((_) async {
        return http.Response('{}', 200);
      });
      addTearDown(proxyClient.close);
      proxy = DecentProxyService(
        httpClient: proxyClient,
        accountService: account,
        requireConsent: (_) async => fail('read consent must not be asked'),
      );
      grantStore = _FailingCredentialStore();
      grants = ShotPublicationGrantStore(credentialStore: grantStore);
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'user@example.com',
        installationId: 'install-1',
      );
      tokens = {
        'skin-token': const ProxyCaller(
          id: 'skin:streamline',
          scopes: {ProxyTokenService.scopeAccountProxy},
          label: 'Streamline',
        ),
      };
      live = true;
      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-1',
        port: 3001,
        servingGeneration: 1,
      );
      service = ShotPublicationService(authorizer: authorizer(), proxy: proxy);
    });

    Future<void> armCredentialReadGate(
      Completer<void> started,
      Completer<void> resume,
    ) async {
      var passwordReads = 0;
      store.onRead = (key) async {
        if (key != 'password') return;
        passwordReads++;
        if (passwordReads != 2) return;
        store.onRead = null;
        started.complete();
        await resume.future;
      };
    }

    test(
      'revoking the grant during the delayed credential read blocks share',
      () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        await armCredentialReadGate(started, resume);

        final publishing = service.publishFromHost(
          session: session(),
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await started.future;
        await grants.revoke('skin:streamline', 'user@example.com');
        resume.complete();
        final result = await publishing;

        expect(result.statusCode, 409);
        expect(result.body['code'], 'authorization_changed');
        expect(shareRequests, isEmpty);
      },
    );

    test('a failed revoke prompts instead of using a stale grant', () async {
      grantStore.failingWriteKey = ShotPublicationGrantStore.storageKey;
      grantStore.remainingWriteFailures = 1;
      await expectLater(
        grants.revoke('skin:streamline', 'user@example.com'),
        throwsA(isA<StateError>()),
      );

      final result = await service.publishFromHost(
        session: session(),
        serial: 'DE1-123',
        shotId: '1700000000',
      );

      expect(result.statusCode, 200);
      expect(promptCount, 1);
      expect(shareRequests, hasLength(1));
    });

    test(
      'positive control: an unchanged grant shares once after the read',
      () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        await armCredentialReadGate(started, resume);

        final publishing = service.publishFromHost(
          session: session(),
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await started.future;
        resume.complete();
        final result = await publishing;

        expect(result.statusCode, 200);
        expect(shareRequests, hasLength(1));
      },
    );

    test(
      'revoking the skin token during the delayed read blocks HTTP share',
      () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        await armCredentialReadGate(started, resume);

        final publishing = service.publishFromHttp(
          token: 'skin-token',
          callerId: 'skin:streamline',
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await started.future;
        tokens.remove('skin-token');
        resume.complete();
        final result = await publishing;

        expect(result.statusCode, 409);
        expect(result.body['code'], 'authorization_changed');
        expect(shareRequests, isEmpty);
      },
    );

    test(
      'positive control: HTTP share still works after the delayed read',
      () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        await armCredentialReadGate(started, resume);

        final publishing = service.publishFromHttp(
          token: 'skin-token',
          callerId: 'skin:streamline',
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await started.future;
        resume.complete();
        final result = await publishing;

        expect(result.statusCode, 200);
        expect(shareRequests, hasLength(1));
      },
    );

    test('a disposed view during the delayed read blocks share', () async {
      final started = Completer<void>();
      final resume = Completer<void>();
      await armCredentialReadGate(started, resume);

      final publishing = service.publishFromHost(
        session: session(),
        serial: 'DE1-123',
        shotId: '1700000000',
      );
      await started.future;
      live = false;
      resume.complete();
      final result = await publishing;

      expect(result.statusCode, 409);
      expect(result.body['code'], 'authorization_changed');
      expect(shareRequests, isEmpty);
    });

    test(
      'an account replacement during the delayed read blocks share',
      () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        await armCredentialReadGate(started, resume);

        final publishing = service.publishFromHost(
          session: session(),
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await started.future;
        await account.logout();
        resume.complete();
        final result = await publishing;

        expect(result.statusCode, 409);
        expect(result.body['code'], 'authorization_changed');
        expect(shareRequests, isEmpty);
      },
    );
  });

  group('OAuth renewal dispatch', () {
    test(
      'revoking the grant during token renewal blocks the share request',
      () async {
        final harness = _OAuthHarness();
        await harness.prepare();

        final publishing = harness.service.publishFromHost(
          session: harness.session(),
          serial: 'DE1-123',
          shotId: '1700000000',
        );
        await harness.refreshStarted.future;
        await harness.grants.revoke('skin:streamline', 'acct-1');
        harness.refreshGate.complete();
        final result = await publishing;

        expect(result.statusCode, 409);
        expect(result.body['code'], 'authorization_changed');
        expect(harness.shareRequests, isEmpty);
      },
    );

    test('positive control: renewed OAuth session shares once', () async {
      final harness = _OAuthHarness();
      await harness.prepare();

      final publishing = harness.service.publishFromHost(
        session: harness.session(),
        serial: 'DE1-123',
        shotId: '1700000000',
      );
      await harness.refreshStarted.future;
      harness.refreshGate.complete();
      final result = await publishing;

      expect(result.statusCode, 200);
      expect(harness.shareRequests, hasLength(1));
    });

    test(
      'a response-body transport loss after dispatch returns outcome_unknown',
      () async {
        final harness = _OAuthHarness();
        await harness.prepareAmbiguous();

        final result = await harness.service.publishFromHost(
          session: harness.session(),
          serial: 'DE1-123',
          shotId: '1700000000',
        );

        expect(result.statusCode, 502);
        expect(result.body['code'], 'outcome_unknown');
        expect(
          harness.ambiguousClient.requests.where(
            (request) => request.url.path == '/support/api/shot_share',
          ),
          hasLength(1),
        );
      },
    );
  });
}

class _OAuthHarness {
  final store = _GatedCredentialStore();
  final shareRequests = <http.Request>[];
  final refreshStarted = Completer<void>();
  final refreshGate = Completer<void>();
  late _ResponseBodyFailureClient ambiguousClient;
  late DecentAccountService account;
  late DecentProxyService proxy;
  late ShotPublicationGrantStore grants;
  late ShotPublicationService service;
  late bool live;
  late ShotPublicationHostView activeView;

  ShotPublicationHostSession session() =>
      ShotPublicationHostSession(port: 3001, isLive: () => live);

  Future<void> prepare() async {
    final oauthHttp = MockClient((request) async {
      if (request.url.path.endsWith('/oauth2/token')) {
        if (!refreshStarted.isCompleted) refreshStarted.complete();
        await refreshGate.future;
        return http.Response(
          jsonEncode({
            'access_token': 'at-2',
            'refresh_token': 'rt-2',
            'expires_in': 3600,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/support/api/shot_share') {
        shareRequests.add(request);
        return http.Response(
          '{"url":"https://decentespresso.com/shot/DE1-123/1700000123"}',
          200,
        );
      }
      return http.Response('{}', 200);
    });
    final oauthClient = DecentOAuthClient(
      httpClient: oauthHttp,
      browserAdapter: _NoBrowser(),
      redirectUri: Uri.parse('http://127.0.0.1:8721/callback'),
    );
    final provider = DecentOAuthSessionProvider(
      client: oauthClient,
      credentialStore: store,
      quarantine: store,
    );
    await provider.install(
      DecentOAuthSession(
        tokens: OAuthTokenPair(
          accessToken: 'at-1',
          refreshToken: 'rt-1',
          expiresAt: DateTime.now().add(const Duration(seconds: 30)),
        ),
        identity: const DecentAccountIdentity(
          accountId: 'acct-1',
          email: 'owner@example.com',
        ),
      ),
    );
    final accountHttp = MockClient((_) async => http.Response('{}', 200));
    account = DecentAccountService(
      httpClient: accountHttp,
      credentialStore: store,
      oauthClient: oauthClient,
      oauthSessionProvider: provider,
    );
    await account.initialize();

    proxy = DecentProxyService(
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      accountService: account,
      requireConsent: (_) async => fail('read consent must not be asked'),
    );
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    await grants.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
      installationId: 'install-1',
    );
    live = true;
    activeView = const ShotPublicationHostView(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      installationId: 'install-1',
      port: 3001,
      servingGeneration: 1,
    );
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: (_) async => ShotPublicationChoice.publishOnce,
      currentAccountId: account.currentAccountId,
      accountGeneration: () => account.authenticationGeneration,
      resolveToken: (token) => token == 'skin-token'
          ? const ProxyCaller(
              id: 'skin:streamline',
              scopes: {ProxyTokenService.scopeAccountProxy},
              label: 'Streamline',
            )
          : null,
      activeHostView: () => activeView,
    );
    service = ShotPublicationService(authorizer: authorizer, proxy: proxy);
  }

  Future<void> prepareAmbiguous() async {
    ambiguousClient = _ResponseBodyFailureClient();
    final oauthClient = DecentOAuthClient(
      httpClient: ambiguousClient,
      browserAdapter: _NoBrowser(),
      redirectUri: Uri.parse('http://127.0.0.1:8721/callback'),
    );
    final provider = DecentOAuthSessionProvider(
      client: oauthClient,
      credentialStore: store,
      quarantine: store,
    );
    await provider.install(
      DecentOAuthSession(
        tokens: OAuthTokenPair(
          accessToken: 'at-1',
          refreshToken: 'rt-1',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
        identity: const DecentAccountIdentity(
          accountId: 'acct-1',
          email: 'owner@example.com',
        ),
      ),
    );
    account = DecentAccountService(
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      credentialStore: store,
      oauthClient: oauthClient,
      oauthSessionProvider: provider,
    );
    await account.initialize();
    proxy = DecentProxyService(
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      accountService: account,
      requireConsent: (_) async => fail('read consent must not be asked'),
    );
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    await grants.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
      installationId: 'install-1',
    );
    live = true;
    activeView = const ShotPublicationHostView(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      installationId: 'install-1',
      port: 3001,
      servingGeneration: 1,
    );
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: (_) async => ShotPublicationChoice.publishOnce,
      currentAccountId: account.currentAccountId,
      accountGeneration: () => account.authenticationGeneration,
      resolveToken: (_) => null,
      activeHostView: () => activeView,
    );
    service = ShotPublicationService(authorizer: authorizer, proxy: proxy);
  }
}
