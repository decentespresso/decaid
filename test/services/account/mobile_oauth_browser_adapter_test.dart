import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/mobile_oauth_browser_adapter.dart';

const String kState = 'state-marker-91ad';
final Uri kAuthorization = Uri.parse(
  'https://decentespresso.com/support/oauth2/authorize?response_type=code'
  '&client_id=decaid&code_challenge=challenge-marker&state=$kState',
);

class _Validator implements OAuthCallbackValidator {
  const _Validator(this.expectedState);

  @override
  final String expectedState;

  @override
  OAuthCallbackValidation validate(Uri callback) {
    if (callback.scheme != kDecentOAuthMobileRedirect.scheme) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongScheme);
    }
    if (callback.path != kDecentOAuthMobileRedirect.path) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongPath);
    }
    final state = callback.queryParameters['state'];
    if (state == null || state.isEmpty) {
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

class _UnknownStateValidator implements OAuthCallbackValidator {
  const _UnknownStateValidator();

  @override
  String? get expectedState => null;

  @override
  OAuthCallbackValidation validate(Uri callback) =>
      const OAuthCallbackIgnored(OAuthCallbackRejection.missingState);
}

Uri callbackUri({String state = kState, String code = 'code-marker'}) => Uri(
  scheme: kDecentOAuthMobileRedirect.scheme,
  path: kDecentOAuthMobileRedirect.path,
  queryParameters: <String, String>{'code': code, 'state': state},
);

TypeMatcher<DecentOAuthException> oauthError(DecentOAuthErrorKind kind) =>
    isA<DecentOAuthException>().having((e) => e.kind, 'kind', kind);

class _Platform {
  _Platform()
    : channel = const MethodChannel(kDecentOAuthBrowserChannelName),
      storeChannel = const MethodChannel(kDecentOAuthStoreChannelName);

  final MethodChannel channel;
  final MethodChannel storeChannel;
  final List<MethodCall> calls = <MethodCall>[];
  bool startResult = true;
  Object? startFailure;
  bool signOutResult = true;
  Object? signOutFailure;
  bool storeCommitResult = true;
  Object? storeCommitFailure;

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void install() {
    _messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'start') {
        final failure = startFailure;
        if (failure != null) throw failure;
        return startResult;
      }
      if (call.method == 'close') return null;
      if (call.method == 'signOut') {
        final failure = signOutFailure;
        if (failure != null) throw failure;
        return signOutResult;
      }
      return null;
    });
    _messenger.setMockMethodCallHandler(storeChannel, (call) async {
      calls.add(call);
      if (call.method == 'commit') {
        final failure = storeCommitFailure;
        if (failure != null) throw failure;
        return storeCommitResult;
      }
      return null;
    });
  }

  void uninstall() {
    _messenger.setMockMethodCallHandler(channel, null);
    _messenger.setMockMethodCallHandler(storeChannel, null);
  }

  List<String> get methods => calls.map((call) => call.method).toList();

  Map<Object?, Object?> argsOf(String method) =>
      calls.firstWhere((call) => call.method == method).arguments
          as Map<Object?, Object?>;

  Map<Object?, Object?> lastArgsOf(String method) =>
      calls.lastWhere((call) => call.method == method).arguments
          as Map<Object?, Object?>;

  Future<void> deliver(int attempt, String status, {String? callback}) async {
    await _messenger.handlePlatformMessage(
      kDecentOAuthBrowserChannelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('oauthResult', <String, Object?>{
          'attempt': attempt,
          'status': status,
          'callback': callback,
        }),
      ),
      (ByteData? _) {},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Platform platform;
  late MobileOAuthBrowserAdapter adapter;
  late OAuthCancellation cancellation;

  MobileOAuthBrowserAdapter buildAdapter() =>
      MobileOAuthBrowserAdapter(redirectUri: kDecentOAuthMobileRedirect);

  setUp(() {
    platform = _Platform()..install();
    adapter = buildAdapter();
    cancellation = OAuthCancellation();
    addTearDown(adapter.close);
  });

  Future<Uri?> awaitCallback({Uri? authorization, String state = kState}) =>
      adapter.awaitCallback(
        authorizationUri: authorization ?? kAuthorization,
        validator: _Validator(state),
        cancellation: cancellation,
      );

  test('starts the system browser with the registered callback', () async {
    final pending = awaitCallback();
    await pumpEventQueue();

    expect(platform.methods, <String>['start']);
    expect(platform.argsOf('start'), <Object?, Object?>{
      'attempt': 1,
      'authorizationUri': kAuthorization.toString(),
      'redirectUri': kDecentOAuthMobileRedirect.toString(),
      'state': kState,
    });

    await platform.deliver(1, 'callback', callback: callbackUri().toString());
    expect(await pending, callbackUri());
    expect(platform.methods, <String>['start']);
  });

  test(
    'rejects a callback whose state does not belong to the attempt',
    () async {
      final pending = awaitCallback();
      final rejection = expectLater(
        pending,
        throwsA(oauthError(DecentOAuthErrorKind.callbackRejected)),
      );
      await pumpEventQueue();

      await platform.deliver(
        1,
        'callback',
        callback: callbackUri(state: 'state-marker-other').toString(),
      );

      await rejection;
    },
  );

  test('rejects a malformed callback without exposing platform text', () async {
    final pending = awaitCallback();
    final rejection = expectLater(
      pending,
      throwsA(
        oauthError(DecentOAuthErrorKind.callbackRejected).having(
          (e) => e.message,
          'message',
          isNot(contains('not-a-callback-uri')),
        ),
      ),
    );
    await pumpEventQueue();

    await platform.deliver(1, 'callback', callback: 'not-a-callback-uri');

    await rejection;
  });

  test('report a denial as a recoverable authorization failure', () async {
    final pending = awaitCallback();
    await pumpEventQueue();

    await platform.deliver(
      1,
      'callback',
      callback: Uri(
        scheme: kDecentOAuthMobileRedirect.scheme,
        path: kDecentOAuthMobileRedirect.path,
        queryParameters: <String, String>{
          'error': 'access_denied',
          'state': kState,
        },
      ).toString(),
    );

    final callback = await pending;
    expect(callback, isNotNull);
    final validation = _Validator(kState).validate(callback!);
    expect(
      validation,
      isA<OAuthCallbackFailed>().having(
        (failed) => failed.reason,
        'reason',
        OAuthCallbackFailure.accessDenied,
      ),
    );
  });

  test('completes with null when the platform session is dismissed', () async {
    final pending = awaitCallback();
    await pumpEventQueue();

    await platform.deliver(1, 'cancelled');

    expect(await pending, isNull);
  });

  test(
    'completes with null and closes the platform session on cancellation',
    () async {
      final pending = awaitCallback();
      await pumpEventQueue();

      cancellation.cancel();

      expect(await pending, isNull);
      expect(platform.methods, <String>['start']);
      await adapter.close();
      expect(platform.methods, <String>['start', 'close']);
      expect(platform.argsOf('close'), <Object?, Object?>{'attempt': 1});
    },
  );

  test(
    'reports a sanitized rejection when the platform refuses a callback',
    () async {
      final pending = awaitCallback();
      final rejection = expectLater(
        pending,
        throwsA(oauthError(DecentOAuthErrorKind.callbackRejected)),
      );
      await pumpEventQueue();

      await platform.deliver(1, 'rejected');

      await rejection;
    },
  );

  test('reports a sanitized failure when the platform session fails', () async {
    final pending = awaitCallback();
    final failure = expectLater(
      pending,
      throwsA(oauthError(DecentOAuthErrorKind.adapterFailure)),
    );
    await pumpEventQueue();

    await platform.deliver(1, 'failed');

    await failure;
  });

  test('fails recoverably when the system browser cannot be started', () async {
    platform.startResult = false;

    await expectLater(
      awaitCallback(),
      throwsA(oauthError(DecentOAuthErrorKind.browserUnavailable)),
    );
  });

  test(
    'fails recoverably and without platform detail on a platform error',
    () async {
      platform.startFailure = PlatformException(
        code: 'OAUTH_INTERNAL',
        message: 'secret-platform-detail',
      );

      await expectLater(
        awaitCallback(),
        throwsA(
          oauthError(DecentOAuthErrorKind.browserUnavailable).having(
            (e) => e.message,
            'message',
            allOf(
              isNot(contains('secret-platform-detail')),
              isNot(contains('OAUTH_INTERNAL')),
            ),
          ),
        ),
      );
    },
  );

  test('fails recoverably when no platform bridge is installed', () async {
    platform.uninstall();

    await expectLater(
      awaitCallback(),
      throwsA(oauthError(DecentOAuthErrorKind.browserUnavailable)),
    );
  });

  test(
    'refuses an authorization request without a transaction state',
    () async {
      await expectLater(
        adapter.awaitCallback(
          authorizationUri: Uri.parse(
            'https://decentespresso.com/support/oauth2/authorize?client_id=decaid',
          ),
          validator: const _UnknownStateValidator(),
          cancellation: cancellation,
        ),
        throwsA(oauthError(DecentOAuthErrorKind.adapterFailure)),
      );
      expect(platform.methods, isEmpty);
    },
  );

  test('ignores a late result for a superseded attempt', () async {
    final first = awaitCallback();
    await pumpEventQueue();

    final second = awaitCallback();
    await pumpEventQueue();

    expect(await first, isNull);
    expect(platform.methods, <String>['start', 'close', 'start']);
    expect(platform.calls[1].arguments, <Object?, Object?>{'attempt': 1});
    expect(platform.lastArgsOf('start')['attempt'], 2);

    await platform.deliver(1, 'cancelled');
    await platform.deliver(1, 'callback', callback: callbackUri().toString());
    await platform.deliver(2, 'callback', callback: callbackUri().toString());

    expect(await second, callbackUri());
  });

  test('ignores a callback delivered after the attempt ended', () async {
    final pending = awaitCallback();
    await pumpEventQueue();
    await platform.deliver(1, 'callback', callback: callbackUri().toString());
    expect(await pending, callbackUri());

    await platform.deliver(1, 'cancelled');

    expect(
      platform.calls.where((call) => call.method == 'close'),
      isEmpty,
      reason: 'the platform must not be addressed after the attempt ended',
    );
  });

  test('refuses redirects that are not the registered custom scheme', () {
    expect(
      () => MobileOAuthBrowserAdapter(
        redirectUri: Uri.parse('http://127.0.0.1:8721/callback'),
      ),
      throwsArgumentError,
    );
    expect(
      () => MobileOAuthBrowserAdapter(
        redirectUri: Uri.parse('decaid:/oauth2redirect'),
      ),
      throwsArgumentError,
    );
    expect(
      () => MobileOAuthBrowserAdapter(
        redirectUri: Uri.parse('com.decentespresso.decaid:/'),
      ),
      throwsArgumentError,
    );
  });

  test('commits the fixed OAuth secure store namespace', () async {
    const store = DecentOAuthSecureStore();

    expect(await store.commit(), isTrue);
    expect(
      platform.calls.firstWhere((call) => call.method == 'commit').arguments,
      isNull,
    );
    expect(kDecentOAuthStoreNamespace, 'decaid_account_oauth');
  });

  test('reports a failed secure store commit as non-durable', () async {
    const store = DecentOAuthSecureStore();

    platform.storeCommitResult = false;
    expect(await store.commit(), isFalse);

    platform.storeCommitFailure = PlatformException(
      code: 'OAUTH_STORAGE',
      message: 'secret-storage-detail',
    );
    expect(await store.commit(), isFalse);
  });

  test('reports a missing secure store bridge as non-durable', () async {
    platform.uninstall();

    expect(await const DecentOAuthSecureStore().commit(), isFalse);
  });

  test(
    'a wrapped launch keeps the transaction state for the platform',
    () async {
      final wrapped = Uri.parse(
        'https://decentespresso.com/support/login?reset=1&dest='
        '%2Fsupport%2F%3Fdest%3D%252Fsupport%252Foauth2%252Fauthorize%253Fstate'
        '%253D$kState',
      );

      final pending = awaitCallback(authorization: wrapped);
      await pumpEventQueue();

      expect(platform.argsOf('start'), <Object?, Object?>{
        'attempt': 1,
        'authorizationUri': wrapped.toString(),
        'redirectUri': kDecentOAuthMobileRedirect.toString(),
        'state': kState,
      });

      await platform.deliver(1, 'callback', callback: callbackUri().toString());
      expect(await pending, callbackUri());
    },
  );

  test('opens the website sign-out page in the platform browser', () async {
    final page = Uri.parse('https://decentespresso.com/support/logout');

    expect(await adapter.openSignOutPage(page), isTrue);
    expect(platform.argsOf('signOut'), <Object?, Object?>{
      'uri': page.toString(),
    });
  });

  test('reports a platform that declined the sign-out page', () async {
    final page = Uri.parse('https://decentespresso.com/support/logout');

    platform.signOutResult = false;
    expect(await adapter.openSignOutPage(page), isFalse);

    platform.signOutFailure = PlatformException(code: 'BROWSER_UNAVAILABLE');
    expect(await adapter.openSignOutPage(page), isFalse);
  });
}
