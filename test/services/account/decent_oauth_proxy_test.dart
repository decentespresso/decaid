import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';

const String _base = 'https://decentespresso.com';
const String _tokenUrl = '$_base/support/oauth2/token';
const String _legacyEmail = 'owner@example.com';
const String _legacyPassword = 'legacy-token';

final Uri _redirect = Uri.parse('com.decentespresso.decaid:/oauth2redirect');

class _MemoryStore implements CredentialStore {
  _MemoryStore([Map<String, String>? values])
    : values = <String, String>{...?values};

  final Map<String, String> values;

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

/// A client that keeps the request objects the service really sent, so the
/// authentication header and request flags are observed exactly as dispatched.
class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;

  final List<({http.BaseRequest request, List<int> body})> sent = [];

  List<({http.BaseRequest request, List<int> body})> forPath(String path) =>
      sent.where((entry) => entry.request.url.path == path).toList();

  /// Requests to [path] dispatched after [from] entries were already sent.
  List<({http.BaseRequest request, List<int> body})> forPathSince(
    String path,
    int from,
  ) =>
      sent.skip(from).where((entry) => entry.request.url.path == path).toList();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().toBytes();
    sent.add((request: request, body: body));
    return _handler(request);
  }
}

class _UnusedBrowser implements OAuthBrowserAdapter {
  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}
}

http.StreamedResponse _respond(
  String body,
  int status, [
  Map<String, String>? headers,
]) {
  final bytes = utf8.encode(body);
  return http.StreamedResponse(
    Stream<List<int>>.value(bytes),
    status,
    contentLength: bytes.length,
    headers: headers ?? const <String, String>{},
  );
}

class _World {
  _World({Map<String, String>? stored}) : store = _MemoryStore(stored) {
    httpClient = _RecordingClient(_handle);
    oauthClient = DecentOAuthClient(
      httpClient: httpClient,
      browserAdapter: _UnusedBrowser(),
      redirectUri: _redirect,
    );
    provider = DecentOAuthSessionProvider(
      client: oauthClient,
      credentialStore: store,
    );
  }

  final _MemoryStore store;
  late final _RecordingClient httpClient;
  late final DecentOAuthClient oauthClient;
  late final DecentOAuthSessionProvider provider;

  Future<http.StreamedResponse> Function(http.BaseRequest request)? override;

  List<String> consentCalls = [];
  int snStatus = 200;
  String snBody = '6262 DE-DE1PRO';
  String snLocation = '';
  int shotStatus = 200;
  String shotBody = '{"ok":true}';
  Map<String, String> shotHeaders = const {};
  int tokenCalls = 0;

  DecentAccountService service() => DecentAccountService(
    httpClient: httpClient,
    credentialStore: store,
    baseUrl: _base,
    oauthClient: oauthClient,
    oauthSessionProvider: provider,
  );

  DecentProxyService proxy(
    DecentAccountService account, {
    Future<bool> Function(String callerId)? requireConsent,
    Set<String>? allowedPrefixes,
  }) => DecentProxyService(
    httpClient: httpClient,
    accountService: account,
    requireConsent:
        requireConsent ??
        (callerId) async {
          consentCalls.add(callerId);
          return true;
        },
    baseUrl: _base,
    allowedPrefixes: allowedPrefixes ?? const {'support/api/'},
  );

  Future<void> installSession({
    String accessToken = 'at-1',
    String accountId = 'acct-1',
  }) => provider.install(
    DecentOAuthSession(
      tokens: OAuthTokenPair(
        accessToken: accessToken,
        refreshToken: 'rt-1',
        expiresAt: clock.now().add(const Duration(hours: 1)),
      ),
      identity: DecentAccountIdentity(
        accountId: accountId,
        email: _legacyEmail,
      ),
    ),
  );

  Future<http.StreamedResponse> _handle(http.BaseRequest request) async {
    final custom = override;
    if (custom != null) return custom(request);
    final path = request.url.path;
    if (request.url.toString() == _tokenUrl) {
      tokenCalls++;
      return _respond(
        jsonEncode(<String, Object?>{
          'access_token': 'at-refreshed-$tokenCalls',
          'refresh_token': 'rt-refreshed-$tokenCalls',
          'expires_in': 3600,
        }),
        200,
      );
    }
    switch (path) {
      case '/support/api/account':
        return _respond(
          jsonEncode(<String, Object?>{'account_id': 'acct-1'}),
          200,
        );
      case '/support/api/sn':
        return _respond(snBody, snStatus, {
          if (snLocation.isNotEmpty) 'location': snLocation,
        });
      case '/support/api/shot_upload':
        return _respond(shotBody, shotStatus, shotHeaders);
      case '/support/api/applog_upload':
        return _respond('', 200);
      case '/support/api/logout':
        return _respond('', 204);
    }
    return _respond('ok', 200);
  }
}

void main() {
  test('a plugin shot upload carries Bearer only after consent', () async {
    final world = _World();
    await world.installSession();
    final account = world.service();
    await account.initialize();
    await account.accountReady;

    var shotUploadsAtConsent = -1;
    final proxy = world.proxy(
      account,
      requireConsent: (callerId) async {
        world.consentCalls.add(callerId);
        shotUploadsAtConsent = world.httpClient
            .forPath('/support/api/shot_upload')
            .length;
        return true;
      },
    );

    final result = await proxy.proxyPost(
      callerId: 'plugin:shot-upload.reaplugin',
      path: 'support/api/shot_upload',
      query: {'replace': '1'},
      body: '{"id":1}',
      contentType: 'application/json',
      gzipBody: false,
    );

    expect(result.statusCode, 200);
    expect(result.body, '{"ok":true}');
    expect(world.consentCalls, ['plugin:shot-upload.reaplugin']);
    final upload = world.httpClient.forPath('/support/api/shot_upload');
    expect(upload, hasLength(1));
    expect(
      shotUploadsAtConsent,
      0,
      reason: 'no authenticated request may precede consent',
    );
    expect(upload.single.request.headers['authorization'], 'Bearer at-1');
    expect(upload.single.request.followRedirects, isFalse);
    expect(upload.single.request.method, 'POST');
    expect(upload.single.request.url.queryParameters, {'replace': '1'});
    expect(upload.single.request.headers['content-type'], 'application/json');
    expect(utf8.decode(upload.single.body), '{"id":1}');
  });

  test('the same proxy path keeps Basic for a legacy credential', () async {
    final world = _World(
      stored: <String, String>{
        'email': _legacyEmail,
        'password': _legacyPassword,
      },
    );
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    final proxy = world.proxy(account);

    final result = await proxy.proxyPost(
      callerId: 'plugin:shot-upload.reaplugin',
      path: 'support/api/shot_upload',
      body: '{}',
      contentType: 'application/json',
    );

    expect(result.statusCode, 200);
    final upload = world.httpClient.forPath('/support/api/shot_upload');
    expect(upload, hasLength(1));
    expect(
      upload.single.request.headers['authorization'],
      'Basic ${base64Encode(utf8.encode('$_legacyEmail:$_legacyPassword'))}',
    );
    expect(upload.single.request.followRedirects, isFalse);
  });

  test('denied consent never reaches the account API', () async {
    final world = _World();
    await world.installSession();
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    final proxy = world.proxy(account, requireConsent: (_) async => false);
    final before = world.httpClient.sent.length;

    await expectLater(
      proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
      throwsA(isA<DecentProxyConsentDeniedException>()),
    );
    expect(world.httpClient.forPathSince('/support/api/sn', before), isEmpty);
  });

  test('an unlinked account is reported as not linked', () async {
    final world = _World();
    final account = world.service();
    await account.initialize();
    final proxy = world.proxy(account);

    await expectLater(
      proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
      throwsA(isA<DecentAccountNotLinkedException>()),
    );
    expect(world.httpClient.forPath('/support/api/sn'), isEmpty);
  });

  test('a known-invalid legacy credential is reported as invalid', () async {
    final world = _World(
      stored: <String, String>{
        'email': _legacyEmail,
        'password': _legacyPassword,
      },
    );
    final account = world.service();
    await account.initialize();
    account.reportAuthenticationFailure();
    final proxy = world.proxy(account);

    await expectLater(
      proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
      throwsA(isA<DecentAccountAuthInvalidException>()),
    );
    expect(world.httpClient.forPath('/support/api/sn'), isEmpty);
  });

  test(
    'a legacy 401 through the account service invalidates the credential',
    () async {
      final world = _World(
        stored: <String, String>{
          'email': _legacyEmail,
          'password': _legacyPassword,
        },
      );
      final account = world.service();
      await account.initialize();
      await account.accountReady;
      world.snStatus = 401;
      world.snBody = '';
      final proxy = world.proxy(account);

      final result = await proxy.proxyGet(
        callerId: 'skin',
        path: 'support/api/sn',
      );

      expect(result.statusCode, 401);
      expect(await account.isAuthKnownInvalid(), isTrue);
      final before = world.httpClient.sent.length;
      await expectLater(
        proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
        throwsA(isA<DecentAccountAuthInvalidException>()),
      );
      expect(world.httpClient.forPathSince('/support/api/sn', before), isEmpty);
    },
  );

  test('a session that needs sign-in is reported as not linked', () async {
    final world = _World(
      stored: <String, String>{
        'email': _legacyEmail,
        'password': _legacyPassword,
        kDecentOAuthSessionStoreKey: jsonEncode(<String, Object?>{
          'v': 1,
          'state': 'reauthenticationRequired',
          'reason': 'rejected',
          'accountId': 'acct-1',
        }),
      },
    );
    final account = world.service();
    await account.initialize();
    final proxy = world.proxy(account);

    await expectLater(
      proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
      throwsA(isA<DecentAccountNotLinkedException>()),
    );
    expect(world.httpClient.forPath('/support/api/sn'), isEmpty);
  });

  test('a sign-out during the consent prompt blocks the request', () async {
    final world = _World();
    await world.installSession();
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    final consent = Completer<void>();
    final proxy = world.proxy(
      account,
      requireConsent: (_) async {
        await consent.future;
        return true;
      },
    );
    final before = world.httpClient.sent.length;

    final pending = proxy.proxyGet(callerId: 'skin', path: 'support/api/sn');
    await pumpEventQueue();
    await account.logout();
    consent.complete();

    await expectLater(pending, throwsA(isA<DecentAccountNotLinkedException>()));
    expect(world.httpClient.forPathSince('/support/api/sn', before), isEmpty);
  });

  test('an upstream 401 is relayed without a replay', () async {
    final world = _World();
    await world.installSession();
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    world.shotStatus = 401;
    world.shotBody = '';
    final proxy = world.proxy(account);

    final result = await proxy.proxyPost(
      callerId: 'plugin:shot-upload.reaplugin',
      path: 'support/api/shot_upload',
      body: '{}',
      contentType: 'application/json',
    );

    expect(result.statusCode, 401);
    expect(world.httpClient.forPath('/support/api/shot_upload'), hasLength(1));
    expect(world.tokenCalls, 0);
  });

  test(
    'authorization, cookies and redirect targets are never relayed',
    () async {
      final world = _World();
      await world.installSession();
      final account = world.service();
      await account.initialize();
      await account.accountReady;
      world.shotHeaders = const {
        'content-type': 'application/json',
        'authorization': 'Bearer at-1',
        'set-cookie': 'session=secret',
        'www-authenticate': 'Bearer realm="account"',
        'location': 'https://evil.example/collect',
      };
      final proxy = world.proxy(account);

      final result = await proxy.proxyPost(
        callerId: 'plugin:shot-upload.reaplugin',
        path: 'support/api/shot_upload',
        body: '{}',
        contentType: 'application/json',
      );

      expect(result.headers['content-type'], 'application/json');
      expect(result.headers.containsKey('authorization'), isFalse);
      expect(result.headers.containsKey('set-cookie'), isFalse);
      expect(result.headers.containsKey('www-authenticate'), isFalse);
      expect(result.headers.containsKey('location'), isFalse);
      expect(jsonEncode(result.headers).contains('at-1'), isFalse);
    },
  );

  test('a legacy redirect response is relayed without its target', () async {
    final world = _World(
      stored: <String, String>{
        'email': _legacyEmail,
        'password': _legacyPassword,
      },
    );
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    world.snStatus = 302;
    world.snBody = '';
    world.snLocation = 'https://evil.example/collect';
    final proxy = world.proxy(account);

    final result = await proxy.proxyGet(
      callerId: 'skin',
      path: 'support/api/sn',
    );

    expect(result.statusCode, 302);
    expect(result.headers.containsKey('location'), isFalse);
    expect(
      world.httpClient.forPath('/support/api/sn').last.request.followRedirects,
      isFalse,
    );
  });

  test('an OAuth session never follows an upstream redirect', () async {
    final world = _World();
    await world.installSession();
    final account = world.service();
    await account.initialize();
    await account.accountReady;
    world.snStatus = 302;
    world.snBody = '';
    world.snLocation = 'https://evil.example/collect';
    final proxy = world.proxy(account);

    await expectLater(
      proxy.proxyGet(callerId: 'skin', path: 'support/api/sn'),
      throwsA(
        isA<DecentOAuthException>().having(
          (error) => error.kind,
          'kind',
          DecentOAuthErrorKind.invalidServerResponse,
        ),
      ),
    );
    final request = world.httpClient.forPath('/support/api/sn').last.request;
    expect(request.followRedirects, isFalse);
    expect(request.headers['authorization'], 'Bearer at-1');
  });

  group('session management routes', () {
    for (final path in <String>[
      'support/api/logout',
      'support/api/%6Cogout',
      'support/api/logout/family',
      'support/api/login',
      'support/api/login_test',
      'support/oauth2/token',
      'support/api/oauth2/token',
    ]) {
      test('$path is refused before dispatch', () async {
        final world = _World();
        await world.installSession();
        final account = world.service();
        await account.initialize();
        await account.accountReady;
        final proxy = world.proxy(account, allowedPrefixes: const {'support/'});
        final before = world.httpClient.sent.length;

        await expectLater(
          proxy.proxyPost(callerId: 'skin', path: path, body: 'grant_type=x'),
          throwsA(isA<DecentProxyForbiddenPathException>()),
        );
        expect(world.httpClient.sent.skip(before), isEmpty);
      });
    }

    test('a widened allow-list still proxies ordinary reads', () async {
      final world = _World();
      await world.installSession();
      final account = world.service();
      await account.initialize();
      await account.accountReady;
      final proxy = world.proxy(account, allowedPrefixes: const {'support/'});

      final result = await proxy.proxyGet(
        callerId: 'skin',
        path: 'support/api/sn',
      );

      expect(result.statusCode, 200);
      expect(result.body, '6262 DE-DE1PRO');
    });
  });
}
