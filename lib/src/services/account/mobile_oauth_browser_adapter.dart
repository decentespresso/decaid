import 'dart:async';

import 'package:flutter/services.dart';

import 'decent_oauth_client.dart';

const String kDecentOAuthBrowserChannelName =
    'com.decentespresso.decaid/oauth_browser';

const String kDecentOAuthStoreChannelName =
    'com.decentespresso.decaid/oauth_store';

const String kDecentOAuthStoreNamespace = 'decaid_account_oauth';

final Uri kDecentOAuthMobileRedirect = Uri.parse(
  'com.decentespresso.decaid:/oauth2redirect',
);

class MobileOAuthBrowserAdapter
    implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  MobileOAuthBrowserAdapter({required Uri redirectUri, MethodChannel? channel})
    : _redirectUri = _checkedRedirectUri(redirectUri),
      _channel =
          channel ?? const MethodChannel(kDecentOAuthBrowserChannelName) {
    _channel.setMethodCallHandler(_handlePlatformCall);
  }

  final Uri _redirectUri;
  final MethodChannel _channel;

  int _sequence = 0;
  _MobileAttempt? _attempt;

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    await close();
    if (cancellation.isCancelled) return null;
    final state =
        validator.expectedState ?? authorizationUri.queryParameters['state'];
    if (state == null || state.isEmpty) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.adapterFailure,
        'the authorization request has no transaction identifier',
      );
    }
    final attempt = _attempt = _MobileAttempt(
      id: ++_sequence,
      validator: validator,
    );
    unawaited(cancellation.whenCancelled.then((_) => _settle(attempt, null)));
    final bool started;
    try {
      started =
          await _channel.invokeMethod<bool>('start', <String, Object?>{
            'attempt': attempt.id,
            'authorizationUri': authorizationUri.toString(),
            'redirectUri': _redirectUri.toString(),
            'state': state,
          }) ??
          false;
    } catch (_) {
      if (attempt.settled) return attempt.callback.future;
      _settle(attempt, null);
      throw const DecentOAuthException(
        DecentOAuthErrorKind.browserUnavailable,
        'No system browser accepted the sign-in request.',
      );
    }
    if (!started) {
      _settle(attempt, null);
      throw const DecentOAuthException(
        DecentOAuthErrorKind.browserUnavailable,
        'No system browser accepted the sign-in request.',
      );
    }
    final callback = await attempt.callback.future;
    final rejected = attempt.rejected;
    if (rejected != null) throw rejected;
    return callback;
  }

  @override
  Future<bool> openSignOutPage(Uri uri) async {
    try {
      return await _channel.invokeMethod<bool>('signOut', <String, Object?>{
            'uri': uri.toString(),
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> close() async {
    final attempt = _attempt;
    _attempt = null;
    if (attempt == null) return;
    _settle(attempt, null);
    try {
      await _channel.invokeMethod<void>('close', <String, Object?>{
        'attempt': attempt.id,
      });
    } catch (_) {
      return;
    }
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'oauthResult') return null;
    final arguments = call.arguments;
    if (arguments is! Map) return null;
    final attempt = _attempt;
    final id = arguments['attempt'];
    if (attempt == null || attempt.settled || id != attempt.id) return null;
    switch (arguments['status']) {
      case 'callback':
        _deliver(attempt, arguments['callback']);
      case 'cancelled':
        _settle(attempt, null);
      case 'rejected':
        _reject(
          attempt,
          const DecentOAuthException(
            DecentOAuthErrorKind.callbackRejected,
            'the authorization callback does not belong to this transaction',
          ),
        );
      case 'failed':
        _reject(
          attempt,
          const DecentOAuthException(
            DecentOAuthErrorKind.adapterFailure,
            'the system browser session failed',
          ),
        );
    }
    return null;
  }

  void _deliver(_MobileAttempt attempt, Object? raw) {
    final callback = raw is String ? Uri.tryParse(raw) : null;
    if (callback == null) {
      _reject(
        attempt,
        const DecentOAuthException(
          DecentOAuthErrorKind.callbackRejected,
          'the authorization callback was not readable',
        ),
      );
      return;
    }
    switch (attempt.validator.validate(callback)) {
      case OAuthCallbackAccepted():
      case OAuthCallbackFailed():
        _settle(attempt, callback);
      case OAuthCallbackIgnored(:final reason):
        _reject(
          attempt,
          DecentOAuthException(
            DecentOAuthErrorKind.callbackRejected,
            'the authorization callback does not belong to this transaction '
            '(${reason.name})',
          ),
        );
    }
  }

  void _settle(_MobileAttempt attempt, Uri? callback) {
    if (attempt.settled) return;
    attempt.settled = true;
    attempt.callback.complete(callback);
  }

  void _reject(_MobileAttempt attempt, DecentOAuthException error) {
    if (attempt.settled) return;
    attempt.rejected = error;
    _settle(attempt, null);
  }

  static Uri _checkedRedirectUri(Uri uri) {
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'native callbacks must not use an http scheme',
      );
    }
    if (!uri.scheme.contains('.')) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'native callback schemes must be reverse-domain',
      );
    }
    if (uri.hasAuthority || uri.host.isNotEmpty || uri.userInfo.isNotEmpty) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'native callbacks must not carry an authority',
      );
    }
    if (uri.path.isEmpty || uri.path == '/') {
      throw ArgumentError.value(uri, 'redirectUri', 'must declare a path');
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'must not carry a query or fragment',
      );
    }
    return uri;
  }
}

class _MobileAttempt {
  _MobileAttempt({required this.id, required this.validator});

  final int id;
  final OAuthCallbackValidator validator;
  final Completer<Uri?> callback = Completer<Uri?>();

  DecentOAuthException? rejected;
  bool settled = false;
}

class DecentOAuthSecureStore {
  const DecentOAuthSecureStore({
    this._channel = const MethodChannel(kDecentOAuthStoreChannelName),
  });

  final MethodChannel _channel;

  Future<bool> commit() async {
    try {
      return await _channel.invokeMethod<bool>('commit') ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// Commits the default legacy secure-storage preferences.
///
/// On Android the plugin acknowledges a legacy write from its in-memory map
/// before the write reaches disk, so only this commit proves that the record
/// survived. The method takes no arguments: no key, namespace or credential
/// can cross the channel.
class DecentLegacySecureStore {
  const DecentLegacySecureStore({
    this.timeout = const Duration(seconds: 5),
    this._channel = const MethodChannel(kDecentOAuthStoreChannelName),
  });

  final MethodChannel _channel;
  final Duration timeout;

  Future<bool> commit() async {
    try {
      return await _channel
              .invokeMethod<bool>('commitLegacy')
              .timeout(timeout, onTimeout: () => false) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
