part of '../webserver_service.dart';

const crossOriginRequestError =
    'This API does not accept requests from this browser origin';

const untrustedBrowserHostError =
    'This API only answers browsers on the device address';

const crossSiteRequestError =
    'This API does not accept browser requests started by another site';

const crossOriginRequestRemedy =
    'Call the API from a page the device serves (a skin, a plugin page or the '
    'API docs) on the address this request was sent to. A page on another '
    'origin, such as a skin development server, must proxy the API and remove '
    'the Origin header; see "Connect to gateway during development" in '
    'doc/Skins.md';

const untrustedBrowserHostRemedy =
    "Open the page at the device's IP address or localhost. A reverse proxy "
    'must not add Forwarded or X-Forwarded-* headers to browser requests';

const crossSiteRequestRemedy =
    'Open the URL directly (typed or bookmarked) or from a page the device '
    'serves on the same address; other sites cannot start requests to this API';

const _admittedBrowserOriginKey = 'decaid.admittedBrowserOrigin';

const _corsAllowedMethods = 'DELETE, GET, OPTIONS, PATCH, POST, PUT';

const _corsAllowedRequestHeaders =
    'Accept, Accept-Encoding, Authorization, Content-Type, DNT, Origin, '
    'User-Agent, If-None-Match, X-Decent-Skin-Context';

const _corsPreflightMaxAgeSeconds = '86400';

const _corsExposedResponseHeaders = [
  'ETag',
  'Location',
  'Content-Disposition',
  'Retry-After',
  'X-Request-Id',
];

Middleware browserAdmissionMiddleware(
  ExtensionManagementBrowserOrigins origins,
) {
  final conditionalRoutes = ExtensionManagementRouteMatcher(
    extensionManagementConditionalRoutes,
  );
  return (Handler inner) {
    return (Request request) async {
      if (!_isBrowserRequest(request)) return inner(request);
      final action = '${request.method} /${request.url.path}';
      final policy = origins.snapshot();
      final host = directRequestHost(request);
      if (host == null || !await policy.admitsBrowserHost(host.host)) {
        log.warning('$action refused (403) for a browser on a foreign host');
        return _browserRefusal(
          untrustedBrowserHostError,
          untrustedBrowserHostRemedy,
        );
      }
      final connectionInfo = request.context[_shelfConnectionInfoKey];
      final origin = request.headers['origin'];
      if (origin == null) {
        if (await _isDeviceInitiated(
          request,
          policy,
          connectionInfo,
          host.host,
        )) {
          return inner(
            request.change(context: {admittedBrowserRequestContextKey: true}),
          );
        }
        log.warning('$action refused (403) for a cross-site browser request');
        return _browserRefusal(crossSiteRequestError, crossSiteRequestRemedy);
      }
      final verdict = await policy.classify(
        origin,
        connectionInfo: connectionInfo,
        requestHost: host.host,
      );
      if (verdict != BrowserOriginVerdict.trusted) {
        // A preflight reads and writes nothing. For the routes main keeps
        // general it passes on unadmitted, so it gets no CORS grant and the
        // actual request is still refused below.
        if (await _isPreflightFor(conditionalRoutes, request)) {
          return inner(request);
        }
        log.warning('$action refused (403) for an untrusted browser origin');
        return _browserRefusal(
          crossOriginRequestError,
          crossOriginRequestRemedy,
        );
      }
      return inner(
        request.change(
          context: {
            _admittedBrowserOriginKey: origin,
            admittedBrowserRequestContextKey: true,
          },
        ),
      );
    };
  };
}

final _httpMethodToken = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

Future<bool> _isPreflightFor(
  ExtensionManagementRouteMatcher routes,
  Request request,
) async {
  if (request.method != 'OPTIONS') return false;
  final requested = request.headers['access-control-request-method'];
  if (requested == null || !_httpMethodToken.hasMatch(requested)) return false;
  return routes.matches(
    Request(requested, request.requestedUri, handlerPath: request.handlerPath),
  );
}

bool _isBrowserRequest(Request request) => request.headers.keys.any((name) {
  final lower = name.toLowerCase();
  return lower == 'origin' ||
      lower == 'referer' ||
      lower.startsWith('sec-fetch-');
});

Future<bool> _isDeviceInitiated(
  Request request,
  ExtensionManagementBrowserOrigins origins,
  Object? connectionInfo,
  String requestHost,
) async {
  switch (request.headers['sec-fetch-site']) {
    case 'none' || 'same-origin':
      return true;
    case 'same-site' || null:
      final initiator = _refererOrigin(request.headers['referer']);
      return initiator != null &&
          await origins.classify(
                initiator,
                connectionInfo: connectionInfo,
                requestHost: requestHost,
              ) ==
              BrowserOriginVerdict.trusted;
    default:
      return false;
  }
}

String? _refererOrigin(String? referer) {
  final uri = referer == null ? null : Uri.tryParse(referer);
  if (uri == null || !uri.hasScheme || !uri.hasAuthority) return null;
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.port).toString();
}

bool isAdmittedBrowserRequest(Request request) {
  final origin = request.headers['origin'];
  return origin == null || _admittedBrowserOrigin(request) == origin;
}

String? _admittedBrowserOrigin(Request request) {
  final origin = request.context[_admittedBrowserOriginKey];
  return origin is String ? origin : null;
}

Middleware browserCorsMiddleware() {
  return (Handler inner) {
    return (Request request) async {
      final origin = _admittedBrowserOrigin(request);
      if (origin == null) return _varyByOrigin(await inner(request));
      final cors = {
        'Access-Control-Allow-Origin': origin,
        'Access-Control-Allow-Credentials': 'true',
        'Access-Control-Allow-Methods': _corsAllowedMethods,
        'Access-Control-Allow-Headers': _corsAllowedRequestHeaders,
        'Access-Control-Expose-Headers': _corsExposedResponseHeaders.join(', '),
        'Access-Control-Max-Age': _corsPreflightMaxAgeSeconds,
      };
      if (request.method == 'OPTIONS') {
        return Response.ok(null, headers: {...cors, 'Vary': 'Origin'});
      }
      final response = await inner(request);
      return response.change(
        headers: {
          for (final MapEntry(:key, :value) in cors.entries)
            if (!response.headers.containsKey(key)) key: value,
          'Vary': _appendVary(response.headers['vary'], 'Origin'),
        },
      );
    };
  };
}

Response _varyByOrigin(Response response) => response.change(
  headers: {'Vary': _appendVary(response.headers['vary'], 'Origin')},
);

Response _browserRefusal(String error, String remedy) => Response(
  403,
  body: jsonEncode({'error': error, 'remedy': remedy}),
  headers: const {
    'content-type': 'application/json',
    'cache-control': 'no-store',
    'vary': 'Origin',
  },
);
