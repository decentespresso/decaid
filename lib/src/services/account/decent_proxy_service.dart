import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart'
    show DecentOAuthErrorKind, DecentOAuthException;
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart'
    show DecentOAuthSessionErrorKind, DecentOAuthSessionException;
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';

typedef RequireAccountConsent = Future<bool> Function(String callerId);

class DecentAccountNotLinkedException implements Exception {
  @override
  String toString() => 'DecentAccountNotLinkedException: no account linked';
}

class DecentAccountAuthInvalidException implements Exception {
  @override
  String toString() =>
      'DecentAccountAuthInvalidException: stored credentials are known-invalid';
}

class DecentProxyForbiddenPathException implements Exception {
  final String path;
  DecentProxyForbiddenPathException(this.path);
  @override
  String toString() =>
      'DecentProxyForbiddenPathException: path not allowed: $path';
}

class DecentProxyConsentDeniedException implements Exception {
  static const code = 'account_consent_denied';

  @override
  String toString() => 'DecentProxyConsentDeniedException';
}

class DecentProxyResponse {
  final int statusCode;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  DecentProxyResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
  });

  String get body => utf8.decode(bodyBytes);
}

/// One account-proxy request whose path, query and body were already validated.
class _OutboundRequest {
  _OutboundRequest({
    required this.method,
    required this.uri,
    required this.bodyBytes,
    required this.hasBody,
    required this.contentType,
    required this.contentEncoding,
  });

  final String method;
  final Uri uri;
  final List<int> bodyBytes;
  final bool hasBody;
  final String? contentType;
  final String? contentEncoding;

  http.BaseRequest build() {
    final request = http.Request(method, uri)..followRedirects = false;
    final type = contentType;
    if (type != null) request.headers['content-type'] = type;
    final encoding = contentEncoding;
    if (encoding != null) request.headers['content-encoding'] = encoding;
    if (hasBody) request.bodyBytes = bodyBytes;
    return request;
  }
}

class _PublicationBox {
  ShotPublicationAuthorization? authorization;

  bool get invalidated => authorization?.invalidated ?? false;
  bool get dispatched => authorization?.dispatched ?? false;
  bool get preDispatchInvalidated => invalidated && !dispatched;

  bool stillValid() => authorization?.checkBeforeDispatch() ?? true;
  void markDispatched() => authorization?.markDispatched();
  void invalidate() => authorization?.invalidate();
}

class DecentProxyService {
  final http.Client _httpClient;
  final CredentialStore? _store;
  final DecentAccountService? _accountService;
  final RequireAccountConsent _requireConsent;
  final String baseUrl;
  final void Function()? onAuthFailure;
  final Future<bool> Function()? isAuthKnownInvalid;
  final int Function()? authenticationGeneration;

  final Set<String> allowedPrefixes;

  final Logger _log = Logger('DecentProxy');

  static const Set<String> _supportedMethods = {'GET', 'POST', 'PUT'};

  /// Session-management routes are never proxied: they authenticate or revoke
  /// credentials, which belongs to the account service alone.
  static const Set<String> _blockedPaths = {
    'support/api/logout',
    'support/api/login',
    'support/api/login_test',
  };

  static const List<String> _blockedPathPrefixes = [
    'support/api/logout/',
    'support/api/login/',
    'support/oauth2/',
    'support/api/oauth2/',
  ];

  static final Uri _approvedOrigin = Uri.parse('https://decentespresso.com');

  static const _strippedResponseHeaders = {
    'set-cookie',
    'www-authenticate',
    'authorization',
    'connection',
    'transfer-encoding',
    'keep-alive',
    'proxy-authenticate',
    'content-length',
    'content-encoding',
    'location',
  };

  /// [accountService] is the production path: every request is authenticated by
  /// the account service, which uses Bearer for an OAuth session and Basic for
  /// a legacy credential. [credentialStore] is the explicit legacy/injected
  /// path kept for callers that own the credential directly.
  DecentProxyService({
    required this._httpClient,
    CredentialStore? credentialStore,
    DecentAccountService? accountService,
    required this._requireConsent,
    String baseUrl = 'https://decentespresso.com',
    this.allowedPrefixes = const {'support/api/'},
    this.onAuthFailure,
    this.isAuthKnownInvalid,
    this.authenticationGeneration,
  }) : _store = credentialStore,
       _accountService = accountService,
       baseUrl = _checkedBaseUrl(baseUrl),
       assert(
         (credentialStore == null) != (accountService == null),
         'exactly one of credentialStore or accountService authenticates the '
         'proxy',
       );

  Future<DecentProxyResponse> proxy({
    required String callerId,
    required String method,
    required String path,
    Map<String, String>? query,
    String? rawQuery,
    List<int>? bodyBytes,
    String? body,
    String? contentType,
    bool gzipBody = false,
  }) async {
    final normalizedMethod = method.toUpperCase();
    if (!_supportedMethods.contains(normalizedMethod)) {
      throw UnsupportedError('Unsupported proxy method: $method');
    }

    final normalizedPath = _canonicalProxyPath(path);
    if (!_isAllowed(normalizedPath) || _isBlockedPath(normalizedPath)) {
      _log.warning(
        'caller=$callerId $normalizedMethod /$normalizedPath -> forbidden path',
      );
      throw DecentProxyForbiddenPathException(normalizedPath);
    }

    final outbound = _outbound(
      method: normalizedMethod,
      normalizedPath: normalizedPath,
      rawQuery: rawQuery,
      query: query,
      bodyBytes: bodyBytes,
      body: body,
      contentType: contentType,
      gzipBody: gzipBody,
    );
    if (!_isFinalUriAllowed(outbound.uri)) {
      _log.warning(
        'caller=$callerId $normalizedMethod ${outbound.uri.path} -> forbidden final path',
      );
      throw DecentProxyForbiddenPathException(normalizedPath);
    }

    final response = await _send(
      callerId: callerId,
      outbound: outbound,
      authorize: () => _requireConsent(callerId),
    );

    _log.info(
      'caller=$callerId $normalizedMethod /$normalizedPath -> ${response.statusCode}',
    );

    return DecentProxyResponse(
      statusCode: response.statusCode,
      headers: _relayHeaders(response.headers),
      bodyBytes: response.bodyBytes,
    );
  }

  static final RegExp _shotShareSerial = RegExp(r'^[A-Za-z0-9-]{1,64}$');
  static final RegExp _shotShareId = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');

  Future<DecentProxyResponse> publishShot({
    required String callerId,
    required String serial,
    required String shotId,
    required Future<ShotPublicationAuthorization> Function() authorize,
  }) async {
    if (!_shotShareSerial.hasMatch(serial) || serial.startsWith('-')) {
      throw ArgumentError.value(serial, 'serial');
    }
    if (!_shotShareId.hasMatch(shotId) || shotId.contains('..')) {
      throw ArgumentError.value(shotId, 'shotId');
    }
    final outbound = _OutboundRequest(
      method: 'POST',
      uri: _buildUri(
        'support/api/shot_share',
        queryParameters: {'action': 'share', 'sn': serial, 'id': shotId},
      ),
      bodyBytes: const [],
      hasBody: false,
      contentType: null,
      contentEncoding: null,
    );
    final publication = _PublicationBox();
    final DecentProxyResponse response;
    try {
      response = await _send(
        callerId: callerId,
        outbound: outbound,
        authorize: () async {
          final minted = await authorize();
          if (publication.authorization != null ||
              minted.skinKey != callerId ||
              minted.serial != serial ||
              minted.shotId != shotId) {
            throw ShotPublicationChangedException();
          }
          minted.claim();
          publication.authorization = minted;
          return true;
        },
        publication: publication,
      );
    } on ShotPublicationException {
      rethrow;
    } on Object {
      if (publication.preDispatchInvalidated) {
        throw ShotPublicationChangedException();
      }
      rethrow;
    }
    if (publication.preDispatchInvalidated) {
      throw ShotPublicationChangedException();
    }
    _log.info(
      'caller=$callerId POST /support/api/shot_share action=share '
      '-> ${response.statusCode}',
    );
    return DecentProxyResponse(
      statusCode: response.statusCode,
      headers: _relayHeaders(response.headers),
      bodyBytes: response.bodyBytes,
    );
  }

  Future<DecentProxyResponse> _send({
    required String callerId,
    required _OutboundRequest outbound,
    required Future<bool> Function() authorize,
    _PublicationBox? publication,
  }) {
    final account = _accountService;
    return account != null
        ? _sendThroughAccount(
            account: account,
            callerId: callerId,
            outbound: outbound,
            authorize: authorize,
            publication: publication,
          )
        : _sendWithStoredCredential(
            callerId: callerId,
            outbound: outbound,
            authorize: authorize,
            publication: publication,
          );
  }

  Future<DecentProxyResponse> proxyGet({
    required String callerId,
    required String path,
    Map<String, String>? query,
    String? rawQuery,
  }) {
    return proxy(
      callerId: callerId,
      method: 'GET',
      path: path,
      query: query,
      rawQuery: rawQuery,
    );
  }

  Future<DecentProxyResponse> proxyPost({
    required String callerId,
    required String path,
    Map<String, String>? query,
    String? rawQuery,
    List<int>? bodyBytes,
    String? body,
    String? contentType,
    bool gzipBody = false,
  }) {
    return proxy(
      callerId: callerId,
      method: 'POST',
      path: path,
      query: query,
      rawQuery: rawQuery,
      bodyBytes: bodyBytes,
      body: body,
      contentType: contentType,
      gzipBody: gzipBody,
    );
  }

  Future<DecentProxyResponse> proxyPut({
    required String callerId,
    required String path,
    Map<String, String>? query,
    String? rawQuery,
    List<int>? bodyBytes,
    String? body,
    String? contentType,
    bool gzipBody = false,
  }) {
    return proxy(
      callerId: callerId,
      method: 'PUT',
      path: path,
      query: query,
      rawQuery: rawQuery,
      bodyBytes: bodyBytes,
      body: body,
      contentType: contentType,
      gzipBody: gzipBody,
    );
  }

  /// Authenticates one request through the account service.
  ///
  /// The local checks keep their order and outcome: not linked, then known
  /// invalid, then consent. The account generation captured before consent
  /// fences a sign-out or account switch that lands while the consent prompt is
  /// outstanding, and no request is ever replayed.
  Future<DecentProxyResponse> _sendThroughAccount({
    required DecentAccountService account,
    required String callerId,
    required _OutboundRequest outbound,
    required Future<bool> Function() authorize,
    _PublicationBox? publication,
  }) async {
    final generation = account.authenticationGeneration;
    if (!await account.hasLinkedAccount()) {
      _log.warning(
        'caller=$callerId ${outbound.method} /${outbound.uri.path} -> blocked, no account linked',
      );
      throw DecentAccountNotLinkedException();
    }
    if (await account.isAuthKnownInvalid()) {
      _log.warning(
        'caller=$callerId ${outbound.method} /${outbound.uri.path} -> blocked, credentials known-invalid',
      );
      throw DecentAccountAuthInvalidException();
    }
    if (!await authorize()) {
      _log.warning('caller=$callerId -> account consent denied');
      throw DecentProxyConsentDeniedException();
    }
    if (generation != account.authenticationGeneration) {
      if (publication != null) {
        publication.invalidate();
        throw ShotPublicationChangedException();
      }
      if (!await account.hasLinkedAccount()) {
        throw DecentAccountNotLinkedException();
      }
      throw DecentAccountAuthInvalidException();
    }

    final http.Response response;
    try {
      response = await account.sendAccountRequest(
        outbound.build,
        stillAllowed: () {
          final allowed = publication?.stillValid() ?? true;
          return generation == account.authenticationGeneration && allowed;
        },
        beforeDispatch: publication?.markDispatched,
      );
    } on DecentOAuthException catch (error) {
      if (publication != null &&
          publication.dispatched &&
          error.kind == DecentOAuthErrorKind.transportAmbiguous) {
        throw ShotPublicationOutcomeUnknownException();
      }
      rethrow;
    } on DecentOAuthSessionException catch (error) {
      if (publication != null) {
        if (!publication.dispatched) {
          publication.stillValid();
          if (publication.preDispatchInvalidated ||
              error.kind == DecentOAuthSessionErrorKind.superseded) {
            throw ShotPublicationChangedException();
          }
        } else if (error.kind == DecentOAuthSessionErrorKind.superseded) {
          throw ShotPublicationOutcomeUnknownException();
        }
      }
      throw _mappedSessionError(error);
    } on Object {
      if (publication != null && !publication.dispatched) {
        publication.stillValid();
        if (publication.preDispatchInvalidated) {
          throw ShotPublicationChangedException();
        }
      }
      rethrow;
    }
    if (publication != null && publication.preDispatchInvalidated) {
      throw ShotPublicationChangedException();
    }
    return _relayed(response);
  }

  Object _mappedSessionError(DecentOAuthSessionException error) {
    switch (error.kind) {
      case DecentOAuthSessionErrorKind.notSignedIn:
        return DecentAccountNotLinkedException();
      case DecentOAuthSessionErrorKind.reauthenticationRequired:
        return DecentAccountAuthInvalidException();
      case DecentOAuthSessionErrorKind.renewalUnavailable:
      case DecentOAuthSessionErrorKind.storageFailure:
      case DecentOAuthSessionErrorKind.superseded:
        return StateError(
          'the account session is not usable for this request '
          '(${error.kind.name})',
        );
    }
  }

  /// Legacy/injected path: the proxy owns the email/password credential.
  Future<DecentProxyResponse> _sendWithStoredCredential({
    required String callerId,
    required _OutboundRequest outbound,
    required Future<bool> Function() authorize,
    _PublicationBox? publication,
  }) async {
    if (await _credentials() == null) {
      throw DecentAccountNotLinkedException();
    }

    if (await isAuthKnownInvalid?.call() ?? false) {
      _log.warning(
        'caller=$callerId ${outbound.method} /${outbound.uri.path} -> blocked, credentials known-invalid',
      );
      throw DecentAccountAuthInvalidException();
    }

    if (!await authorize()) {
      _log.warning('caller=$callerId -> account consent denied');
      throw DecentProxyConsentDeniedException();
    }

    final generation = authenticationGeneration?.call();
    final credentials = await _credentials();
    if (generation != authenticationGeneration?.call()) {
      if (publication != null) {
        publication.invalidate();
        throw ShotPublicationChangedException();
      }
      throw StateError('Decent account changed while reading credentials');
    }
    if (credentials == null) throw DecentAccountNotLinkedException();
    if (await isAuthKnownInvalid?.call() ?? false) {
      throw DecentAccountAuthInvalidException();
    }
    if (generation != authenticationGeneration?.call()) {
      if (publication != null) {
        publication.invalidate();
        throw ShotPublicationChangedException();
      }
      throw StateError('Decent account changed while checking authentication');
    }

    final basic = base64Encode(
      utf8.encode('${credentials.email}:${credentials.password}'),
    );
    final request = outbound.build()..headers['authorization'] = 'Basic $basic';
    if (publication != null && !publication.stillValid()) {
      throw ShotPublicationChangedException();
    }
    publication?.markDispatched();

    final streamed = await _httpClient.send(request);
    final response = await http.Response.fromStream(streamed);

    if (response.statusCode == 401 &&
        onAuthFailure != null &&
        generation == authenticationGeneration?.call()) {
      try {
        final currentCredentials = await _credentials();
        if (currentCredentials == credentials &&
            generation == authenticationGeneration?.call()) {
          onAuthFailure?.call();
        }
      } catch (error, stackTrace) {
        _log.warning(
          'Could not revalidate account after proxy HTTP 401',
          error,
          stackTrace,
        );
      }
    }

    return _relayed(response);
  }

  DecentProxyResponse _relayed(http.Response response) => DecentProxyResponse(
    statusCode: response.statusCode,
    headers: response.headers,
    bodyBytes: response.bodyBytes,
  );

  Future<({String email, String password})?> _credentials() async {
    final store = _store;
    if (store == null) return null;
    final email = await store.read(key: 'email');
    final password = await store.read(key: 'password');
    if (email == null || password == null) return null;
    return (email: email.trim(), password: password.trim());
  }

  _OutboundRequest _outbound({
    required String method,
    required String normalizedPath,
    String? rawQuery,
    Map<String, String>? query,
    List<int>? bodyBytes,
    String? body,
    String? contentType,
    required bool gzipBody,
  }) {
    final uri = _buildUri(
      normalizedPath,
      rawQuery: rawQuery,
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
    final plainBytes =
        bodyBytes ?? (body == null ? const <int>[] : utf8.encode(body));
    var outgoingBytes = plainBytes;
    String? contentEncoding;
    if (gzipBody && plainBytes.length >= 1024) {
      final compressed = gzip.encode(plainBytes);
      if (compressed.length < plainBytes.length) {
        outgoingBytes = compressed;
        contentEncoding = 'gzip';
      }
    }
    return _OutboundRequest(
      method: method,
      uri: uri,
      bodyBytes: outgoingBytes,
      hasBody: bodyBytes != null || body != null || contentEncoding != null,
      contentType: (contentType == null || contentType.isEmpty)
          ? null
          : contentType,
      contentEncoding: contentEncoding,
    );
  }

  String _canonicalProxyPath(String path) {
    var p = path.trim();
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    final rawSegments = p.split('/');
    final segments = <String>[];
    for (final rawSegment in rawSegments) {
      if (rawSegment.isEmpty) {
        throw DecentProxyForbiddenPathException(p);
      }
      final String segment;
      try {
        segment = _decodePathSegment(rawSegment);
      } catch (_) {
        throw DecentProxyForbiddenPathException(p);
      }
      if (segment == '.' ||
          segment == '..' ||
          segment.contains('/') ||
          segment.contains(r'\')) {
        throw DecentProxyForbiddenPathException(p);
      }
      segments.add(segment);
    }
    return segments.join('/');
  }

  String _decodePathSegment(String rawSegment) {
    var segment = rawSegment;
    for (var i = 0; i < 3; i++) {
      final decoded = Uri.decodeComponent(segment);
      if (decoded == segment) {
        return decoded;
      }
      segment = decoded;
    }
    return segment;
  }

  Uri _buildUri(
    String normalizedPath, {
    String? rawQuery,
    Map<String, String>? queryParameters,
  }) {
    final base = Uri.parse(baseUrl);
    final baseSegments = base.pathSegments.where((s) => s.isNotEmpty);
    final query = rawQuery == null || rawQuery.isEmpty ? null : rawQuery;
    return base.replace(
      pathSegments: [...baseSegments, ...normalizedPath.split('/')],
      query: query,
      queryParameters: query == null ? queryParameters : null,
    );
  }

  bool _isAllowed(String normalizedPath) {
    return allowedPrefixes.any((prefix) => normalizedPath.startsWith(prefix));
  }

  bool _isBlockedPath(String normalizedPath) =>
      _blockedPaths.contains(normalizedPath) ||
      _blockedPathPrefixes.any(normalizedPath.startsWith);

  bool _isFinalUriAllowed(Uri uri) {
    final base = Uri.parse(baseUrl);
    final basePath = base.path.endsWith('/') ? base.path : '${base.path}/';
    return allowedPrefixes.any(
      (prefix) => uri.path.startsWith('$basePath$prefix'),
    );
  }

  Map<String, String> _relayHeaders(Map<String, String> upstream) {
    final out = <String, String>{};
    upstream.forEach((key, value) {
      if (!_strippedResponseHeaders.contains(key.toLowerCase())) {
        out[key] = value;
      }
    });
    return out;
  }

  /// A fixture origin is legitimate for synthetic local tests and development
  /// builds; a release build may only reach the approved HTTPS origin.
  static String _checkedBaseUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError.value(value, 'baseUrl', 'must be a plain origin');
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw ArgumentError.value(value, 'baseUrl', 'must be http or https');
    }
    if (kReleaseMode &&
        (uri.scheme != _approvedOrigin.scheme ||
            uri.host.toLowerCase() != _approvedOrigin.host ||
            uri.port != _approvedOrigin.port ||
            (uri.path.isNotEmpty && uri.path != '/'))) {
      throw ArgumentError.value(
        value,
        'baseUrl',
        'a release build may only use the approved account origin',
      );
    }
    return value;
  }
}
