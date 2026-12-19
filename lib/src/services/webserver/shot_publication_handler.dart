import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/webserver/bounded_request_body.dart';
import 'package:reaprime/src/services/webserver/proxy_auth_middleware.dart';
import 'package:shelf_plus/shelf_plus.dart';

const shotPublicationRoute = '/api/v1/account/shots/share';
const skinHostContextHeader = 'x-decent-skin-context';

final RegExp _publicShotUrl = RegExp(
  r'^https://decentespresso\.com/shot/[A-Za-z0-9-]+/[A-Za-z0-9_.:-]+$',
);

class ShotPublicationHandler {
  final DecentProxyService _proxy;
  final ShotPublicationAuthorizer _authorizer;
  final Logger _log = Logger('ShotPublicationHandler');

  ShotPublicationHandler({required this._proxy, required this._authorizer});

  void addRoutes(RouterPlus app) {
    app.post(shotPublicationRoute, _handle);
  }

  Future<Response> _handle(Request request) async {
    final authenticated = request.context[_shotPublicationCallerKey];
    if (authenticated is! ({String token, ProxyCaller caller})) {
      return _reply(401, 'unauthorized', 'Missing or invalid bearer token');
    }
    final (:token, :caller) = authenticated;
    final body = _parse(
      await readBoundedRequestBodyString(
        request,
        maxBytes: 1024,
        timeout: smallRequestBodyTimeout,
      ),
    );
    if (body == null) {
      return _reply(
        400,
        'invalid_request',
        'Body must be {"serial": string, "shotId": string}',
      );
    }

    final DecentProxyResponse response;
    try {
      response = await _proxy.publishShot(
        callerId: caller.id,
        serial: body.serial,
        shotId: body.shotId,
        authorize: () async {
          await _authorizer.authorize(
            token: token,
            hostContext: request.headers[skinHostContextHeader],
            serial: body.serial,
            shotId: body.shotId,
          );
          return true;
        },
      );
    } on ArgumentError {
      return _reply(400, 'invalid_request', 'Invalid serial or shot id');
    } on ShotPublicationException catch (e) {
      return _refusal(e);
    } on DecentAccountNotLinkedException {
      return _reply(412, 'account_not_linked', 'Decent account not linked');
    } on DecentAccountAuthInvalidException {
      return _reply(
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
        return _reply(
          502,
          'outcome_unknown',
          'The request to decentespresso.com did not complete; the shot may '
              'or may not be public',
        );
      }
      _log.warning('Shot publication failed before sending', e, st);
      return _reply(500, 'error', 'Shot publication failed');
    }

    return _published(response);
  }

  Response _published(DecentProxyResponse response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      return _json(200, {'shared': true, 'url': _publicUrlFrom(response)});
    }
    if (status == 404) {
      return _reply(404, 'shot_not_found', 'No such uploaded shot');
    }
    if (status == 401) {
      return _reply(
        412,
        'account_auth_invalid',
        'Decent account credentials are invalid',
      );
    }
    return _json(502, {
      'error': 'decentespresso.com refused the request',
      'code': 'upstream_error',
      'upstreamStatus': status,
    });
  }

  Response _refusal(ShotPublicationException e) => switch (e) {
    ShotPublicationNotPermittedException() => _reply(
      403,
      e.code,
      'This caller cannot publish shots',
    ),
    ShotPublicationDeniedException() => _reply(
      403,
      e.code,
      'Publication was not approved',
    ),
    ShotPublicationBusyException() => _reply(
      429,
      e.code,
      'Another publication is awaiting confirmation; try again later',
    ),
    ShotPublicationUnavailableException() => _reply(
      503,
      e.code,
      'Publication needs confirmation on the Decaid device',
    ),
    ShotPublicationChangedException() => _reply(
      409,
      e.code,
      'The account or skin session changed; request again',
    ),
  };

  static String? _publicUrlFrom(DecentProxyResponse response) {
    try {
      final decoded = jsonDecode(response.body);
      final url = decoded is Map ? decoded['url'] : null;
      return url is String && _publicShotUrl.hasMatch(url) ? url : null;
    } on FormatException {
      final text = response.body.trim();
      return _publicShotUrl.hasMatch(text) ? text : null;
    }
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
