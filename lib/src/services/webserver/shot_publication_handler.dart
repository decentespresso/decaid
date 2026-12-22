import 'dart:convert';

import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/services/webserver/bounded_request_body.dart';
import 'package:reaprime/src/services/webserver/proxy_auth_middleware.dart';
import 'package:shelf_plus/shelf_plus.dart';

const shotPublicationRoute = '/api/v1/account/shots/share';

class ShotPublicationHandler {
  final ShotPublicationService _service;

  ShotPublicationHandler({required this._service});

  void addRoutes(RouterPlus app) {
    app.post(shotPublicationRoute, _handle);
  }

  Future<Response> _handle(Request request) async {
    final authenticated = request.context[_shotPublicationCallerKey];
    if (authenticated is! ({String token, ProxyCaller caller})) {
      return _reply(401, 'unauthorized', 'Missing or invalid bearer token');
    }
    final (:token, :caller) = authenticated;
    final String raw;
    try {
      raw = await readBoundedRequestBodyString(
        request,
        maxBytes: 1024,
        timeout: smallRequestBodyTimeout,
      );
    } on FormatException {
      return _invalidBody();
    }
    final body = _parse(raw);
    if (body == null) {
      return _invalidBody();
    }

    final result = await _service.publishFromHttp(
      token: token,
      callerId: caller.id,
      serial: body.serial,
      shotId: body.shotId,
    );
    return _json(result.statusCode, result.body);
  }

  static ({String serial, String shotId})? _parse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded.length != 2) return null;
      final serial = decoded['serial'];
      final shotId = decoded['shotId'];
      if (serial is! String || shotId is! String) return null;
      return (serial: serial, shotId: shotId);
    } on FormatException {
      return null;
    }
  }

  static Response _invalidBody() => _reply(
    400,
    'invalid_request',
    'Body must be {"serial": string, "shotId": string}',
  );

  static Response _reply(int status, String code, String error) =>
      _json(status, {'error': error, 'code': code});

  static Response _json(int status, Map<String, Object?> body) => Response(
    status,
    body: jsonEncode(body),
    headers: const {
      'content-type': 'application/json',
      'cache-control': 'no-store',
    },
  );
}

const _shotPublicationCallerKey = 'decaid.shotPublicationCaller';

Middleware shotPublicationAuthMiddleware(ProxyTokenService tokens) =>
    (Handler inner) => (Request request) {
      if (request.requestedUri.path != shotPublicationRoute ||
          request.method == 'OPTIONS') {
        return inner(request);
      }
      final token = bearerTokenOf(request);
      final caller = token == null ? null : tokens.validate(token);
      if (token == null || caller == null) {
        return ShotPublicationHandler._reply(
          401,
          'unauthorized',
          'Missing or invalid bearer token',
        );
      }
      return inner(
        request.change(
          context: {_shotPublicationCallerKey: (token: token, caller: caller)},
        ),
      );
    };
