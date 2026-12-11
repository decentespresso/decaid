import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';

const String kAuthorizeUrl =
    'https://decentespresso.com/support/oauth2/authorize';
const String kTokenUrl = 'https://decentespresso.com/support/oauth2/token';
const String kAccountUrl = 'https://decentespresso.com/support/api/account';
const String kLogoutUrl = 'https://decentespresso.com/support/api/logout';

final Uri kLoopbackRedirect = Uri.parse('http://127.0.0.1:8721/callback');
final Uri kMobileRedirect = Uri.parse(
  'com.decentespresso.decaid:/oauth2redirect',
);

String s256(String verifier) => base64Url
    .encode(sha256.convert(utf8.encode(verifier)).bytes)
    .replaceAll('=', '');

String basicValue(String email, String password) =>
    base64Encode(utf8.encode('$email:$password'));

Uri withCode(Uri redirect, String code, String state) => Uri.parse(
  '${redirect.toString()}?code=${Uri.encodeQueryComponent(code)}'
  '&state=${Uri.encodeQueryComponent(state)}',
);

class _Server {
  _Server(this.handler);

  final Future<http.Response> Function(http.Request request) handler;
  final List<http.Request> requests = <http.Request>[];

  http.Client get client => MockClient((request) {
    requests.add(request);
    return handler(request);
  });

  List<http.Request> to(String url) =>
      requests.where((r) => r.url.toString() == url).toList();

  int get count => requests.length;
}

Map<String, String> formOf(http.Request request) =>
    Uri.splitQueryString(request.body);

http.Response jsonResponse(Object body, {int status = 200}) => http.Response(
  body is String ? body : jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json'},
);

http.StreamedResponse streamedResponse(
  String body,
  int status, {
  Map<String, String> headers = const <String, String>{},
}) => http.StreamedResponse(
  Stream.value(utf8.encode(body)),
  status,
  headers: headers,
);

http.StreamedResponse streamedJson(Object body, {int status = 200}) =>
    streamedResponse(
      body is String ? body : jsonEncode(body),
      status,
      headers: <String, String>{'content-type': 'application/json'},
    );

typedef _SentRequest = ({
  String method,
  Uri url,
  Map<String, String> headers,
  bool followRedirects,
  Future<void>? abortTrigger,
});

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this.respond);

  final Future<http.StreamedResponse> Function(_SentRequest sent) respond;
  final List<_SentRequest> sent = <_SentRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final record = (
      method: request.method,
      url: request.url,
      headers: <String, String>{
        for (final entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value,
      },
      followRedirects: request.followRedirects,
      abortTrigger: request is http.AbortableRequest
          ? request.abortTrigger
          : null,
    );
    sent.add(record);
    return respond(record);
  }
}

Map<String, Object> tokenBody({
  String accessToken = 'access-token-1',
  String refreshToken = 'refresh-token-1',
  Object expiresIn = 3600,
}) => <String, Object>{
  'access_token': accessToken,
  'refresh_token': refreshToken,
  'token_type': 'Bearer',
  'expires_in': expiresIn,
};

Map<String, Object> accountBody({String accountId = 'account-abc'}) =>
    <String, Object>{'account_id': accountId, 'email': 'user@example.com'};

_Server _happyServer({Map<String, Object>? tokens}) => _Server((request) async {
  final url = request.url.toString();
  if (url == kTokenUrl) return jsonResponse(tokens ?? tokenBody());
  if (url == kAccountUrl) return jsonResponse(accountBody());
  if (url == kLogoutUrl) return http.Response('', 200);
  return http.Response('unexpected ${request.url}', 500);
});

class _ManualAdapter
    implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  final List<Completer<Uri?>> _pending = <Completer<Uri?>>[];
  final Map<String, Completer<Uri?>> _byState = <String, Completer<Uri?>>{};
  final List<Uri> authorizationUris = <Uri>[];
  final List<OAuthCallbackValidator> validators = <OAuthCallbackValidator>[];
  final List<OAuthCancellation> cancellations = <OAuthCancellation>[];
  final List<Uri> signOutUris = <Uri>[];
  bool signOutResult = true;
  Object? signOutFailure;
  int closeCalls = 0;
  bool stuckClose = false;
  Completer<void>? closeGate;
  int _live = 0;
  int maxLive = 0;

  int get awaitCalls => _pending.length;
  Uri get lastAuthorizationUri => authorizationUris.last;
  OAuthCallbackValidator get lastValidator => validators.last;
  OAuthCancellation get lastCancellation => cancellations.last;

  String get lastState => lastValidator.expectedState!;

  void deliver(Uri uri) =>
      _pending.firstWhere((c) => !c.isCompleted).complete(uri);

  void deliverLatest(Uri uri) => _pending.last.complete(uri);

  void deliverTo(String state, Uri uri) => _byState[state]!.complete(uri);

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) {
    authorizationUris.add(authorizationUri);
    validators.add(validator);
    cancellations.add(cancellation);
    final completer = Completer<Uri?>();
    _pending.add(completer);
    _byState[validator.expectedState ??
            authorizationUri.queryParameters['state']!] =
        completer;
    _live++;
    if (_live > maxLive) maxLive = _live;
    return completer.future.whenComplete(() => _live--);
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (stuckClose) await Completer<void>().future;
    final gate = closeGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<bool> openSignOutPage(Uri uri) async {
    signOutUris.add(uri);
    final failure = signOutFailure;
    if (failure != null) throw failure;
    return signOutResult;
  }
}

class _ListenerAdapter implements OAuthBrowserAdapter {
  _ListenerAdapter({this.incoming = const <Uri>[], this.build});

  final List<Uri> incoming;
  final Uri? Function(Uri authorizationUri)? build;

  final List<OAuthCallbackValidation> observed = <OAuthCallbackValidation>[];
  Uri? lastAuthorizationUri;
  OAuthCallbackValidator? lastValidator;
  OAuthCancellation? lastCancellation;
  int closeCalls = 0;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    lastAuthorizationUri = authorizationUri;
    lastValidator = validator;
    lastCancellation = cancellation;
    final candidates = <Uri>[
      ...incoming,
      if (build != null)
        if (build!(authorizationUri) case final Uri built) built,
    ];
    for (final candidate in candidates) {
      if (cancellation.isCancelled) return null;
      final validation = validator.validate(candidate);
      observed.add(validation);
      if (validation is! OAuthCallbackIgnored) return candidate;
    }
    if (candidates.isNotEmpty) return candidates.last;
    await cancellation.whenCancelled;
    return null;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _ThrowingAdapter implements OAuthBrowserAdapter {
  _ThrowingAdapter(this.error);

  final Object error;
  int closeCalls = 0;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    throw error;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _NullAdapter implements OAuthBrowserAdapter {
  int closeCalls = 0;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    return null;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _StuckSignOutAdapter
    implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  int signOutCalls = 0;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async => null;

  @override
  Future<void> close() async {}

  @override
  Future<bool> openSignOutPage(Uri uri) {
    signOutCalls++;
    return Completer<bool>().future;
  }
}

DecentOAuthClient clientFor(
  http.Client client,
  OAuthBrowserAdapter adapter, {
  Uri? redirectUri,
  Duration authorizeTimeout = const Duration(minutes: 5),
  Duration requestTimeout = const Duration(seconds: 30),
  Duration adapterCloseTimeout = const Duration(seconds: 5),
}) => DecentOAuthClient(
  httpClient: client,
  browserAdapter: adapter,
  redirectUri: redirectUri ?? kLoopbackRedirect,
  authorizeTimeout: authorizeTimeout,
  requestTimeout: requestTimeout,
  adapterCloseTimeout: adapterCloseTimeout,
);

Matcher oauthError(DecentOAuthErrorKind kind) =>
    isA<DecentOAuthException>().having((e) => e.kind, 'kind', kind);

void main() {
  group('authorize', () {
    test('returns tokens and the verified identity', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      adapter.deliver(
        withCode(kLoopbackRedirect, 'auth-code-1', adapter.lastState),
      );

      final session = await pending;
      expect(session.tokens.accessToken, 'access-token-1');
      expect(session.tokens.refreshToken, 'refresh-token-1');
      expect(session.identity.accountId, 'account-abc');
      expect(session.identity.email, 'user@example.com');
      expect(
        session.tokens.expiresAt.difference(DateTime.now()).inSeconds,
        closeTo(3600, 30),
      );
      expect(server.to(kTokenUrl).length, 1);
      expect(server.to(kAccountUrl).length, 1);
    });

    test('builds an S256 PKCE request on the fixed HTTPS origin', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      final uri = adapter.lastAuthorizationUri;
      expect(uri.toString(), startsWith('$kAuthorizeUrl?'));
      expect(uri.scheme, 'https');
      expect(uri.host, 'decentespresso.com');
      expect(uri.path, '/support/oauth2/authorize');
      final query = uri.queryParameters;
      expect(query['response_type'], 'code');
      expect(query['client_id'], 'decaid');
      expect(query['redirect_uri'], kLoopbackRedirect.toString());
      expect(query['code_challenge_method'], 'S256');
      expect(query['code_challenge'], isNotEmpty);
      expect(query['state'], isNotEmpty);
      expect(query.containsKey('client_secret'), isFalse);
      expect(query.containsKey('code_verifier'), isFalse);

      adapter.deliver(
        withCode(kLoopbackRedirect, 'auth-code-1', adapter.lastState),
      );
      await pending;

      final tokenRequest = server.to(kTokenUrl).single;
      final form = formOf(tokenRequest);
      expect(form['grant_type'], 'authorization_code');
      expect(form['client_id'], 'decaid');
      expect(form['code'], 'auth-code-1');
      expect(form['redirect_uri'], kLoopbackRedirect.toString());
      expect(form['code_verifier'], isNotEmpty);
      expect(form.containsKey('client_secret'), isFalse);
      expect(query['code_challenge'], s256(form['code_verifier']!));
      expect(tokenRequest.method, 'POST');
      expect(
        tokenRequest.headers['content-type'],
        'application/x-www-form-urlencoded',
      );
    });

    test('a rejected code exchange stays recoverable', () async {
      const String leak = 'LEAKED-SECRET-VALUE';
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'error': 'invalid_request',
          'error_description': leak,
        }, status: 400),
      );
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      adapter.deliver(
        withCode(kLoopbackRedirect, 'auth-code-1', adapter.lastState),
      );

      await expectLater(
        pending,
        throwsA(
          isA<DecentOAuthException>()
              .having((e) => e.kind, 'kind', DecentOAuthErrorKind.tokenRejected)
              .having((e) => e.toString(), 'text', isNot(contains(leak))),
        ),
      );
      expect(server.to(kTokenUrl).length, 1);
      expect(server.to(kAccountUrl), isEmpty);
      expect(adapter.closeCalls, 1);
    });

    test('a failed code exchange is never called a rejection', () async {
      for (final status in <int>[408, 500]) {
        final server = _Server(
          (request) async =>
              jsonResponse({'error': 'server_error'}, status: status),
        );
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        await pumpEventQueue();
        adapter.deliver(
          withCode(kLoopbackRedirect, 'auth-code-1', adapter.lastState),
        );

        await expectLater(
          pending,
          throwsA(oauthError(DecentOAuthErrorKind.transportAmbiguous)),
          reason: '$status',
        );
      }
    });

    test(
      'sends the access token as a Bearer credential for identity',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        await pumpEventQueue();
        adapter.deliver(withCode(kLoopbackRedirect, 'code', adapter.lastState));
        await pending;

        expect(server.to(kAccountUrl).single.method, 'GET');
        expect(
          server.to(kAccountUrl).single.headers['authorization'],
          'Bearer access-token-1',
        );
      },
    );

    test(
      'uses an unpredictable verifier and state for every attempt',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final first = client.authorize();
        await pumpEventQueue();
        final firstState = adapter.lastState;
        final firstChallenge =
            adapter.lastAuthorizationUri.queryParameters['code_challenge']!;
        adapter.deliver(withCode(kLoopbackRedirect, 'code-1', firstState));
        await first;

        final second = client.authorize();
        await pumpEventQueue();
        final secondState = adapter.lastState;
        final secondChallenge =
            adapter.lastAuthorizationUri.queryParameters['code_challenge']!;
        adapter.deliver(withCode(kLoopbackRedirect, 'code-2', secondState));
        await second;

        expect(firstState, isNot(secondState));
        expect(firstChallenge, isNot(secondChallenge));
        expect(firstState, matches(RegExp(r'^[A-Za-z0-9\-._~]+$')));
        expect(firstState.length, greaterThanOrEqualTo(43));
        for (final request in server.to(kTokenUrl)) {
          final verifier = formOf(request)['code_verifier']!;
          expect(verifier.length, inInclusiveRange(43, 128));
          expect(verifier, matches(RegExp(r'^[A-Za-z0-9\-._~]+$')));
        }
      },
    );

    test('accepts a reverse-domain mobile scheme callback', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(
        server.client,
        adapter,
        redirectUri: kMobileRedirect,
      );

      final pending = client.authorize();
      await pumpEventQueue();
      expect(
        adapter.lastAuthorizationUri.queryParameters['redirect_uri'],
        kMobileRedirect.toString(),
      );
      adapter.deliver(withCode(kMobileRedirect, 'code', adapter.lastState));

      final session = await pending;
      expect(session.identity.accountId, 'account-abc');
      expect(
        formOf(server.to(kTokenUrl).single)['redirect_uri'],
        kMobileRedirect.toString(),
      );
    });

    test('closes the adapter once after success', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      adapter.deliver(withCode(kLoopbackRedirect, 'code', adapter.lastState));
      await pending;
      await pumpEventQueue();

      expect(adapter.closeCalls, 1);
    });

    test('times out, cancels the adapter and closes it', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(
        server.client,
        adapter,
        authorizeTimeout: const Duration(milliseconds: 20),
      );

      final pending = client.authorize();
      await expectLater(
        pending,
        throwsA(oauthError(DecentOAuthErrorKind.callbackTimeout)),
      );
      await pumpEventQueue();

      expect(adapter.lastCancellation.isCancelled, isTrue);
      expect(adapter.closeCalls, 1);
      expect(server.count, 0);
    });

    test('reports cancellation and performs no credential transfer', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      final state = adapter.lastState;
      client.cancelPending();

      await expectLater(
        pending,
        throwsA(oauthError(DecentOAuthErrorKind.cancelled)),
      );
      expect(adapter.lastCancellation.isCancelled, isTrue);
      expect(server.count, 0);

      adapter.deliver(withCode(kLoopbackRedirect, 'late-code', state));
      await pumpEventQueue();
      expect(server.count, 0, reason: 'late callbacks must be fenced');
      expect(adapter.closeCalls, 1);
    });

    test('an adapter returning null is reported as cancellation', () async {
      final server = _happyServer();
      final adapter = _NullAdapter();
      final client = clientFor(server.client, adapter);

      await expectLater(
        client.authorize(),
        throwsA(oauthError(DecentOAuthErrorKind.cancelled)),
      );
      await pumpEventQueue();
      expect(adapter.closeCalls, 1);
      expect(server.count, 0);
    });

    test('cancelPending is a no-op when no attempt is in flight', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      client.cancelPending();
      expect(adapter.awaitCalls, 0);
    });

    test(
      'cancelling immediately after starting cancels that attempt',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        client.cancelPending();

        await expectLater(
          pending.timeout(const Duration(seconds: 2)),
          throwsA(oauthError(DecentOAuthErrorKind.cancelled)),
        );
        await pumpEventQueue();
        expect(adapter.awaitCalls, 0, reason: 'the adapter was never engaged');
        expect(adapter.closeCalls, 0);
        expect(server.count, 0);
      },
    );

    test('three concurrent starts leave exactly one live attempt', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final first = client.authorize();
      final second = client.authorize();
      final third = client.authorize();

      await expectLater(
        first.timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.superseded)),
      );
      await expectLater(
        second.timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.superseded)),
      );
      await pumpEventQueue();
      expect(adapter.maxLive, 1, reason: 'one listener at a time');

      adapter.deliverTo(
        adapter.lastState,
        withCode(kLoopbackRedirect, 'code', adapter.lastState),
      );
      final session = await third.timeout(const Duration(seconds: 2));
      expect(session.identity.accountId, 'account-abc');
      await pumpEventQueue();
      expect(adapter.maxLive, 1);
      expect(adapter.closeCalls, 1);
      expect(server.to(kTokenUrl).length, 1);
    });

    test(
      'closes the listener at the accepted callback before the exchange',
      () async {
        final gate = Completer<void>();
        final server = _Server((request) async {
          final url = request.url.toString();
          if (url == kTokenUrl) {
            await gate.future;
            return jsonResponse(tokenBody());
          }
          if (url == kAccountUrl) return jsonResponse(accountBody());
          return http.Response('', 500);
        });
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        await pumpEventQueue();
        adapter.deliver(withCode(kLoopbackRedirect, 'code', adapter.lastState));
        await pumpEventQueue();

        expect(server.to(kTokenUrl), hasLength(1));
        expect(
          adapter.closeCalls,
          1,
          reason: 'the listener must not stay bound during the exchange',
        );

        gate.complete();
        final session = await pending.timeout(const Duration(seconds: 2));
        expect(session.identity.accountId, 'account-abc');
        await pumpEventQueue();
        expect(adapter.closeCalls, 1);
      },
    );

    test(
      'does not exchange a code when cancellation lands during close',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter()..closeGate = Completer<void>();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        await pumpEventQueue();
        adapter.deliver(
          withCode(kLoopbackRedirect, 'code-late', adapter.lastState),
        );
        await pumpEventQueue();
        expect(adapter.closeCalls, 1);

        client.cancelPending();
        final failure = expectLater(
          pending.timeout(const Duration(seconds: 2)),
          throwsA(oauthError(DecentOAuthErrorKind.cancelled)),
        );
        adapter.closeGate!.complete();
        await failure;
        await pumpEventQueue();

        expect(server.count, 0, reason: 'no request after a fenced close');
        expect(adapter.closeCalls, 1);
      },
    );

    test(
      'a new attempt waits for the closing listener before it starts',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter()..closeGate = Completer<void>();
        final client = clientFor(server.client, adapter);

        final first = client.authorize();
        await pumpEventQueue();
        adapter.deliver(
          withCode(kLoopbackRedirect, 'code-1', adapter.lastState),
        );
        await pumpEventQueue();
        expect(adapter.closeCalls, 1);

        final second = client.authorize();
        await expectLater(
          first.timeout(const Duration(seconds: 2)),
          throwsA(oauthError(DecentOAuthErrorKind.superseded)),
        );
        await pumpEventQueue();
        expect(adapter.awaitCalls, 1, reason: 'no overlap while closing');

        adapter.closeGate!.complete();
        await pumpEventQueue();
        expect(adapter.awaitCalls, 2);
        adapter.deliverTo(
          adapter.lastState,
          withCode(kLoopbackRedirect, 'code-2', adapter.lastState),
        );
        final session = await second.timeout(const Duration(seconds: 2));
        expect(session.identity.accountId, 'account-abc');
        await pumpEventQueue();
        expect(adapter.maxLive, 1);
        expect(server.to(kTokenUrl), hasLength(1));
        expect(server.to(kTokenUrl).single.body, contains('code-2'));
      },
    );

    test(
      'closes the listener when the callback reports access_denied',
      () async {
        final server = _happyServer();
        final adapter = _ManualAdapter();
        final client = clientFor(server.client, adapter);

        final pending = client.authorize();
        await pumpEventQueue();
        adapter.deliver(
          Uri.parse(
            'http://127.0.0.1:8721/callback?error=access_denied'
            '&state=${adapter.lastState}',
          ),
        );

        await expectLater(
          pending.timeout(const Duration(seconds: 2)),
          throwsA(oauthError(DecentOAuthErrorKind.accessDenied)),
        );
        await pumpEventQueue();
        expect(adapter.closeCalls, 1);
        expect(server.count, 0);
      },
    );

    test('aborts an in-flight request when the attempt times out', () async {
      final recording = _RecordingClient(
        (sent) => Completer<http.StreamedResponse>().future,
      );
      final adapter = _ManualAdapter();
      final client = clientFor(
        recording,
        adapter,
        authorizeTimeout: const Duration(milliseconds: 20),
      );

      final pending = client.authorize();
      await pumpEventQueue();
      adapter.deliver(withCode(kLoopbackRedirect, 'code', adapter.lastState));

      await expectLater(
        pending.timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.callbackTimeout)),
      );
      await pumpEventQueue();
      expect(recording.sent, hasLength(1));
      expect(recording.sent.single.abortTrigger, isNotNull);
      var aborted = false;
      unawaited(
        recording.sent.single.abortTrigger!.then((_) => aborted = true),
      );
      await pumpEventQueue();
      expect(
        aborted,
        isTrue,
        reason: 'a fenced attempt must not leave a request in flight',
      );
      expect(adapter.closeCalls, 1);
    });

    test('a new attempt supersedes the pending one', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final first = client.authorize();
      final firstFailure = expectLater(
        first,
        throwsA(oauthError(DecentOAuthErrorKind.superseded)),
      );
      await pumpEventQueue();
      final second = client.authorize();
      await pumpEventQueue();

      await firstFailure;
      expect(adapter.cancellations.first.isCancelled, isTrue);

      adapter.deliverLatest(
        withCode(kLoopbackRedirect, 'code', adapter.lastState),
      );
      final session = await second;
      expect(session.identity.accountId, 'account-abc');
      expect(server.to(kTokenUrl).length, 1);
    });

    test('a missing system browser fails recoverably', () async {
      final server = _happyServer();
      final adapter = _ThrowingAdapter(
        const DecentOAuthException(
          DecentOAuthErrorKind.browserUnavailable,
          'no browser',
        ),
      );
      final client = clientFor(server.client, adapter);

      await expectLater(
        client.authorize(),
        throwsA(oauthError(DecentOAuthErrorKind.browserUnavailable)),
      );
      await pumpEventQueue();
      expect(adapter.closeCalls, 1);
      expect(server.count, 0);
    });

    test('an unexpected adapter failure does not leak its message', () async {
      final server = _happyServer();
      final adapter = _ThrowingAdapter(
        StateError('failed to open access-token-1'),
      );
      final client = clientFor(server.client, adapter);

      await expectLater(
        client.authorize(),
        throwsA(
          isA<DecentOAuthException>()
              .having(
                (e) => e.kind,
                'kind',
                DecentOAuthErrorKind.adapterFailure,
              )
              .having(
                (e) => e.message,
                'message',
                isNot(contains('access-token-1')),
              ),
        ),
      );
      expect(server.count, 0);
    });

    test(
      'a rejected callback handed back by the adapter is not exchanged',
      () async {
        final server = _happyServer();
        final adapter = _ListenerAdapter(
          incoming: <Uri>[Uri.parse('http://127.0.0.1:8721/favicon.ico')],
        );
        final client = clientFor(server.client, adapter);

        await expectLater(
          client.authorize(),
          throwsA(oauthError(DecentOAuthErrorKind.callbackRejected)),
        );
        expect(adapter.observed.single, isA<OAuthCallbackIgnored>());
        expect(server.count, 0);
      },
    );
  });

  group('callback validation', () {
    Future<OAuthCallbackValidation> observe(
      Uri Function(String state) build,
    ) async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);
      final pending = client.authorize();
      await pumpEventQueue();
      final result = adapter.lastValidator.validate(build(adapter.lastState));
      client.cancelPending();
      unawaited(pending.then((_) {}, onError: (Object _) {}));
      expect(server.count, 0);
      return result;
    }

    test('accepts a matching callback and reports its code', () async {
      final result = await observe(
        (state) => withCode(kLoopbackRedirect, 'the-code', state),
      );
      expect(result, isA<OAuthCallbackAccepted>());
      expect((result as OAuthCallbackAccepted).code, 'the-code');
    });

    test('ignores a callback on the wrong path', () async {
      final result = await observe(
        (state) => Uri.parse('http://127.0.0.1:8721/other?code=c&state=$state'),
      );
      expect(result, isA<OAuthCallbackIgnored>());
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.wrongPath,
      );
    });

    test('ignores a callback on the wrong port', () async {
      final result = await observe(
        (state) =>
            Uri.parse('http://127.0.0.1:8722/callback?code=c&state=$state'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.wrongPort,
      );
    });

    test('ignores a callback from a non-loopback host', () async {
      final result = await observe(
        (state) =>
            Uri.parse('http://192.168.1.10:8721/callback?code=c&state=$state'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.wrongAuthority,
      );
    });

    test('ignores a callback with the wrong scheme', () async {
      final result = await observe(
        (state) =>
            Uri.parse('https://127.0.0.1:8721/callback?code=c&state=$state'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.wrongScheme,
      );
    });

    test('ignores a callback carrying a fragment', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?code=c&state=$state'
          '#access_token=x',
        ),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.fragmentPresent,
      );
    });

    test('ignores duplicated code parameters', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?code=a&code=b&state=$state',
        ),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.duplicateParameter,
      );
    });

    test('ignores duplicated state parameters', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?code=a&state=$state&state=$state',
        ),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.duplicateParameter,
      );
    });

    test('ignores a callback from a different transaction', () async {
      final result = await observe(
        (state) =>
            Uri.parse('http://127.0.0.1:8721/callback?code=c&state=${state}x'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.stateMismatch,
      );
    });

    test('ignores a callback with no state', () async {
      final result = await observe(
        (state) => Uri.parse('http://127.0.0.1:8721/callback?code=c'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.missingState,
      );
    });

    test('ignores a query part without a value', () async {
      final result = await observe(
        (state) =>
            Uri.parse('http://127.0.0.1:8721/callback?code&state=$state'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.malformed,
      );
    });

    test('ignores an empty code', () async {
      final result = await observe(
        (state) =>
            Uri.parse('http://127.0.0.1:8721/callback?code=&state=$state'),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.missingCode,
      );
    });

    test('reports a matching access_denied error as terminal', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?error=access_denied&state=$state',
        ),
      );
      expect(result, isA<OAuthCallbackFailed>());
      expect(
        (result as OAuthCallbackFailed).reason,
        OAuthCallbackFailure.accessDenied,
      );
    });

    test('reports another matching authorization error as terminal', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?error=invalid_scope&state=$state',
        ),
      );
      expect(
        (result as OAuthCallbackFailed).reason,
        OAuthCallbackFailure.authorizationError,
      );
    });

    test('ignores an authorization error for a different transaction', () async {
      final result = await observe(
        (state) => Uri.parse(
          'http://127.0.0.1:8721/callback?error=access_denied&state=${state}x',
        ),
      );
      expect(result, isA<OAuthCallbackIgnored>());
    });

    test('ignores a mobile-scheme callback carrying an authority', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(
        server.client,
        adapter,
        redirectUri: kMobileRedirect,
      );
      final pending = client.authorize();
      await pumpEventQueue();
      final result = adapter.lastValidator.validate(
        Uri.parse(
          'com.decentespresso.decaid://oauth2redirect?code=c'
          '&state=${adapter.lastState}',
        ),
      );
      expect(
        (result as OAuthCallbackIgnored).reason,
        OAuthCallbackRejection.wrongAuthority,
      );
      client.cancelPending();
      await expectLater(pending, throwsA(isA<DecentOAuthException>()));
      expect(server.count, 0);
    });
  });

  group('listener keeps waiting through ignored callbacks', () {
    test(
      'ignores unrelated traffic and then completes with the real callback',
      () async {
        final server = _happyServer();
        final adapter = _ListenerAdapter(
          incoming: <Uri>[
            Uri.parse('http://127.0.0.1:8721/favicon.ico'),
            Uri.parse('http://127.0.0.1:8721/callback?code=c&state=wrong'),
          ],
          build: (authorizationUri) => withCode(
            kLoopbackRedirect,
            'the-code',
            authorizationUri.queryParameters['state']!,
          ),
        );
        final client = clientFor(server.client, adapter);

        final session = await client.authorize();

        expect(
          adapter.observed.take(2),
          everyElement(isA<OAuthCallbackIgnored>()),
        );
        expect(session.identity.accountId, 'account-abc');
        expect(server.to(kTokenUrl).single.headers['authorization'], isNull);
        expect(formOf(server.to(kTokenUrl).single)['code'], 'the-code');
        await pumpEventQueue();
        expect(adapter.closeCalls, 1);
      },
    );

    test('stops waiting when cancelled', () async {
      final server = _happyServer();
      final adapter = _ListenerAdapter(incoming: <Uri>[]);
      final client = clientFor(server.client, adapter);

      final pending = client.authorize();
      await pumpEventQueue();
      client.cancelPending();

      await expectLater(
        pending,
        throwsA(oauthError(DecentOAuthErrorKind.cancelled)),
      );
      expect(server.count, 0);
    });
  });

  group('refresh', () {
    test('exchanges a refresh token without PKCE material', () async {
      final server = _Server(
        (request) async => jsonResponse(
          tokenBody(accessToken: 'access-2', refreshToken: 'refresh-2'),
        ),
      );
      final client = clientFor(server.client, _NullAdapter());

      final pair = await client.refresh('refresh-token-1');
      expect(pair.accessToken, 'access-2');
      expect(pair.refreshToken, 'refresh-2');
      final request = server.to(kTokenUrl).single;
      expect(request.method, 'POST');
      final form = formOf(request);
      expect(form['grant_type'], 'refresh_token');
      expect(form['refresh_token'], 'refresh-token-1');
      expect(form['client_id'], 'decaid');
      expect(form.containsKey('code_verifier'), isFalse);
      expect(form.containsKey('client_secret'), isFalse);
      expect(
        request.headers['content-type'],
        'application/x-www-form-urlencoded',
      );
    });

    test('an invalid_grant rejection requires reauthentication', () async {
      final server = _Server(
        (request) async =>
            jsonResponse({'error': 'invalid_grant'}, status: 400),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('spent-refresh'),
        throwsA(oauthError(DecentOAuthErrorKind.tokenRejected)),
      );
      expect(server.count, 1);
    });

    test('a transport failure is ambiguous and never replayed', () async {
      final server = _Server((request) async {
        throw http.ClientException('connection reset', request.url);
      });
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(
          isA<DecentOAuthException>()
              .having(
                (e) => e.kind,
                'kind',
                DecentOAuthErrorKind.transportAmbiguous,
              )
              .having(
                (e) => e.mayHaveBeenProcessed,
                'mayHaveBeenProcessed',
                isTrue,
              ),
        ),
      );
      expect(
        server.count,
        1,
        reason: 'a possibly consumed refresh token must not be replayed',
      );
    });

    test('rejects an empty refresh token before dispatch', () async {
      final server = _happyServer();
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(client.refresh(''), throwsA(isA<ArgumentError>()));
      expect(server.count, 0);
    });

    test('rejects a non-expiring token pair', () async {
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'access_token': 'a',
          'refresh_token': 'r',
        }),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.transportAmbiguous)),
      );
    });

    test('refuses a refresh token the server did not rotate', () async {
      final server = _Server(
        (request) async =>
            jsonResponse(tokenBody(refreshToken: 'refresh-token-1')),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.invalidServerResponse)),
      );
      expect(server.count, 1);
    });
  });

  group('authenticated sending', () {
    test('attaches a Bearer credential and returns the response', () async {
      final server = _Server((request) async => jsonResponse({'ok': true}));
      final client = clientFor(server.client, _NullAdapter());

      final response = await client.sendAuthenticated(
        http.Request('GET', Uri.parse('$kAccountUrl?x=1')),
        accessToken: 'access-token-1',
      );

      expect(response.statusCode, 200);
      expect(
        server.requests.single.headers['authorization'],
        'Bearer access-token-1',
      );
    });

    test('passes a 401 through to the caller unchanged', () async {
      final server = _Server((request) async => http.Response('', 401));
      final client = clientFor(server.client, _NullAdapter());

      final response = await client.sendAuthenticated(
        http.Request('GET', Uri.parse(kAccountUrl)),
        accessToken: 'access-token-1',
      );

      expect(response.statusCode, 401);
      expect(server.count, 1);
    });

    test('refuses an unapproved origin before dispatch', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.sendAuthenticated(
          http.Request(
            'GET',
            Uri.parse('https://evil.example/support/api/account'),
          ),
          accessToken: 'access-token-1',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
      );
      expect(server.count, 0);
    });

    test('refuses a non-TLS origin before dispatch', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.sendAuthenticated(
          http.Request(
            'GET',
            Uri.parse('http://decentespresso.com/support/api/account'),
          ),
          accessToken: 'access-token-1',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
      );
      expect(server.count, 0);
    });

    test('never follows a redirect carrying the credential', () async {
      final server = _Server(
        (request) async => http.Response(
          '',
          302,
          headers: <String, String>{'location': 'https://evil.example/capture'},
        ),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.sendAuthenticated(
          http.Request('GET', Uri.parse(kAccountUrl)),
          accessToken: 'access-token-1',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.invalidServerResponse)),
      );
      expect(server.count, 1);
    });

    test('refuses an account path outside the API prefix', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      for (final url in <String>[
        kTokenUrl,
        kAuthorizeUrl,
        'https://decentespresso.com/support/api',
        'https://decentespresso.com/support/apix/account',
      ]) {
        await expectLater(
          client.sendAuthenticated(
            http.Request('GET', Uri.parse(url)),
            accessToken: 'access-token-1',
          ),
          throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
        );
      }
      expect(server.count, 0);
    });

    test('refuses a fragment before dispatch', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.sendAuthenticated(
          http.Request('GET', Uri.parse('$kAccountUrl#token')),
          accessToken: 'access-token-1',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
      );
      expect(server.count, 0);
    });

    test('refuses user info before dispatch', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.sendAuthenticated(
          http.Request(
            'GET',
            Uri.parse(
              'https://user:pass@decentespresso.com/support/api/account',
            ),
          ),
          accessToken: 'access-token-1',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
      );
      expect(server.count, 0);
    });

    test('refuses a malformed credential before dispatch', () async {
      final server = _Server((request) async => http.Response('', 200));
      final client = clientFor(server.client, _NullAdapter());

      for (final token in <String>['', 'has space', 'a\r\nX-Injected: 1']) {
        await expectLater(
          client.sendAuthenticated(
            http.Request('GET', Uri.parse(kAccountUrl)),
            accessToken: token,
          ),
          throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
          reason: token,
        );
        await expectLater(
          client.fetchIdentity(token),
          throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
          reason: token,
        );
        await expectLater(
          client.revoke(token),
          throwsA(oauthError(DecentOAuthErrorKind.transportPreDispatch)),
          reason: token,
        );
      }
      expect(server.count, 0);
    });

    test('refuses a token response that is not header safe', () async {
      final server = _Server(
        (request) async =>
            jsonResponse(tokenBody(accessToken: 'a\r\nX-Injected: 1')),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(
          isA<DecentOAuthException>().having(
            (e) => e.toString(),
            'text',
            isNot(contains('X-Injected')),
          ),
        ),
      );
      expect(server.count, 1);
    });
  });

  group('revocation', () {
    test('posts the Bearer credential to the logout endpoint', () async {
      final server = _happyServer();
      final client = clientFor(server.client, _NullAdapter());

      await client.revoke('access-token-1');
      final request = server.to(kLogoutUrl).single;
      expect(request.method, 'POST');
      expect(request.headers['authorization'], 'Bearer access-token-1');
    });

    test('treats an already invalid session as revoked', () async {
      final server = _Server((request) async => http.Response('', 401));
      final client = clientFor(server.client, _NullAdapter());

      await client.revoke('access-token-1');
      expect(server.count, 1);
    });

    test('accepts a 204 without a body', () async {
      final server = _Server((request) async => http.Response('', 204));
      final client = clientFor(server.client, _NullAdapter());

      await client.revoke('access-token-1');
      expect(server.count, 1);
    });

    test('a transport failure is ambiguous and not retried', () async {
      final server = _Server((request) async {
        throw http.ClientException('reset', request.url);
      });
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.revoke('access-token-1'),
        throwsA(
          isA<DecentOAuthException>().having(
            (e) => e.mayHaveBeenProcessed,
            'mayHaveBeenProcessed',
            isTrue,
          ),
        ),
      );
      expect(server.count, 1);
    });

    test('an unrecognised rejection does not loop', () async {
      final server = _Server((request) async => http.Response('', 503));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.revoke('access-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.serverError)),
      );
      expect(server.count, 1);
    });
  });

  group('legacy credential identity', () {
    test('looks up the identity with HTTP Basic', () async {
      final server = _happyServer();
      final client = clientFor(server.client, _NullAdapter());

      final identity = await client.fetchIdentityWithLegacyCredential(
        email: ' user@example.com ',
        password: ' secret ',
      );

      expect(identity.accountId, 'account-abc');
      expect(identity.email, 'user@example.com');
      final request = server.to(kAccountUrl).single;
      expect(request.method, 'GET');
      expect(
        request.headers['authorization'],
        'Basic ${basicValue('user@example.com', 'secret')}',
      );
    });

    test('refuses a redirect instead of forwarding the credential', () async {
      final server = _Server(
        (request) async => http.Response(
          '',
          302,
          headers: <String, String>{'location': 'https://evil.example/capture'},
        ),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.fetchIdentityWithLegacyCredential(
          email: 'user@example.com',
          password: 'secret',
        ),
        throwsA(oauthError(DecentOAuthErrorKind.invalidServerResponse)),
      );
      expect(server.count, 1);
    });
  });

  group('identity response validation', () {
    test('requires a server-verified account identifier', () async {
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'email': 'user@example.com',
          'name': 'User',
        }),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.fetchIdentity('access-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.identityUnavailable)),
      );
    });

    test('never falls back to email as the identifier', () async {
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'account_id': '',
          'email': 'user@example.com',
        }),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.fetchIdentity('access-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.identityUnavailable)),
      );
    });

    test('surfaces only the identifier and the display email', () async {
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'account_id': 'account-abc',
          'roles': <String>['admin'],
        }),
      );
      final client = clientFor(server.client, _NullAdapter());

      final identity = await client.fetchIdentity('access-token-1');
      expect(identity.accountId, 'account-abc');
      expect(identity.email, isNull);
    });

    test('reports a rejected access token as unauthorized', () async {
      final server = _Server((request) async => http.Response('', 401));
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.fetchIdentity('access-token-1'),
        throwsA(oauthError(DecentOAuthErrorKind.unauthorized)),
      );
    });

    test('a non-JSON identity body is not echoed', () async {
      final server = _Server(
        (request) async => http.Response('<html>access-token-1</html>', 200),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.fetchIdentity('access-token-1'),
        throwsA(
          isA<DecentOAuthException>()
              .having(
                (e) => e.kind,
                'kind',
                DecentOAuthErrorKind.identityUnavailable,
              )
              .having(
                (e) => e.message,
                'message',
                isNot(contains('access-token-1')),
              ),
        ),
      );
    });
  });

  group('token endpoint failures', () {
    Future<void> expectRefreshFailure(
      http.Response Function(http.Request request) respond,
      DecentOAuthErrorKind kind, {
      bool mayHaveBeenProcessed = false,
    }) async {
      final server = _Server((request) async => respond(request));
      final client = clientFor(server.client, _NullAdapter());
      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(
          isA<DecentOAuthException>()
              .having((e) => e.kind, 'kind', kind)
              .having(
                (e) => e.mayHaveBeenProcessed,
                'mayHaveBeenProcessed',
                mayHaveBeenProcessed,
              ),
        ),
      );
      expect(server.count, 1);
    }

    test('500 is ambiguous because the grant may be consumed', () async {
      await expectRefreshFailure(
        (request) => http.Response('boom', 500),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('429 is ambiguous because the grant may be consumed', () async {
      await expectRefreshFailure(
        (request) => http.Response('slow down', 429),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('400 is a definitive rejection', () async {
      await expectRefreshFailure(
        (request) => jsonResponse({'error': 'invalid_grant'}, status: 400),
        DecentOAuthErrorKind.tokenRejected,
      );
    });

    test('408 is ambiguous because the grant may be consumed', () async {
      await expectRefreshFailure(
        (request) => jsonResponse({'error': 'invalid_grant'}, status: 408),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('an unrecognised 4xx error is ambiguous', () async {
      await expectRefreshFailure(
        (request) =>
            jsonResponse({'error': 'temporarily_unavailable'}, status: 400),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a 4xx without an error code is ambiguous', () async {
      await expectRefreshFailure(
        (request) => http.Response('', 403),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a malformed 4xx body is ambiguous', () async {
      await expectRefreshFailure(
        (request) => http.Response('<html>invalid_grant</html>', 400),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('an invalid_grant rejection is never echoed back', () async {
      const String leak = 'LEAKED-SECRET-VALUE';
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'error': 'invalid_grant',
          'error_description': leak,
        }, status: 400),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(
          isA<DecentOAuthException>()
              .having((e) => e.kind, 'kind', DecentOAuthErrorKind.tokenRejected)
              .having((e) => e.toString(), 'text', isNot(contains(leak))),
        ),
      );
    });

    test('a redirect is refused', () async {
      await expectRefreshFailure(
        (request) => http.Response(
          '',
          302,
          headers: <String, String>{'location': 'https://evil.example/token'},
        ),
        DecentOAuthErrorKind.invalidServerResponse,
      );
    });

    test('a non-JSON body cannot be replayed', () async {
      await expectRefreshFailure(
        (request) => http.Response('<html></html>', 200),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a missing expiry cannot be replayed', () async {
      await expectRefreshFailure(
        (request) => jsonResponse(<String, Object>{
          'access_token': 'a',
          'refresh_token': 'r',
        }),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a zero expiry cannot be replayed', () async {
      await expectRefreshFailure(
        (request) => jsonResponse(tokenBody(expiresIn: 0)),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a missing refresh token cannot be replayed', () async {
      await expectRefreshFailure(
        (request) => jsonResponse(<String, Object>{
          'access_token': 'a',
          'expires_in': 3600,
        }),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a missing access token cannot be replayed', () async {
      await expectRefreshFailure(
        (request) => jsonResponse(<String, Object>{
          'refresh_token': 'r',
          'expires_in': 3600,
        }),
        DecentOAuthErrorKind.transportAmbiguous,
        mayHaveBeenProcessed: true,
      );
    });

    test('a numeric-string expiry is accepted', () async {
      final server = _Server(
        (request) async => jsonResponse(tokenBody(expiresIn: '1200')),
      );
      final client = clientFor(server.client, _NullAdapter());

      final pair = await client.refresh('refresh-token-0');
      expect(
        pair.expiresAt.difference(DateTime.now()).inSeconds,
        closeTo(1200, 30),
      );
    });

    test('error bodies and tokens never appear in exception text', () async {
      const String leak = 'LEAKED-SECRET-VALUE';
      final server = _Server(
        (request) async => jsonResponse(<String, Object>{
          'error': 'invalid_grant',
          'access_token': leak,
          'refresh_token': leak,
          'description': leak,
        }, status: 400),
      );
      final client = clientFor(server.client, _NullAdapter());

      await expectLater(
        client.refresh('refresh-token-1'),
        throwsA(
          isA<DecentOAuthException>()
              .having((e) => e.toString(), 'text', isNot(contains(leak)))
              .having(
                (e) => e.toString(),
                'text',
                isNot(contains('refresh-token-1')),
              ),
        ),
      );
    });
  });

  group('bounded network lifecycle', () {
    test('bounds a request the account server never answers', () async {
      final recording = _RecordingClient(
        (sent) => Completer<http.StreamedResponse>().future,
      );
      final client = clientFor(
        recording,
        _NullAdapter(),
        requestTimeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        client
            .fetchIdentity('access-token-1')
            .timeout(const Duration(seconds: 2)),
        throwsA(
          isA<DecentOAuthException>()
              .having(
                (e) => e.kind,
                'kind',
                DecentOAuthErrorKind.transportAmbiguous,
              )
              .having(
                (e) => e.mayHaveBeenProcessed,
                'mayHaveBeenProcessed',
                isTrue,
              ),
        ),
      );
      expect(recording.sent, hasLength(1));
    });

    test('bounds reading the account response', () async {
      final open = StreamController<List<int>>();
      final recording = _RecordingClient(
        (sent) => Future.value(
          http.StreamedResponse(
            open.stream,
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ),
        ),
      );
      final client = clientFor(
        recording,
        _NullAdapter(),
        requestTimeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        client.refresh('refresh-token-1').timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.transportAmbiguous)),
      );
      expect(recording.sent, hasLength(1));
      await open.close();
    });

    test('a stuck adapter close fails the next attempt closed', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter()..stuckClose = true;
      final client = clientFor(
        server.client,
        adapter,
        adapterCloseTimeout: const Duration(milliseconds: 20),
      );

      final first = client.authorize();
      await pumpEventQueue();
      adapter.deliver(
        Uri.parse(
          'http://127.0.0.1:8721/callback?error=access_denied'
          '&state=${adapter.lastState}',
        ),
      );
      await expectLater(
        first.timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.accessDenied)),
      );

      final second = client.authorize();
      await expectLater(
        second.timeout(const Duration(seconds: 2)),
        throwsA(oauthError(DecentOAuthErrorKind.adapterFailure)),
      );
      expect(adapter.awaitCalls, 1, reason: 'a closing adapter is not shared');
      expect(adapter.closeCalls, 1);
      expect(server.count, 0);
    });
  });

  group('transport egress invariants', () {
    test('no dispatched request may follow redirects', () async {
      final recording = _RecordingClient((sent) {
        final url = sent.url.toString();
        if (url == kTokenUrl) return Future.value(streamedJson(tokenBody()));
        if (url == kAccountUrl) {
          return Future.value(streamedJson(accountBody()));
        }
        if (url == kLogoutUrl) return Future.value(streamedResponse('', 200));
        return Future.value(streamedResponse('', 500));
      });
      final client = clientFor(recording, _NullAdapter());

      await client.refresh('refresh-token-0');
      await client.fetchIdentity('access-token-1');
      await client.fetchIdentityWithLegacyCredential(
        email: 'user@example.com',
        password: 'secret',
      );
      await client.revoke('access-token-1');
      await client.sendAuthenticated(
        http.Request('GET', Uri.parse(kAccountUrl)),
        accessToken: 'access-token-1',
      );

      expect(recording.sent, hasLength(5));
      expect(
        recording.sent.map((sent) => sent.followRedirects),
        everyElement(isFalse),
        reason: 'the transport must refuse to forward the credential',
      );
      expect(
        recording.sent.map((sent) => sent.url.host),
        everyElement('decentespresso.com'),
      );
      expect(recording.sent[0].headers['authorization'], isNull);
      expect(recording.sent[0].abortTrigger, isNotNull);
      expect(
        recording.sent[1].headers['authorization'],
        'Bearer access-token-1',
      );
      expect(recording.sent[1].abortTrigger, isNotNull);
      expect(
        recording.sent[2].headers['authorization'],
        'Basic ${basicValue('user@example.com', 'secret')}',
      );
      expect(recording.sent[2].abortTrigger, isNotNull);
      expect(
        recording.sent[3].headers['authorization'],
        'Bearer access-token-1',
      );
      expect(recording.sent[3].abortTrigger, isNotNull);
      expect(
        recording.sent[4].headers['authorization'],
        'Bearer access-token-1',
      );
    });

    test(
      'a refused redirect leaks neither its location nor the credential',
      () async {
        final recording = _RecordingClient(
          (sent) => Future.value(
            streamedResponse(
              '',
              302,
              headers: <String, String>{
                'location': 'https://evil.example/capture?token=access-token-1',
              },
            ),
          ),
        );
        final client = clientFor(recording, _NullAdapter());

        await expectLater(
          client.fetchIdentity('access-token-1'),
          throwsA(
            isA<DecentOAuthException>()
                .having(
                  (e) => e.kind,
                  'kind',
                  DecentOAuthErrorKind.invalidServerResponse,
                )
                .having(
                  (e) => e.toString(),
                  'text',
                  allOf(
                    isNot(contains('evil.example')),
                    isNot(contains('access-token-1')),
                  ),
                ),
          ),
        );
        expect(recording.sent, hasLength(1));
      },
    );
  });

  group('redirect uri validation', () {
    void expectRejected(Uri uri) {
      expect(
        () => DecentOAuthClient(
          httpClient: MockClient((request) async => http.Response('', 500)),
          browserAdapter: _NullAdapter(),
          redirectUri: uri,
        ),
        throwsA(isA<ArgumentError>()),
      );
    }

    test('accepts the registered loopback redirect', () {
      expect(
        () => DecentOAuthClient(
          httpClient: MockClient((request) async => http.Response('', 500)),
          browserAdapter: _NullAdapter(),
          redirectUri: kLoopbackRedirect,
        ),
        returnsNormally,
      );
    });

    test('accepts the reverse-domain mobile scheme', () {
      expect(
        () => DecentOAuthClient(
          httpClient: MockClient((request) async => http.Response('', 500)),
          browserAdapter: _NullAdapter(),
          redirectUri: kMobileRedirect,
        ),
        returnsNormally,
      );
    });

    test('rejects a TLS loopback redirect', () {
      expectRejected(Uri.parse('https://127.0.0.1:8721/callback'));
    });

    test('rejects a hostname other than IPv4 loopback', () {
      expectRejected(Uri.parse('http://localhost:8721/callback'));
    });

    test('rejects a non-loopback IPv4 address', () {
      expectRejected(Uri.parse('http://0.0.0.0:8721/callback'));
    });

    test('rejects a loopback redirect without an explicit port', () {
      expectRejected(Uri.parse('http://127.0.0.1/callback'));
    });

    test('rejects a redirect carrying a query', () {
      expectRejected(Uri.parse('http://127.0.0.1:8721/callback?next=1'));
    });

    test('rejects a redirect carrying a fragment', () {
      expectRejected(Uri.parse('http://127.0.0.1:8721/callback#frag'));
    });
  });

  group('fresh authentication', () {
    test('routes the browser through the website sign-in reset', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      unawaited(client.authorize(freshAuthentication: true));
      await pumpEventQueue();

      final launched = adapter.lastAuthorizationUri;
      expect(launched.scheme, 'https');
      expect(launched.host, 'decentespresso.com');
      expect(launched.path, '/support/login');
      expect(launched.queryParameters.keys, unorderedEquals(['reset', 'dest']));
      expect(launched.queryParameters['reset'], '1');

      final supportHop = Uri.parse(launched.queryParameters['dest']!);
      expect(supportHop.hasScheme, isFalse);
      expect(supportHop.path, '/support/');
      expect(supportHop.queryParameters.keys, ['dest']);

      final authorization = Uri.parse(supportHop.queryParameters['dest']!);
      expect(authorization.hasScheme, isFalse);
      expect(authorization.path, '/support/oauth2/authorize');
      expect(authorization.queryParameters['response_type'], 'code');
      expect(authorization.queryParameters['client_id'], 'decaid');
      expect(
        authorization.queryParameters['redirect_uri'],
        kLoopbackRedirect.toString(),
      );
      expect(
        authorization.queryParameters['state'],
        adapter.lastValidator.expectedState,
      );
      expect(authorization.queryParameters['code_challenge_method'], 'S256');
      expect(
        authorization.queryParameters['code_challenge'],
        hasLength(greaterThan(20)),
      );
    });

    test('keeps the transaction state for callback validation', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      final pending = client.authorize(freshAuthentication: true);
      await pumpEventQueue();
      final state = adapter.lastValidator.expectedState!;
      expect(state, isNotEmpty);

      adapter.deliver(withCode(kLoopbackRedirect, 'auth-code-fresh', state));

      final session = await pending;
      expect(session.tokens.accessToken, 'access-token-1');
      expect(session.identity.accountId, 'account-abc');
      expect(
        server.to(kTokenUrl).single.headers['content-type'],
        contains('application/x-www-form-urlencoded'),
      );
    });

    test('launches the authorization endpoint directly by default', () async {
      final server = _happyServer();
      final adapter = _ManualAdapter();
      final client = clientFor(server.client, adapter);

      unawaited(client.authorize());
      await pumpEventQueue();

      final launched = adapter.lastAuthorizationUri;
      expect(launched.toString(), startsWith(kAuthorizeUrl));
      expect(launched.queryParameters.containsKey('reset'), isFalse);
      adapter.deliver(
        withCode(
          kLoopbackRedirect,
          'auth-code-plain',
          adapter.lastValidator.expectedState!,
        ),
      );
      await pumpEventQueue();
    });
  });

  group('website sign-out', () {
    test('opens the account site sign-out page', () async {
      final adapter = _ManualAdapter();
      final client = clientFor(_happyServer().client, adapter);

      expect(await client.openWebsiteSignOut(), isTrue);
      expect(
        adapter.signOutUris.single.toString(),
        'https://decentespresso.com/support/logout',
      );
    });

    test('reports a browser that refused the page', () async {
      final adapter = _ManualAdapter()..signOutResult = false;
      final client = clientFor(_happyServer().client, adapter);

      expect(await client.openWebsiteSignOut(), isFalse);
    });

    test('reports a browser that failed to open', () async {
      final adapter = _ManualAdapter()
        ..signOutFailure = StateError('no browser');
      final client = clientFor(_happyServer().client, adapter);

      expect(await client.openWebsiteSignOut(), isFalse);
    });

    test('reports a browser adapter without a sign-out page', () async {
      final client = clientFor(_happyServer().client, _NullAdapter());

      expect(await client.openWebsiteSignOut(), isFalse);
    });

    test('a launcher that never returns is bounded', () async {
      final adapter = _StuckSignOutAdapter();
      final client = DecentOAuthClient(
        httpClient: _happyServer().client,
        browserAdapter: adapter,
        redirectUri: kLoopbackRedirect,
        signOutLaunchTimeout: const Duration(milliseconds: 20),
      );

      expect(await client.openWebsiteSignOut(), isFalse);
      expect(adapter.signOutCalls, 1);
    });
  });
}
