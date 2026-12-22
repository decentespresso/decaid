import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';

final RegExp _publicShotUrl = RegExp(
  r'^https://decentespresso\.com/shot/[A-Za-z0-9][A-Za-z0-9-]{0,63}/'
  r'(?!\.{1,2}$)(?!.*\.\.)[A-Za-z0-9_.:-]{1,128}$',
);

const _unfinishedMessage =
    'The request to decentespresso.com did not complete; the shot may already '
    'be public';
const _unusableLinkMessage =
    'decentespresso.com accepted the request but did not return a usable public '
    'link; the shot may already be public';

@immutable
class ShotPublicationResult {
  final int statusCode;
  final Map<String, Object?> body;

  const ShotPublicationResult(this.statusCode, this.body);

  Map<String, Object?> toBridgeReply() => {'status': statusCode, 'body': body};
}

/// Host callback used by the embedded skin WebView. Only the native bridge
/// creates the [ShotPublicationHostSession] that names the live main frame.
abstract interface class SkinPublicationHostEndpoint {
  Future<ShotPublicationResult> publishFromHost({
    required ShotPublicationHostSession session,
    required String serial,
    required String shotId,
  });

  /// Synchronous snapshot of the served view when a main-frame navigation
  /// starts. It performs no asynchronous host setup so the caller can compare
  /// it after a commit awaits.
  ShotPublicationHostView? servedDocumentView({required int port});

  /// Prepares durable host state and captures the served view for a trusted
  /// embedded document.
  Future<ShotPublicationHostView?> bindHostDocument({required int port});
}

/// The single fixed shot-publication execution path shared by the HTTP route
/// and the embedded host bridge.
class ShotPublicationService implements SkinPublicationHostEndpoint {
  final ShotPublicationAuthorizer _authorizer;
  final DecentProxyService _proxy;
  final Future<void> Function()? _beforeHostAuthorization;
  final Logger _log = Logger('ShotPublicationService');

  ShotPublicationService({
    required this._authorizer,
    required this._proxy,
    this._beforeHostAuthorization,
  });

  /// HTTP is confirmation-only. No request header or page value is treated as
  /// host authority, and a persistent grant is never consulted.
  Future<ShotPublicationResult> publishFromHttp({
    required String token,
    required String callerId,
    required String serial,
    required String shotId,
  }) => _publish(
    callerId: callerId,
    serial: serial,
    shotId: shotId,
    authorize: () => _authorizer.authorizeFromHttp(
      token: token,
      callerId: callerId,
      serial: serial,
      shotId: shotId,
    ),
  );

  @override
  ShotPublicationHostView? servedDocumentView({required int port}) =>
      _authorizer.captureHostView(port);

  @override
  Future<ShotPublicationHostView?> bindHostDocument({required int port}) async {
    try {
      await _beforeHostAuthorization?.call();
    } catch (error, stackTrace) {
      _log.warning('Could not prepare publication identity', error, stackTrace);
    }
    return _authorizer.captureHostView(port);
  }

  @override
  Future<ShotPublicationResult> publishFromHost({
    required ShotPublicationHostSession session,
    required String serial,
    required String shotId,
  }) async {
    final ShotPublicationHostView view;
    try {
      await _beforeHostAuthorization?.call();
      view = _authorizer.observeHostView(session);
    } on ShotPublicationException catch (e) {
      return _refusal(e);
    } on Object catch (error, stackTrace) {
      _log.warning('Publication host setup failed', error, stackTrace);
      return _error(500, 'error', 'Shot publication failed');
    }
    return _publish(
      callerId: view.skinKey,
      serial: serial,
      shotId: shotId,
      authorize: () => _authorizer.authorizeFromHost(
        session: session,
        serial: serial,
        shotId: shotId,
      ),
    );
  }

  Future<ShotPublicationResult> _publish({
    required String callerId,
    required String serial,
    required String shotId,
    required Future<ShotPublicationAuthorization> Function() authorize,
  }) async {
    try {
      final response = await _proxy.publishShot(
        callerId: callerId,
        serial: serial,
        shotId: shotId,
        authorize: authorize,
      );
      return _published(response);
    } on ArgumentError {
      return _error(400, 'invalid_request', 'Invalid serial or shot id');
    } on ShotPublicationOutcomeUnknownException {
      return _outcomeUnknown(_unfinishedMessage);
    } on ShotPublicationException catch (e) {
      return _refusal(e);
    } on DecentAccountNotLinkedException {
      return _error(412, 'account_not_linked', 'Decent account not linked');
    } on DecentAccountAuthInvalidException {
      return _error(
        412,
        'account_auth_invalid',
        'Decent account credentials are invalid',
      );
    } on Object catch (e, st) {
      if (e is SocketException ||
          e is http.ClientException ||
          e is TimeoutException ||
          e is HandshakeException) {
        _log.warning('Shot publication outcome unknown', e, st);
        return _outcomeUnknown(_unfinishedMessage);
      }
      _log.warning('Shot publication failed', e, st);
      return _error(500, 'error', 'Shot publication failed');
    }
  }

  ShotPublicationResult _published(DecentProxyResponse response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      final url = _publicUrlFrom(response);
      if (url == null) {
        _log.warning(
          'Shot publication response $status had no usable public link',
        );
        return _outcomeUnknown(_unusableLinkMessage);
      }
      return ShotPublicationResult(200, {'shared': true, 'url': url});
    }
    if (status == 404) {
      return _error(404, 'shot_not_found', 'No such uploaded shot');
    }
    if (status == 401) {
      return _error(
        412,
        'account_auth_invalid',
        'Decent account credentials are invalid',
      );
    }
    return ShotPublicationResult(502, {
      'error': 'decentespresso.com refused the request',
      'code': 'upstream_error',
      'upstreamStatus': status,
    });
  }

  ShotPublicationResult _refusal(ShotPublicationException e) => switch (e) {
    ShotPublicationNotPermittedException() => _error(
      403,
      e.code,
      'This caller cannot publish shots',
    ),
    ShotPublicationDeniedException() => _error(
      403,
      e.code,
      'Publication was not approved',
    ),
    ShotPublicationBusyException() => _error(
      429,
      e.code,
      'Another publication is awaiting confirmation; try again later',
    ),
    ShotPublicationUnavailableException() => _error(
      503,
      e.code,
      'Publication needs confirmation on the Decaid device',
    ),
    ShotPublicationChangedException() => _error(
      409,
      e.code,
      'The account or skin session changed; request again',
    ),
    ShotPublicationOutcomeUnknownException() => _outcomeUnknown(
      _unfinishedMessage,
    ),
  };

  static String? _publicUrlFrom(DecentProxyResponse response) {
    final String text;
    try {
      text = utf8.decode(response.bodyBytes);
    } on FormatException {
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map) {
      final url = decoded['url'];
      return url is String && _publicShotUrl.hasMatch(url) ? url : null;
    }
    final trimmed = text.trim();
    return _publicShotUrl.hasMatch(trimmed) ? trimmed : null;
  }

  static ShotPublicationResult _outcomeUnknown(String error) =>
      _error(502, 'outcome_unknown', error);

  static ShotPublicationResult _error(int status, String code, String error) =>
      ShotPublicationResult(status, {'error': error, 'code': code});
}
