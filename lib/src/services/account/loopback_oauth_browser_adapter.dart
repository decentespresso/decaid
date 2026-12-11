import 'dart:async';
import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

import 'decent_oauth_client.dart';

typedef OAuthBrowserLauncher = Future<bool> Function(Uri authorizationUri);

Future<bool> launchInExternalBrowser(Uri authorizationUri) =>
    launchUrl(authorizationUri, mode: LaunchMode.externalApplication);

class LoopbackOAuthBrowserAdapter
    implements OAuthBrowserAdapter, OAuthWebsiteSignOutLauncher {
  LoopbackOAuthBrowserAdapter({
    required Uri redirectUri,
    OAuthBrowserLauncher? launcher,
  }) : _redirectUri = _checkedRedirectUri(redirectUri),
       _launcher = launcher ?? launchInExternalBrowser;

  static const String _successPage =
      '<!DOCTYPE html><html><head><meta charset="utf-8">'
      '<title>Decaid</title></head><body>'
      '<p>Sign-in complete. You can close this window and return to '
      'Decaid.</p></body></html>';
  static const String _failurePage =
      '<!DOCTYPE html><html><head><meta charset="utf-8">'
      '<title>Decaid</title></head><body>'
      '<p>Sign-in was not completed. You can close this window and try '
      'again in Decaid.</p></body></html>';
  static const String _ignoredPage =
      '<!DOCTYPE html><html><head><meta charset="utf-8">'
      '<title>Decaid</title></head><body>'
      '<p>This request is not part of a Decaid sign-in.</p>'
      '</body></html>';

  final Uri _redirectUri;
  final OAuthBrowserLauncher _launcher;

  _LoopbackAttempt? _attempt;

  String get _registeredAuthority =>
      '${_redirectUri.host}:${_redirectUri.port}';

  @override
  Future<Uri?> awaitCallback({
    required Uri authorizationUri,
    required OAuthCallbackValidator validator,
    required OAuthCancellation cancellation,
  }) async {
    final attempt = _attempt = _LoopbackAttempt(validator);
    try {
      if (attempt.closed || cancellation.isCancelled) return null;
      final server = await _bind();
      if (attempt.closed || cancellation.isCancelled) {
        await _closeServer(server);
        return null;
      }
      attempt.server = server;
      server.listen(
        (request) => unawaited(_handle(attempt, request)),
        onError: (Object _) {},
      );
      unawaited(
        cancellation.whenCancelled.then((_) {
          if (!attempt.callback.isCompleted) attempt.callback.complete(null);
        }),
      );
      if (!await _openBrowser(authorizationUri)) {
        throw const DecentOAuthException(
          DecentOAuthErrorKind.browserUnavailable,
          'No system browser accepted the sign-in request.',
        );
      }
      return await attempt.callback.future;
    } finally {
      await _close(attempt);
    }
  }

  @override
  Future<void> close() async {
    final attempt = _attempt;
    if (attempt == null) return;
    await _close(attempt);
  }

  @override
  Future<bool> openSignOutPage(Uri uri) => _openBrowser(uri);

  Future<HttpServer> _bind() async {
    try {
      return await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        _redirectUri.port,
        shared: false,
      );
    } on SocketException {
      throw DecentOAuthException(
        DecentOAuthErrorKind.portUnavailable,
        'Sign-in cannot start because port ${_redirectUri.port} is already in '
        'use. Close the other Decaid window or sign-in attempt and try again.',
      );
    }
  }

  Future<bool> _openBrowser(Uri authorizationUri) async {
    try {
      return await _launcher(authorizationUri);
    } catch (_) {
      return false;
    }
  }

  Future<void> _handle(_LoopbackAttempt attempt, HttpRequest request) async {
    try {
      if (attempt.closed) return;
      if (request.connectionInfo?.remoteAddress.address !=
          InternetAddress.loopbackIPv4.address) {
        await _respond(request, _ignoredPage, HttpStatus.forbidden);
        return;
      }
      if (request.method != 'GET') {
        await _respond(request, _ignoredPage, HttpStatus.methodNotAllowed);
        return;
      }
      final authority = request.headers.value(HttpHeaders.hostHeader);
      if (authority == null ||
          authority.toLowerCase() != _registeredAuthority.toLowerCase()) {
        await _respond(request, _ignoredPage, HttpStatus.badRequest);
        return;
      }
      if (request.uri.path != _redirectUri.path) {
        await _respond(request, _ignoredPage, HttpStatus.notFound);
        return;
      }
      final callback = Uri(
        scheme: _redirectUri.scheme,
        host: _redirectUri.host,
        port: _redirectUri.port,
        path: request.uri.path,
        query: request.uri.hasQuery ? request.uri.query : null,
      );
      switch (attempt.validator.validate(callback)) {
        case OAuthCallbackFailed():
          await _respond(request, _failurePage, HttpStatus.ok);
        case OAuthCallbackAccepted():
          await _respond(request, _successPage, HttpStatus.ok);
        case OAuthCallbackIgnored():
          await _respond(request, _ignoredPage, HttpStatus.notFound);
          return;
      }
      if (!attempt.callback.isCompleted && !attempt.closed) {
        attempt.callback.complete(callback);
      }
    } catch (_) {
      return;
    }
  }

  Future<void> _respond(HttpRequest request, String page, int status) async {
    try {
      final response = request.response;
      response.statusCode = status;
      response.headers.contentType = ContentType(
        'text',
        'html',
        charset: 'utf-8',
      );
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.set('referrer-policy', 'no-referrer');
      response.headers.set('x-content-type-options', 'nosniff');
      response.headers.set('content-security-policy', "default-src 'none'");
      response.write(page);
      await response.close();
    } catch (_) {
      return;
    }
  }

  Future<void> _close(_LoopbackAttempt attempt) {
    final closing = attempt.closing;
    if (closing != null) return closing;
    attempt.closed = true;
    if (!attempt.callback.isCompleted) attempt.callback.complete(null);
    final server = attempt.server;
    attempt.server = null;
    return attempt.closing = _closeAttempt(attempt, server);
  }

  Future<void> _closeAttempt(
    _LoopbackAttempt attempt,
    HttpServer? server,
  ) async {
    try {
      if (server != null) await _closeServer(server);
    } finally {
      if (identical(_attempt, attempt)) _attempt = null;
    }
  }

  Future<void> _closeServer(HttpServer server) async {
    try {
      await server.close(force: true);
    } catch (_) {
      return;
    }
  }

  static Uri _checkedRedirectUri(Uri uri) {
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.port <= 0) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'must be an http loopback IPv4 address with a registered port',
      );
    }
    if (uri.path.isEmpty || uri.path == '/') {
      throw ArgumentError.value(uri, 'redirectUri', 'must declare a path');
    }
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      throw ArgumentError.value(
        uri,
        'redirectUri',
        'must not carry a query, fragment or user info',
      );
    }
    return uri;
  }
}

class _LoopbackAttempt {
  _LoopbackAttempt(this.validator);

  final OAuthCallbackValidator validator;
  final Completer<Uri?> callback = Completer<Uri?>();
  HttpServer? server;
  Future<void>? closing;
  bool closed = false;
}
