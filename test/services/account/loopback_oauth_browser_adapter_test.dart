import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/loopback_oauth_browser_adapter.dart';

const int kCallbackPort = 8721;
const String kCallbackPath = '/callback';
const String kState = 'state-marker-4f3a';
final Uri kRedirect = Uri.parse(
  'http://127.0.0.1:$kCallbackPort$kCallbackPath',
);
final Uri kAuthorization = Uri.parse(
  'https://decentespresso.com/support/oauth2/authorize?client_id=decaid'
  '&state=$kState',
);
const String kAuthority = '127.0.0.1:$kCallbackPort';

String request(
  String requestLine, {
  String authority = kAuthority,
  String extraHeaders = '',
}) =>
    '$requestLine HTTP/1.1\r\n'
    'Host: $authority\r\n'
    'Connection: close\r\n'
    '$extraHeaders'
    '\r\n';

Future<String> send(String rawRequest) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    kCallbackPort,
    timeout: const Duration(seconds: 5),
  );
  socket.write(rawRequest);
  await socket.flush();
  try {
    final response = await utf8.decoder
        .bind(socket)
        .join()
        .timeout(const Duration(seconds: 5));
    return response;
  } finally {
    socket.destroy();
  }
}

int statusOf(String response) =>
    int.parse(response.split('\r\n').first.split(' ')[1]);

Future<void> expectPortFree() async {
  await expectLater(
    Socket.connect(
      InternetAddress.loopbackIPv4,
      kCallbackPort,
      timeout: const Duration(seconds: 2),
    ),
    throwsA(isA<SocketException>()),
  );
}

Future<bool> portIsBindable() async {
  try {
    final probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      kCallbackPort,
    );
    await probe.close();
    return true;
  } on SocketException {
    return false;
  }
}

class _Launcher {
  final Completer<void> _called = Completer<void>();
  final List<Uri> launched = <Uri>[];
  bool result = true;
  Object? failure;
  Future<bool> Function(Uri authorizationUri)? onLaunch;

  Future<void> get launchedNow => _called.future;

  Future<bool> launch(Uri authorizationUri) async {
    launched.add(authorizationUri);
    if (!_called.isCompleted) _called.complete();
    final hook = onLaunch;
    if (hook != null) return hook(authorizationUri);
    final thrown = failure;
    if (thrown != null) throw thrown;
    return result;
  }
}

class _Validator implements OAuthCallbackValidator {
  const _Validator(this.expectedState);

  @override
  final String expectedState;

  @override
  OAuthCallbackValidation validate(Uri callback) {
    if (callback.path != kCallbackPath) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongPath);
    }
    final state = callback.queryParameters['state'];
    if (state == null) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.missingState);
    }
    if (state != expectedState) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.stateMismatch);
    }
    final error = callback.queryParameters['error'];
    if (error != null) {
      return OAuthCallbackFailed(
        error == 'access_denied'
            ? OAuthCallbackFailure.accessDenied
            : OAuthCallbackFailure.authorizationError,
      );
    }
    final code = callback.queryParameters['code'];
    if (code == null || code.isEmpty) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.missingCode);
    }
    return OAuthCallbackAccepted(code: code, state: state);
  }
}

Matcher oauthError(DecentOAuthErrorKind kind) =>
    isA<DecentOAuthException>().having((e) => e.kind, 'kind', kind);

void main() {
  late _Launcher launcher;
  late LoopbackOAuthBrowserAdapter adapter;

  LoopbackOAuthBrowserAdapter buildAdapter() => LoopbackOAuthBrowserAdapter(
    redirectUri: kRedirect,
    launcher: launcher.launch,
  );

  setUp(() {
    launcher = _Launcher();
    adapter = buildAdapter();
    addTearDown(adapter.close);
  });

  Future<Uri?> awaitCallback([
    OAuthCancellation? cancellation,
    String state = kState,
  ]) => adapter.awaitCallback(
    authorizationUri: kAuthorization,
    validator: _Validator(state),
    cancellation: cancellation ?? OAuthCancellation(),
  );

  test('binds the registered port before launching the browser', () async {
    final probed = Completer<bool>();
    launcher.onLaunch = (uri) async {
      if (!probed.isCompleted) probed.complete(await portIsBindable());
      return true;
    };
    final cancellation = OAuthCancellation();

    final pending = awaitCallback(cancellation);
    expect(
      await probed.future.timeout(const Duration(seconds: 5)),
      isFalse,
      reason: 'the listener must already hold the registered port',
    );
    expect(launcher.launched.single, kAuthorization);

    cancellation.cancel();
    expect(await pending, isNull);
  });

  test('is not reachable from a non-loopback interface', () async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
    );
    final lan = interfaces
        .expand((interface) => interface.addresses)
        .where((address) => !address.isLoopback)
        .firstOrNull;
    if (lan == null) return;

    final cancellation = OAuthCancellation();
    final pending = awaitCallback(cancellation);
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    await expectLater(
      Socket.connect(lan, kCallbackPort, timeout: const Duration(seconds: 2)),
      throwsA(isA<SocketException>()),
    );

    cancellation.cancel();
    expect(await pending, isNull);
  });

  test(
    'returns the registered callback and answers without echoing it',
    () async {
      final pending = awaitCallback();
      await launcher.launchedNow.timeout(const Duration(seconds: 5));

      final response = await send(
        request('GET $kCallbackPath?code=code-marker&state=$kState'),
      );

      expect(statusOf(response), 200);
      expect(
        await pending.timeout(const Duration(seconds: 5)),
        Uri.parse(
          'http://$kAuthority$kCallbackPath?code=code-marker&state=$kState',
        ),
      );
      final page = response.toLowerCase();
      expect(page, isNot(contains('code-marker')));
      expect(page, isNot(contains(kState)));
      expect(page, isNot(contains('src=')));
      expect(page, isNot(contains('href=')));
      expect(page, contains('cache-control: no-store'));
      expect(page, contains('referrer-policy: no-referrer'));
      expect(page, contains('content-security-policy'));
      await expectPortFree();
    },
  );

  test(
    'ignores a request on another path without consuming the flow',
    () async {
      final pending = awaitCallback();
      await launcher.launchedNow.timeout(const Duration(seconds: 5));

      final ignored = await send(
        request('GET /favicon.ico?code=code-marker&state=$kState'),
      );
      expect(statusOf(ignored), 404);
      expect(ignored.toLowerCase(), isNot(contains('code-marker')));

      final accepted = send(
        request('GET $kCallbackPath?code=code-ok&state=$kState'),
      );
      expect(
        (await pending.timeout(const Duration(seconds: 5))).toString(),
        'http://$kAuthority$kCallbackPath?code=code-ok&state=$kState',
      );
      expect(statusOf(await accepted), 200);
    },
  );

  test('ignores a callback for another transaction', () async {
    final pending = awaitCallback();
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    final stale = await send(
      request('GET $kCallbackPath?code=code-marker&state=stale-state'),
    );
    expect(statusOf(stale), 404);
    expect(stale.toLowerCase(), isNot(contains('code-marker')));

    final accepted = send(
      request('GET $kCallbackPath?code=code-ok&state=$kState'),
    );
    expect(
      (await pending.timeout(const Duration(seconds: 5))).toString(),
      'http://$kAuthority$kCallbackPath?code=code-ok&state=$kState',
    );
    expect(statusOf(await accepted), 200);
  });

  test('ignores a request carrying another authority', () async {
    final pending = awaitCallback();
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    final refused = await send(
      request(
        'GET $kCallbackPath?code=code-marker&state=$kState',
        authority: 'evil.example:$kCallbackPort',
      ),
    );
    expect(statusOf(refused), 400);
    expect(refused.toLowerCase(), isNot(contains('code-marker')));

    final accepted = send(
      request('GET $kCallbackPath?code=code-ok&state=$kState'),
    );
    expect(
      (await pending.timeout(const Duration(seconds: 5))).toString(),
      'http://$kAuthority$kCallbackPath?code=code-ok&state=$kState',
    );
    expect(statusOf(await accepted), 200);
  });

  test('ignores a request that is not a GET', () async {
    final pending = awaitCallback();
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    final refused = await send(
      request(
        'POST $kCallbackPath?code=code-marker&state=$kState',
        extraHeaders: 'Content-Length: 0\r\n',
      ),
    );
    expect(statusOf(refused), 405);

    final accepted = send(
      request('GET $kCallbackPath?code=code-ok&state=$kState'),
    );
    expect(
      (await pending.timeout(const Duration(seconds: 5))).toString(),
      'http://$kAuthority$kCallbackPath?code=code-ok&state=$kState',
    );
    expect(statusOf(await accepted), 200);
  });

  test('closes the flow when the callback reports a denial', () async {
    final pending = awaitCallback();
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    final response = await send(
      request('GET $kCallbackPath?error=access_denied&state=$kState'),
    );

    expect(statusOf(response), 200);
    expect(response.toLowerCase(), isNot(contains(kState)));
    expect(
      (await pending.timeout(const Duration(seconds: 5))).toString(),
      'http://$kAuthority$kCallbackPath?error=access_denied&state=$kState',
    );
    await expectPortFree();
  });

  test('fails safely when the registered port is occupied', () async {
    final blocker = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      kCallbackPort,
    );
    addTearDown(() => blocker.close(force: true));

    await expectLater(
      awaitCallback(),
      throwsA(
        isA<DecentOAuthException>()
            .having((e) => e.kind, 'kind', DecentOAuthErrorKind.portUnavailable)
            .having(
              (e) => e.message,
              'message',
              allOf(contains('$kCallbackPort'), contains('try again')),
            ),
      ),
    );
    expect(launcher.launched, isEmpty);
  });

  test('reports a missing browser and releases the port', () async {
    launcher.result = false;

    await expectLater(
      awaitCallback(),
      throwsA(oauthError(DecentOAuthErrorKind.browserUnavailable)),
    );
    expect(launcher.launched, hasLength(1));
    await expectPortFree();
  });

  test('does not leak a launcher failure message', () async {
    launcher.failure = StateError('opening access-token-1 failed');

    await expectLater(
      awaitCallback(),
      throwsA(
        isA<DecentOAuthException>()
            .having(
              (e) => e.kind,
              'kind',
              DecentOAuthErrorKind.browserUnavailable,
            )
            .having(
              (e) => e.message,
              'message',
              isNot(contains('access-token-1')),
            ),
      ),
    );
    await expectPortFree();
  });

  test('cancellation closes the listener and returns no callback', () async {
    final cancellation = OAuthCancellation();
    final pending = awaitCallback(cancellation);
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    cancellation.cancel();

    expect(await pending.timeout(const Duration(seconds: 5)), isNull);
    await expectPortFree();
  });

  test('a cancellation during a delayed launch closes the listener', () async {
    final gate = Completer<bool>();
    launcher.onLaunch = (uri) => gate.future;
    final cancellation = OAuthCancellation();

    final pending = awaitCallback(cancellation);
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    cancellation.cancel();
    gate.complete(true);

    expect(await pending.timeout(const Duration(seconds: 5)), isNull);
    await expectPortFree();
  });

  test('a close racing the bind leaves no listener and no browser', () async {
    final pending = awaitCallback();
    await adapter.close();

    expect(await pending.timeout(const Duration(seconds: 5)), isNull);
    expect(launcher.launched, isEmpty);
    await expectPortFree();
  });

  test('closes the listener when the authorization times out', () async {
    final client = DecentOAuthClient(
      httpClient: MockClient((request) async => http.Response('', 500)),
      browserAdapter: adapter,
      redirectUri: kRedirect,
      authorizeTimeout: const Duration(milliseconds: 20),
    );

    final pending = client.authorize();
    await launcher.launchedNow.timeout(const Duration(seconds: 5));

    await expectLater(
      pending.timeout(const Duration(seconds: 5)),
      throwsA(oauthError(DecentOAuthErrorKind.callbackTimeout)),
    );
    await adapter.close();
    await expectPortFree();
  });

  test(
    'authorizes through the real listener and closes it before the exchange',
    () async {
      var closedDuringExchange = false;
      final client = DecentOAuthClient(
        httpClient: MockClient((httpRequest) async {
          if (httpRequest.url.path == '/support/oauth2/token') {
            closedDuringExchange = await portIsBindable();
            return http.Response(
              jsonEncode(<String, Object>{
                'access_token': 'access-token-1',
                'refresh_token': 'refresh-token-1',
                'expires_in': 3600,
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object>{
              'account_id': 'account-abc',
              'email': 'user@example.com',
            }),
            200,
          );
        }),
        browserAdapter: adapter,
        redirectUri: kRedirect,
      );

      final pending = client.authorize();
      await launcher.launchedNow.timeout(const Duration(seconds: 5));
      final authorization = launcher.launched.single;
      expect(
        authorization.queryParameters['redirect_uri'],
        kRedirect.toString(),
      );
      final state = authorization.queryParameters['state']!;

      final response = await send(
        request('GET $kCallbackPath?code=code-marker&state=$state'),
      );

      expect(statusOf(response), 200);
      final session = await pending.timeout(const Duration(seconds: 5));
      expect(session.tokens.accessToken, 'access-token-1');
      expect(session.identity.accountId, 'account-abc');
      expect(closedDuringExchange, isTrue);
      await expectPortFree();
    },
  );

  test('opens the website sign-out page in the external browser', () async {
    final page = Uri.parse('https://decentespresso.com/support/logout');

    expect(await adapter.openSignOutPage(page), isTrue);
    expect(launcher.launched.single, page);
  });

  test('reports a launcher that refused the sign-out page', () async {
    final page = Uri.parse('https://decentespresso.com/support/logout');

    launcher.result = false;
    expect(await adapter.openSignOutPage(page), isFalse);

    launcher.failure = StateError('no browser');
    expect(await adapter.openSignOutPage(page), isFalse);
  });
}
