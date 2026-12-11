import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

const Duration kDecentOAuthAuthorizeTimeout = Duration(minutes: 5);

const Duration kDecentOAuthRequestTimeout = Duration(seconds: 30);

const Duration kDecentOAuthAdapterCloseTimeout = Duration(seconds: 5);

const Duration kDecentOAuthSignOutLaunchTimeout = Duration(seconds: 5);

enum DecentOAuthErrorKind {
  cancelled,
  superseded,
  browserUnavailable,
  portUnavailable,
  adapterFailure,
  callbackTimeout,
  callbackRejected,
  accessDenied,
  tokenRejected,
  unauthorized,
  identityUnavailable,
  invalidServerResponse,
  serverError,
  transportPreDispatch,
  transportAmbiguous,
}

class DecentOAuthException implements Exception {
  const DecentOAuthException(this.kind, this.message);

  final DecentOAuthErrorKind kind;
  final String message;

  bool get mayHaveBeenProcessed =>
      kind == DecentOAuthErrorKind.transportAmbiguous;

  @override
  String toString() => 'DecentOAuthException(${kind.name}): $message';
}

class OAuthTokenPair {
  const OAuthTokenPair({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  bool isExpiredAt(DateTime time) => !time.isBefore(expiresAt);
}

class DecentAccountIdentity {
  const DecentAccountIdentity({required this.accountId, this.email});

  final String accountId;

  final String? email;
}

class DecentOAuthSession {
  const DecentOAuthSession({required this.tokens, required this.identity});

  final OAuthTokenPair tokens;
  final DecentAccountIdentity identity;
}

/// Reads the verified account identity out of an account-endpoint body.
DecentAccountIdentity? parseDecentAccountIdentity(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  final accountId = decoded['account_id'];
  if (accountId is! String || accountId.trim().isEmpty) return null;
  final email = decoded['email'];
  return DecentAccountIdentity(
    accountId: accountId,
    email: email is String && email.trim().isNotEmpty ? email : null,
  );
}

class OAuthCancellation {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;

  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

enum OAuthCallbackRejection {
  wrongScheme,
  wrongAuthority,
  wrongPort,
  wrongPath,
  fragmentPresent,
  malformed,
  duplicateParameter,
  missingState,
  stateMismatch,
  conflictingResponse,
  missingCode,
}

enum OAuthCallbackFailure { accessDenied, authorizationError }

sealed class OAuthCallbackValidation {
  const OAuthCallbackValidation();
}

final class OAuthCallbackAccepted extends OAuthCallbackValidation {
  const OAuthCallbackAccepted({required this.code, required this.state});

  final String code;
  final String state;
}

final class OAuthCallbackIgnored extends OAuthCallbackValidation {
  const OAuthCallbackIgnored(this.reason);

  final OAuthCallbackRejection reason;
}

final class OAuthCallbackFailed extends OAuthCallbackValidation {
  const OAuthCallbackFailed(this.reason);

  final OAuthCallbackFailure reason;
}

abstract class OAuthCallbackValidator {
  OAuthCallbackValidation validate(Uri callback);

  String? get expectedState => null;
}

abstract class OAuthBrowserAdapter {
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  });

  Future<void> close();
}

abstract interface class OAuthWebsiteSignOutLauncher {
  Future<bool> openSignOutPage(Uri uri);
}

class DecentOAuthClient {
  DecentOAuthClient({
    required this._httpClient,
    required this._browserAdapter,
    required Uri redirectUri,
    this._authorizeTimeout = kDecentOAuthAuthorizeTimeout,
    this._requestTimeout = kDecentOAuthRequestTimeout,
    this._adapterCloseTimeout = kDecentOAuthAdapterCloseTimeout,
    this._signOutLaunchTimeout = kDecentOAuthSignOutLaunchTimeout,
  }) : _redirectUri = _checkedRedirectUri(redirectUri);

  static const String _originHost = 'decentespresso.com';
  static const String _clientId = 'decaid';
  static const String _tokenPath = '/support/oauth2/token';
  static const String _authorizePath = '/support/oauth2/authorize';
  static const String _apiPathPrefix = '/support/api/';
  static const String _accountPath = '/support/api/account';
  static const String _logoutPath = '/support/api/logout';
  static const String _loginPath = '/support/login';
  static const String _supportPath = '/support/';
  static const String _websiteSignOutPath = '/support/logout';
  static final Uri _origin = Uri(scheme: 'https', host: _originHost);
  static final RegExp _tokenPattern = RegExp(r'^[\x21-\x7E]{1,4096}$');

  final http.Client _httpClient;
  final OAuthBrowserAdapter _browserAdapter;
  final Uri _redirectUri;
  final Duration _authorizeTimeout;
  final Duration _requestTimeout;
  final Duration _adapterCloseTimeout;
  final Duration _signOutLaunchTimeout;
  final Random _random = Random.secure();

  _PendingAuthorization? _pending;
  _PendingAuthorization? _adapterOwner;

  Uri get redirectUri => _redirectUri;

  Future<DecentOAuthSession> authorize({bool freshAuthentication = false}) {
    final previous = _pending;
    if (previous != null) {
      _fail(
        previous,
        const DecentOAuthException(
          DecentOAuthErrorKind.superseded,
          'a newer sign-in attempt superseded this one',
        ),
      );
    }
    final transaction = _newTransaction(freshAuthentication);
    _pending = transaction;
    unawaited(_run(transaction));
    return transaction.completer.future;
  }

  void cancelPending() {
    final transaction = _pending;
    if (transaction == null) return;
    _fail(
      transaction,
      const DecentOAuthException(
        DecentOAuthErrorKind.cancelled,
        'authorization was cancelled',
      ),
    );
  }

  Future<OAuthTokenPair> refresh(String refreshToken) async {
    if (refreshToken.isEmpty) {
      throw ArgumentError.value(
        refreshToken,
        'refreshToken',
        'must not be empty',
      );
    }
    _credential(refreshToken);
    final pair = _parseTokenPair(
      await _postForm(<String, String>{
        'grant_type': 'refresh_token',
        'client_id': _clientId,
        'refresh_token': refreshToken,
      }),
    );
    if (pair.refreshToken == refreshToken) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.invalidServerResponse,
        'the token endpoint did not rotate the refresh token',
      );
    }
    return pair;
  }

  Future<DecentAccountIdentity> fetchIdentity(String accessToken) =>
      _fetchIdentity(accessToken);

  Future<DecentAccountIdentity> fetchIdentityWithLegacyCredential({
    required String email,
    required String password,
  }) {
    final basic = base64Encode(
      utf8.encode('${email.trim()}:${password.trim()}'),
    );
    return _fetchIdentityWith('Basic $basic');
  }

  Future<void> revoke(String accessToken) async {
    final response = await _sendAbortable(
      'POST',
      _logoutPath,
      headers: <String, String>{
        'authorization': 'Bearer ${_credential(accessToken)}',
      },
    );
    final status = response.statusCode;
    if (status == 200 || status == 202 || status == 204) return;
    if (status == 401 || status == 403 || status == 404) return;
    throw const DecentOAuthException(
      DecentOAuthErrorKind.serverError,
      'revocation was not accepted by the account server',
    );
  }

  Future<http.Response> sendAuthenticated(
    http.BaseRequest request, {
    required String accessToken,
  }) async {
    if (!_isSupportApiRequest(request.url)) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportPreDispatch,
        'request refused before dispatch: not an approved account API resource',
      );
    }
    request.headers['authorization'] = 'Bearer ${_credential(accessToken)}';
    return _send(request);
  }

  Future<bool> openWebsiteSignOut() async {
    final adapter = _browserAdapter;
    if (adapter is! OAuthWebsiteSignOutLauncher) return false;
    final launcher = adapter as OAuthWebsiteSignOutLauncher;
    try {
      return await launcher
          .openSignOutPage(_endpoint(_websiteSignOutPath))
          .timeout(_signOutLaunchTimeout);
    } on Object {
      return false;
    }
  }

  _PendingAuthorization _newTransaction(bool freshAuthentication) {
    final state = _randomUrlSafeToken();
    final verifier = _randomUrlSafeToken();
    return _PendingAuthorization(
      state: state,
      codeVerifier: verifier,
      codeChallenge: _s256(verifier),
      freshAuthentication: freshAuthentication,
      validator: _CallbackValidator(
        redirectUri: _redirectUri,
        expectedState: state,
      ),
    );
  }

  Future<void> _run(_PendingAuthorization transaction) async {
    transaction.timeoutTimer = Timer(_authorizeTimeout, () {
      _fail(
        transaction,
        const DecentOAuthException(
          DecentOAuthErrorKind.callbackTimeout,
          'authorization did not complete in time',
        ),
      );
    });
    var ownsAdapter = false;
    try {
      ownsAdapter = await _acquireAdapter(transaction);
      if (!ownsAdapter) return;
      final callback = await _awaitCallback(transaction);
      if (_isFenced(transaction)) return;
      if (callback == null) {
        throw const DecentOAuthException(
          DecentOAuthErrorKind.cancelled,
          'authorization was cancelled',
        );
      }
      final code = _acceptedCode(transaction, callback);
      await _closeAdapterBeforeExchange(transaction);
      _releaseAdapter(transaction);
      if (_isFenced(transaction)) return;
      final tokens = await _exchangeCode(code, transaction);
      if (_isFenced(transaction)) return;
      final identity = await _fetchIdentity(
        tokens.accessToken,
        transaction.cancellation,
      );
      if (_isFenced(transaction)) return;
      _succeed(
        transaction,
        DecentOAuthSession(tokens: tokens, identity: identity),
      );
    } on DecentOAuthException catch (error) {
      _fail(transaction, error);
    } catch (_) {
      _fail(
        transaction,
        const DecentOAuthException(
          DecentOAuthErrorKind.adapterFailure,
          'the platform browser or callback listener failed',
        ),
      );
    } finally {
      if (ownsAdapter) {
        await _closeAdapter(transaction);
        _releaseAdapter(transaction);
      }
    }
  }

  Future<bool> _acquireAdapter(_PendingAuthorization transaction) async {
    await Future<void>.value();
    while (true) {
      final owner = _adapterOwner;
      if (owner != null) {
        try {
          await owner.released.future.timeout(_adapterCloseTimeout);
        } on TimeoutException {
          if (_isFenced(transaction)) return false;
          throw const DecentOAuthException(
            DecentOAuthErrorKind.adapterFailure,
            'the previous browser or callback listener is still closing',
          );
        }
        continue;
      }
      if (_isFenced(transaction)) return false;
      _adapterOwner = transaction;
      return true;
    }
  }

  void _releaseAdapter(_PendingAuthorization transaction) {
    if (!identical(_adapterOwner, transaction)) return;
    _adapterOwner = null;
    if (!transaction.released.isCompleted) transaction.released.complete();
  }

  Future<Uri?> _awaitCallback(_PendingAuthorization transaction) {
    return Future.any<Uri?>(<Future<Uri?>>[
      _browserAdapter.awaitCallback(
        authorizationUri: _authorizationUri(transaction),
        validator: transaction.validator,
        cancellation: transaction.cancellation,
      ),
      transaction.cancellation.whenCancelled.then<Uri?>((_) => null),
    ]);
  }

  Future<void> _closeAdapter(_PendingAuthorization transaction) {
    if (transaction.closeStarted) return transaction.closeFuture;
    transaction.closeStarted = true;
    transaction.closeFuture = _browserAdapter.close().catchError((Object _) {});
    return transaction.closeFuture;
  }

  Future<void> _closeAdapterBeforeExchange(
    _PendingAuthorization transaction,
  ) async {
    try {
      await _closeAdapter(transaction).timeout(_adapterCloseTimeout);
    } on TimeoutException {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.adapterFailure,
        'the callback listener did not close in time',
      );
    }
  }

  String _acceptedCode(_PendingAuthorization transaction, Uri callback) {
    final validation = transaction.validator.validate(callback);
    if (validation is OAuthCallbackAccepted) return validation.code;
    if (validation is OAuthCallbackFailed) {
      if (validation.reason == OAuthCallbackFailure.accessDenied) {
        throw const DecentOAuthException(
          DecentOAuthErrorKind.accessDenied,
          'authorization was denied',
        );
      }
      throw const DecentOAuthException(
        DecentOAuthErrorKind.callbackRejected,
        'the authorization server rejected the request',
      );
    }
    final reason = (validation as OAuthCallbackIgnored).reason;
    throw DecentOAuthException(
      DecentOAuthErrorKind.callbackRejected,
      'the callback does not belong to this transaction (${reason.name})',
    );
  }

  Future<OAuthTokenPair> _exchangeCode(
    String code,
    _PendingAuthorization transaction,
  ) async {
    final response = await _postForm(<String, String>{
      'grant_type': 'authorization_code',
      'client_id': _clientId,
      'code': code,
      'redirect_uri': _redirectUri.toString(),
      'code_verifier': transaction.codeVerifier,
    }, cancellation: transaction.cancellation);
    return _parseTokenPair(response, anyRejectionIsDefinitive: true);
  }

  Future<http.Response> _postForm(
    Map<String, String> fields, {
    OAuthCancellation? cancellation,
  }) => _sendAbortable(
    'POST',
    _tokenPath,
    headers: const <String, String>{
      'content-type': 'application/x-www-form-urlencoded',
    },
    body: Uri(queryParameters: fields).query,
    cancellation: cancellation,
  );

  Future<DecentAccountIdentity> _fetchIdentity(
    String accessToken, [
    OAuthCancellation? cancellation,
  ]) async =>
      _fetchIdentityWith('Bearer ${_credential(accessToken)}', cancellation);

  Future<DecentAccountIdentity> _fetchIdentityWith(
    String authorization, [
    OAuthCancellation? cancellation,
  ]) async => _parseIdentity(
    await _sendAbortable(
      'GET',
      _accountPath,
      headers: <String, String>{'authorization': authorization},
      cancellation: cancellation,
    ),
  );

  Future<http.Response> _sendAbortable(
    String method,
    String path, {
    Map<String, String>? headers,
    String? body,
    OAuthCancellation? cancellation,
  }) {
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      method,
      _endpoint(path),
      abortTrigger: abort.future,
    );
    if (headers != null) request.headers.addAll(headers);
    if (body != null) request.body = body;
    return _send(request, abort: abort, cancellation: cancellation);
  }

  Future<http.Response> _send(
    http.BaseRequest request, {
    Completer<void>? abort,
    OAuthCancellation? cancellation,
  }) async {
    if (!_isAccountRequest(request.url)) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportPreDispatch,
        'request refused before dispatch: not the approved account origin',
      );
    }
    request.followRedirects = false;
    void abortRequest() {
      if (abort != null && !abort.isCompleted) abort.complete();
    }

    final deadline = Timer(_requestTimeout, abortRequest);
    if (cancellation != null) {
      unawaited(cancellation.whenCancelled.then((_) => abortRequest()));
    }
    try {
      final streamed = await _httpClient
          .send(request)
          .timeout(
            _requestTimeout,
            onTimeout: () {
              abortRequest();
              throw const DecentOAuthException(
                DecentOAuthErrorKind.transportAmbiguous,
                'the account request did not complete in time',
              );
            },
          );
      final response = await http.Response.fromStream(streamed).timeout(
        _requestTimeout,
        onTimeout: () {
          abortRequest();
          throw const DecentOAuthException(
            DecentOAuthErrorKind.transportAmbiguous,
            'the account response could not be read in time',
          );
        },
      );
      final status = response.statusCode;
      if (status >= 300 && status < 400) {
        throw const DecentOAuthException(
          DecentOAuthErrorKind.invalidServerResponse,
          'the account server returned a redirect, which is refused',
        );
      }
      return response;
    } on DecentOAuthException {
      rethrow;
    } catch (_) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportAmbiguous,
        'the request may not have reached the account server',
      );
    } finally {
      deadline.cancel();
    }
  }

  OAuthTokenPair _parseTokenPair(
    http.Response response, {
    bool anyRejectionIsDefinitive = false,
  }) {
    final status = response.statusCode;
    if (status >= 400) {
      if (_rejectionIsDefinitive(
        status,
        response.body,
        anyRejectionIsDefinitive,
      )) {
        throw const DecentOAuthException(
          DecentOAuthErrorKind.tokenRejected,
          'the token endpoint rejected the grant',
        );
      }
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportAmbiguous,
        'the token endpoint failed after the grant may have been consumed',
      );
    }
    if (status != 200) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportAmbiguous,
        'the token endpoint returned no usable response for the grant',
      );
    }
    final decoded = _decodeJsonObject(response.body);
    final accessToken = decoded == null
        ? null
        : _tokenValue(decoded['access_token']);
    final refreshToken = decoded == null
        ? null
        : _tokenValue(decoded['refresh_token']);
    final lifetime = decoded == null
        ? null
        : _positiveSeconds(decoded['expires_in']);
    if (accessToken == null || refreshToken == null || lifetime == null) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportAmbiguous,
        'the token endpoint did not return a usable expiring rotating pair',
      );
    }
    return OAuthTokenPair(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: clock.now().add(Duration(seconds: lifetime)),
    );
  }

  /// Only an exact `invalid_grant` answers whether a single-use grant was
  /// consumed; every other 4xx, timeout or malformed body leaves that open.
  static bool _rejectionIsDefinitive(
    int status,
    String body,
    bool anyRejectionIsDefinitive,
  ) {
    if (status == 408 || status == 429 || status >= 500) return false;
    if (anyRejectionIsDefinitive) return true;
    if (status != 400) return false;
    return _decodeJsonObject(body)?['error'] == 'invalid_grant';
  }

  DecentAccountIdentity _parseIdentity(http.Response response) {
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.unauthorized,
        'the account server rejected the credential',
      );
    }
    if (status != 200) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.identityUnavailable,
        'the account identity could not be read',
      );
    }
    final identity = parseDecentAccountIdentity(response.body);
    if (identity == null) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.identityUnavailable,
        'the account server did not return a verified account identifier',
      );
    }
    return identity;
  }

  void _succeed(_PendingAuthorization transaction, DecentOAuthSession session) {
    if (transaction.completer.isCompleted) return;
    transaction.timeoutTimer?.cancel();
    if (identical(_pending, transaction)) _pending = null;
    transaction.completer.complete(session);
  }

  void _fail(_PendingAuthorization transaction, DecentOAuthException error) {
    if (transaction.completer.isCompleted) return;
    transaction.timeoutTimer?.cancel();
    transaction.cancellation.cancel();
    if (identical(_pending, transaction)) _pending = null;
    transaction.completer.completeError(error);
  }

  bool _isFenced(_PendingAuthorization transaction) =>
      transaction.cancellation.isCancelled ||
      transaction.completer.isCompleted ||
      !identical(_pending, transaction);

  Uri _authorizationUri(_PendingAuthorization transaction) {
    final parameters = <String, String>{
      'response_type': 'code',
      'client_id': _clientId,
      'redirect_uri': _redirectUri.toString(),
      'code_challenge': transaction.codeChallenge,
      'code_challenge_method': 'S256',
      'state': transaction.state,
    };
    if (!transaction.freshAuthentication) {
      return _endpoint(_authorizePath).replace(queryParameters: parameters);
    }
    return _freshAuthenticationUri(parameters);
  }

  static Uri _freshAuthenticationUri(Map<String, String> parameters) {
    final authorization = Uri(
      path: _authorizePath,
      queryParameters: parameters,
    );
    final destination = Uri(
      path: _supportPath,
      queryParameters: <String, String>{'dest': authorization.toString()},
    );
    return _endpoint(_loginPath).replace(
      queryParameters: <String, String>{
        'reset': '1',
        'dest': destination.toString(),
      },
    );
  }

  static Uri _endpoint(String path) =>
      Uri(scheme: _origin.scheme, host: _origin.host, path: path);

  static bool _isAccountRequest(Uri uri) =>
      uri.scheme == 'https' &&
      uri.hasAuthority &&
      uri.userInfo.isEmpty &&
      uri.host.toLowerCase() == _origin.host &&
      uri.port == _origin.port;

  static bool _isSupportApiRequest(Uri uri) =>
      _isAccountRequest(uri) &&
      !uri.hasFragment &&
      uri.path.startsWith(_apiPathPrefix) &&
      uri.path.length > _apiPathPrefix.length;

  static String _credential(String token) {
    if (!_tokenPattern.hasMatch(token)) {
      throw const DecentOAuthException(
        DecentOAuthErrorKind.transportPreDispatch,
        'request refused before dispatch: the credential is not a token',
      );
    }
    return token;
  }

  String _randomUrlSafeToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static String _s256(String verifier) => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');

  static Map<String, dynamic>? _decodeJsonObject(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static String? _tokenValue(Object? value) {
    final token = _nonEmptyString(value);
    return token != null && _tokenPattern.hasMatch(token) ? token : null;
  }

  static String? _nonEmptyString(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  static int? _positiveSeconds(Object? value) {
    final seconds = switch (value) {
      final int number => number,
      final String text => int.tryParse(text.trim()),
      _ => null,
    };
    return seconds == null || seconds <= 0 ? null : seconds;
  }

  static Uri _checkedRedirectUri(Uri uri) {
    if (uri.hasFragment) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'must not carry a fragment',
      );
    }
    if (uri.hasQuery) {
      throw ArgumentError.value(uri, 'redirectUri', 'must not carry a query');
    }
    if (uri.userInfo.isNotEmpty) {
      throw ArgumentError.value(uri, 'redirectUri', 'must not carry user info');
    }
    if (uri.scheme == 'http') {
      if (uri.host != '127.0.0.1') {
        throw ArgumentError.value(
          uri,
          'redirectUri',
          'loopback redirects must bind IPv4 loopback',
        );
      }
      if (!uri.hasPort) {
        throw ArgumentError.value(
          uri,
          'redirectUri',
          'loopback redirects must declare the registered port',
        );
      }
    } else if (uri.scheme == 'https') {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'native redirects must not use https',
      );
    } else {
      if (!uri.scheme.contains('.')) {
        throw ArgumentError.value(
          uri,
          'redirectUri',
          'custom schemes must be reverse-domain',
        );
      }
      if (uri.hasAuthority || uri.host.isNotEmpty) {
        throw ArgumentError.value(
          uri,
          'redirectUri',
          'custom schemes must not carry an authority',
        );
      }
    }
    if (uri.path.isEmpty || uri.path == '/') {
      throw ArgumentError.value(uri, 'redirectUri', 'must declare a path');
    }
    return uri;
  }
}

class _PendingAuthorization {
  _PendingAuthorization({
    required this.state,
    required this.codeVerifier,
    required this.codeChallenge,
    required this.freshAuthentication,
    required this.validator,
  });

  final String state;
  final String codeVerifier;
  final String codeChallenge;
  final bool freshAuthentication;
  final OAuthCallbackValidator validator;
  final OAuthCancellation cancellation = OAuthCancellation();
  final Completer<DecentOAuthSession> completer =
      Completer<DecentOAuthSession>();

  Timer? timeoutTimer;
  final Completer<void> released = Completer<void>();
  bool closeStarted = false;
  Future<void> closeFuture = Future<void>.value();
}

class _CallbackValidator implements OAuthCallbackValidator {
  const _CallbackValidator({
    required this.redirectUri,
    required this.expectedState,
  });

  final Uri redirectUri;
  @override
  final String expectedState;

  @override
  OAuthCallbackValidation validate(Uri callback) {
    if (callback.hasFragment) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.fragmentPresent);
    }
    if (callback.scheme.toLowerCase() != redirectUri.scheme.toLowerCase()) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongScheme);
    }
    if (redirectUri.scheme == 'http') {
      if (callback.host.toLowerCase() != redirectUri.host.toLowerCase() ||
          callback.userInfo.isNotEmpty) {
        return const OAuthCallbackIgnored(
          OAuthCallbackRejection.wrongAuthority,
        );
      }
      if (callback.port != redirectUri.port) {
        return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongPort);
      }
    } else if (callback.hasAuthority ||
        callback.host.isNotEmpty ||
        callback.userInfo.isNotEmpty) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongAuthority);
    }
    if (callback.path != redirectUri.path) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.wrongPath);
    }
    final parsed = _parseQuery(callback.query);
    final params = parsed.params;
    if (params == null) {
      return OAuthCallbackIgnored(parsed.error!);
    }
    final state = params['state'];
    if (state == null || state.isEmpty) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.missingState);
    }
    if (state != expectedState) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.stateMismatch);
    }
    final error = params['error'];
    if (error != null && error.isNotEmpty) {
      if (params['code'] != null) {
        return const OAuthCallbackIgnored(
          OAuthCallbackRejection.conflictingResponse,
        );
      }
      return OAuthCallbackFailed(
        error == 'access_denied'
            ? OAuthCallbackFailure.accessDenied
            : OAuthCallbackFailure.authorizationError,
      );
    }
    final code = params['code'];
    if (code == null || code.isEmpty) {
      return const OAuthCallbackIgnored(OAuthCallbackRejection.missingCode);
    }
    return OAuthCallbackAccepted(code: code, state: state);
  }
}

class _ParsedQuery {
  const _ParsedQuery.values(this.params) : error = null;

  const _ParsedQuery.invalid(this.error) : params = null;

  final Map<String, String>? params;
  final OAuthCallbackRejection? error;
}

_ParsedQuery _parseQuery(String query) {
  final params = <String, String>{};
  if (query.isEmpty) return _ParsedQuery.values(params);
  for (final part in query.split('&')) {
    if (part.isEmpty) {
      return const _ParsedQuery.invalid(OAuthCallbackRejection.malformed);
    }
    final separator = part.indexOf('=');
    if (separator <= 0) {
      return const _ParsedQuery.invalid(OAuthCallbackRejection.malformed);
    }
    final String key;
    final String value;
    try {
      key = Uri.decodeQueryComponent(part.substring(0, separator));
      value = Uri.decodeQueryComponent(part.substring(separator + 1));
    } on ArgumentError {
      return const _ParsedQuery.invalid(OAuthCallbackRejection.malformed);
    }
    if (key.isEmpty) {
      return const _ParsedQuery.invalid(OAuthCallbackRejection.malformed);
    }
    if (params.containsKey(key)) {
      return const _ParsedQuery.invalid(
        OAuthCallbackRejection.duplicateParameter,
      );
    }
    params[key] = value;
  }
  return _ParsedQuery.values(params);
}
