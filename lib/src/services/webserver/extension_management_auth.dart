import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/webserver/proxy_auth_middleware.dart';
import 'package:reaprime/src/services/webserver/request_host.dart';

/// Remedies sent with the protected-mode refusals, so a caller can tell which
/// setting or credential fixes the request.
const missingTokenRemedy =
    'Protected mode is on (Settings > Security on the device). Send '
    '"Authorization: Bearer <token>" with an extensions:manage token created '
    'under Settings > Security > API tokens ("Manage plugins and skins"), or '
    'turn protected mode off there';

const invalidTokenRemedy =
    'The token is unknown or was revoked. Create a new extensions:manage token '
    'under Settings > Security > API tokens ("Manage plugins and skins") on the '
    'device';

const unscopedTokenRemedy =
    'This token lacks the extensions:manage scope. Create one with "Manage '
    'plugins and skins" under Settings > Security > API tokens on the device, '
    'or turn protected mode off there';

const extensionManagementGrantContextKey = 'decaid.extensionManagementGrant';

const _authorizationContextKey = 'decaid.extensionManagementAuthorization';
const extensionManagementRevalidatorContextKey =
    'decaid.extensionManagementRevalidator';

final _log = Logger('ExtensionManagement');

abstract interface class ExtensionManagementGrant {
  String get callerId;

  bool get isActive;
}

final class ExtensionManagementRoute {
  final String method;
  final String path;

  const ExtensionManagementRoute(this.method, this.path);

  @override
  String toString() => '$method $path';
}

enum BrowserOriginVerdict { originless, trusted, untrusted }

final class ExtensionManagementBrowserOrigins {
  const ExtensionManagementBrowserOrigins({
    required this.apiListenerPort,
    required this.pagePorts,
    required this.deviceAddresses,
    this.allowedHostNames = _noAllowedHostNames,
  });

  final int? Function() apiListenerPort;
  final Set<int> Function() pagePorts;
  final Future<Set<String>> Function() deviceAddresses;

  /// Normalized DNS names, besides numeric, loopback and `.local` hosts, that
  /// the API answers (see [isAdmittedHost]).
  final Set<String> Function() allowedHostNames;

  static Set<String> _noAllowedHostNames() => const {};

  static const loopbackHosts = {'localhost', '127.0.0.1', '::1'};

  ExtensionManagementBrowserOrigins snapshot() {
    Future<Set<String>>? addresses;
    return ExtensionManagementBrowserOrigins(
      apiListenerPort: apiListenerPort,
      pagePorts: pagePorts,
      deviceAddresses: () => addresses ??= deviceAddresses(),
      allowedHostNames: allowedHostNames,
    );
  }

  Future<BrowserOriginVerdict> classify(
    String? origin, {
    Object? connectionInfo,
    String? requestHost,
  }) async {
    if (origin == null) return BrowserOriginVerdict.originless;
    if (origin.isEmpty || origin.contains(',') || origin.contains(' ')) {
      return BrowserOriginVerdict.untrusted;
    }
    final uri = Uri.tryParse(origin);
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.isNotEmpty) {
      return BrowserOriginVerdict.untrusted;
    }
    final listenerPort = apiListenerPort();
    final trustedPorts = {...pagePorts(), ?listenerPort};
    if (!trustedPorts.contains(uri.port)) return BrowserOriginVerdict.untrusted;
    final host = _originHostKey(uri.host);
    if (host == null) return BrowserOriginVerdict.untrusted;
    if (_loopbackHostKeys.contains(host)) {
      return _classifyLoopbackOrigin(origin, connectionInfo);
    }
    if (requestHost != null && _originHostKey(requestHost) != host) {
      return BrowserOriginVerdict.untrusted;
    }
    final Set<String> addresses;
    try {
      addresses = {
        for (final address in await deviceAddresses()) ?_originHostKey(address),
      };
    } catch (error, stackTrace) {
      _log.warning(
        'Could not enumerate the device addresses; refusing origin $origin',
        error,
        stackTrace,
      );
      return BrowserOriginVerdict.untrusted;
    }
    if (addresses.contains(host)) return BrowserOriginVerdict.trusted;
    if (requestHost != null &&
        allowedHostNames().any((name) => normalizeHostName(name) == host)) {
      return BrowserOriginVerdict.trusted;
    }
    return BrowserOriginVerdict.untrusted;
  }

  Future<BrowserOriginVerdict> _classifyLoopbackOrigin(
    String origin,
    Object? connectionInfo,
  ) async {
    final peer = _socketPeer(connectionInfo);
    if (peer == null) {
      _log.warning(
        'Refusing the loopback origin $origin: the request carries no reliable '
        'socket peer',
      );
      return BrowserOriginVerdict.untrusted;
    }
    if (peer.isLoopback) return BrowserOriginVerdict.trusted;
    final Set<String> addresses;
    try {
      addresses = {
        for (final address in await deviceAddresses()) ?_hostKey(address),
      };
    } catch (error, stackTrace) {
      _log.warning(
        'Could not enumerate the device addresses; refusing the loopback '
        'origin $origin',
        error,
        stackTrace,
      );
      return BrowserOriginVerdict.untrusted;
    }
    final peerKey = _hostKey(peer.address);
    return peerKey != null && addresses.contains(peerKey)
        ? BrowserOriginVerdict.trusted
        : BrowserOriginVerdict.untrusted;
  }

  /// The `Host` rule for browser requests: a numeric host must be loopback or
  /// a current device address; a name must pass [isAdmittedHost].
  Future<bool> admitsBrowserHost(String host) async {
    if (InternetAddress.tryParse(host) != null) return isDeviceHost(host);
    return isAdmittedHost(host, allowedHostNames());
  }

  Future<bool> isDeviceHost(String host) async {
    final key = _hostKey(host);
    if (key == null) return false;
    if (_loopbackHostKeys.contains(key)) return true;
    try {
      return {for (final address in await deviceAddresses()) ?_hostKey(address)}
          .contains(key);
    } catch (error, stackTrace) {
      _log.warning(
        'Could not enumerate the device addresses; refusing host $host',
        error,
        stackTrace,
      );
      return false;
    }
  }

  static InternetAddress? _socketPeer(Object? connectionInfo) {
    if (connectionInfo is! HttpConnectionInfo) return null;
    try {
      return connectionInfo.remoteAddress;
    } catch (error, stackTrace) {
      _log.warning('The socket peer is unreadable', error, stackTrace);
      return null;
    }
  }

  static final Set<String> _loopbackHostKeys = {
    for (final host in loopbackHosts) ?_hostKey(host),
  };

  static String? _originHostKey(String host) =>
      _hostKey(host) ?? normalizeHostName(host);

  static String? _hostKey(String host) {
    final bare = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    if (bare.isEmpty || bare.contains('%')) return null;
    if (bare.toLowerCase() == 'localhost') return 'localhost';
    final address = InternetAddress.tryParse(bare);
    if (address == null) return null;
    return '${address.type.name}:${address.rawAddress.join('.')}';
  }
}

const extensionManagementRoutes = <ExtensionManagementRoute>[
  ExtensionManagementRoute('POST', '/api/v1/plugins/install'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/install/github-release'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/install/github-branch'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/update'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/settings'),
  ExtensionManagementRoute('PUT', '/api/v1/plugins/<id>/source'),
  ExtensionManagementRoute('PUT', '/api/v1/plugins/<id>/machine-control'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/enable'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/disable'),
  ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/update/approve'),
  ExtensionManagementRoute('DELETE', '/api/v1/plugins/<id>'),
  ExtensionManagementRoute('PUT', '/api/v1/webui/skins/default'),
  ExtensionManagementRoute(
    'POST',
    '/api/v1/webui/skins/install/github-release',
  ),
  ExtensionManagementRoute('POST', '/api/v1/webui/skins/install/github-branch'),
  ExtensionManagementRoute('POST', '/api/v1/webui/skins/install/url'),
  ExtensionManagementRoute('POST', '/api/v1/webui/skins/update'),
  ExtensionManagementRoute('DELETE', '/api/v1/webui/skins/<id>'),
  ExtensionManagementRoute('POST', '/api/v1/webui/server/start'),
  ExtensionManagementRoute('POST', '/api/v1/webui/server/stop'),
];

const privilegedMachineRoutes = <ExtensionManagementRoute>[
  ExtensionManagementRoute('GET', '/ws/v1/machine/raw'),
  ExtensionManagementRoute('POST', '/api/v1/machine/firmware'),
  ExtensionManagementRoute('POST', '/api/v1/machine/firmware/apply'),
  ExtensionManagementRoute('DELETE', '/api/v1/machine/firmware'),
  ExtensionManagementRoute('POST', '/api/v1/machine/calibration'),
  ExtensionManagementRoute('PUT', '/api/v1/machine/calibration/<target>'),
  ExtensionManagementRoute('PUT', '/api/v1/machine/scaleCalibration'),
  ExtensionManagementRoute('POST', '/api/v1/machine/settings/advanced'),
  ExtensionManagementRoute('DELETE', '/api/v1/machine/settings/reset'),
];

/// GET routes that change state. Their GET form is deprecated: a page on
/// another site can fire it blind, with no browser headers at all (any link
/// or `<img src>` on an HTTPS site, or one with `referrerpolicy="no-referrer"`).
/// In protected mode a request to one of them that the browser rule did not
/// admit as coming from one of the device's own pages needs an
/// `extensions:manage` credential.
/// Each has a POST form, as open as the device's other control routes.
const sideEffectGetRoutes = <ExtensionManagementRoute>[
  ExtensionManagementRoute('GET', '/api/v1/devices/scan'),
];

/// Set by the browser rule on a request it admitted as coming from one of the
/// device's own pages.
const admittedBrowserRequestContextKey = 'decaid.admittedBrowserRequest';

const extensionManagementReadRoutes = <ExtensionManagementRoute>[
  ExtensionManagementRoute('GET', '/api/v1/plugins'),
  ExtensionManagementRoute('GET', '/api/v1/plugins/<id>/settings'),
  ExtensionManagementRoute('GET', '/api/v1/webui/skins'),
  ExtensionManagementRoute('GET', '/api/v1/webui/skins/default'),
  ExtensionManagementRoute('GET', '/api/v1/webui/skins/<id>'),
  ExtensionManagementRoute('GET', '/api/v1/webui/server/status'),
];

const extensionManagementSettingsRoute = ExtensionManagementRoute(
  'POST',
  '/api/v1/settings',
);

const extensionManagementSettingsKeys = {
  'defaultSkinId',
  'automaticUpdateCheck',
};

const extensionManagementConditionalRoutes = <ExtensionManagementRoute>[
  ExtensionManagementRoute('GET', '/api/v1/data/export'),
  ExtensionManagementRoute('GET', '/api/v1/store/<namespace>'),
  ExtensionManagementRoute('GET', '/api/v1/store/<namespace>/<key>'),
  ExtensionManagementRoute('POST', '/api/v1/store/<namespace>/<key>'),
  ExtensionManagementRoute('DELETE', '/api/v1/store/<namespace>/<key>'),
];

final class _ExtensionManagementModeSnapshot {
  _ExtensionManagementModeSnapshot(this._readRequirement);

  final Future<bool> Function()? _readRequirement;
  Future<bool>? _resolved;

  Future<bool> requireAuthorization() =>
      _resolved ??= _resolveRequirement(_readRequirement);
}

final class ExtensionManagementRevalidator {
  final ExtensionManagementGrant? _grant;
  final ProxyTokenService? _tokens;
  final String? _bearer;
  final bool _presentedBearer;
  final Future<bool> Function()? _readRequirement;
  bool _invalidated = false;

  ExtensionManagementRevalidator(
    this._grant,
    this._tokens,
    this._bearer,
    this._readRequirement,
  ) : _presentedBearer = _bearer != null;

  void invalidate() => _invalidated = true;

  Future<Response?> denial() async {
    if (_invalidated) return _unauthorized('Authorization session has ended');
    final grant = _grant;
    if (grant != null) {
      return grant.isActive
          ? null
          : _unauthorized('Plugin extension-management authority has ended');
    }
    if (!await _resolveRequirement(_readRequirement)) return null;
    final caller = _bearer == null ? null : _tokens?.validate(_bearer);
    if (caller == null) {
      return _presentedBearer
          ? _unauthorized('Invalid token', invalidTokenRemedy)
          : _unauthorized(
              'Missing or malformed bearer token',
              missingTokenRemedy,
            );
    }
    if (!caller.scopes.contains(ProxyTokenService.scopeExtensionsManage)) {
      return _json(
        403,
        'Token is not scoped for ${ProxyTokenService.scopeExtensionsManage}',
        unscopedTokenRemedy,
      );
    }
    return null;
  }

  Future<bool> current() async => await denial() == null;
}

final class ExtensionManagementAuthorization {
  final ExtensionManagementGrant? _grant;
  final ProxyCaller? _caller;
  final bool _presentedBearer;
  final _ExtensionManagementModeSnapshot _mode;

  const ExtensionManagementAuthorization._({
    required this._grant,
    required this._caller,
    required this._presentedBearer,
    required this._mode,
  });

  String get callerDescription {
    final grant = _grant;
    if (grant != null) return grant.callerId;
    final caller = _caller;
    if (caller == null) return 'unauthenticated';
    final label = caller.label;
    return label == null ? caller.id : '${caller.id} ${jsonEncode(label)}';
  }

  bool get holdsCredential {
    final grant = _grant;
    if (grant != null) return grant.isActive;
    return _caller?.scopes.contains(ProxyTokenService.scopeExtensionsManage) ??
        false;
  }

  /// [alternative] names a way around the credential, put before the remedy.
  Future<Response?> denial({String? alternative}) async {
    final grant = _grant;
    if (grant != null) {
      return grant.isActive
          ? null
          : _unauthorized('Plugin extension-management authority has ended');
    }
    if (!await _mode.requireAuthorization()) return null;
    String remedy(String credential) =>
        alternative == null ? credential : '$alternative. $credential';
    final caller = _caller;
    if (caller == null) {
      return _presentedBearer
          ? _unauthorized('Invalid token', remedy(invalidTokenRemedy))
          : _unauthorized(
              'Missing or malformed bearer token',
              remedy(missingTokenRemedy),
            );
    }
    if (!caller.scopes.contains(ProxyTokenService.scopeExtensionsManage)) {
      return _json(
        403,
        'Token is not scoped for ${ProxyTokenService.scopeExtensionsManage}',
        remedy(unscopedTokenRemedy),
      );
    }
    return null;
  }
}

Middleware extensionManagementAuthMiddleware(
  ProxyTokenService? tokens, {
  List<ExtensionManagementRoute> routes = extensionManagementRoutes,
  Future<bool> Function()? requireExtensionManagementAuthorization,
}) {
  final policy = ExtensionManagementRouteMatcher([
    ...routes,
    ...privilegedMachineRoutes,
  ]);
  final sideEffectGets = ExtensionManagementRouteMatcher(sideEffectGetRoutes);
  return (Handler inner) {
    return (Request request) async {
      final grant = request.context[extensionManagementGrantContextKey];
      final bearer = bearerTokenOf(request);
      final caller = bearer == null ? null : tokens?.validate(bearer);
      final typedGrant = grant is ExtensionManagementGrant ? grant : null;
      final authorization = ExtensionManagementAuthorization._(
        grant: typedGrant,
        caller: caller,
        presentedBearer: bearer != null,
        mode: _ExtensionManagementModeSnapshot(
          requireExtensionManagementAuthorization,
        ),
      );
      final revalidator = ExtensionManagementRevalidator(
        typedGrant,
        tokens,
        bearer,
        requireExtensionManagementAuthorization,
      );

      final privileged = await policy.matches(request);
      if (privileged ||
          (request.context[admittedBrowserRequestContextKey] != true &&
              await sideEffectGets.matches(request))) {
        final refusal = await _authorize(
          authorization,
          '${request.method} /${request.url.path}',
          alternative: privileged
              ? null
              : 'Send POST /${request.url.path} instead: the GET form is '
                    'deprecated and the POST form needs no token',
        );
        if (refusal != null) return refusal;
      }

      return inner(
        request.change(
          context: {
            _authorizationContextKey: authorization,
            extensionManagementRevalidatorContextKey: revalidator,
          },
          headers: caller != null || _carriesHostToken(request, tokens)
              ? _withoutAuthorization(request)
              : null,
        ),
      );
    };
  };
}

Future<Response?> requireExtensionManagement(
  Request request, {
  required String action,
}) async {
  final authorization = request.context[_authorizationContextKey];
  if (authorization is! ExtensionManagementAuthorization) {
    return _unauthorized(
      'Missing or malformed bearer token',
      missingTokenRemedy,
    );
  }
  return _authorize(authorization, action);
}

Future<bool> mayManageExtensions(Request request) async {
  final authorization = request.context[_authorizationContextKey];
  if (authorization is! ExtensionManagementAuthorization) return false;
  return await authorization.denial() == null;
}

Future<Response?> requireLiveExtensionManagement(
  Request request, {
  required String action,
}) async {
  final revalidator = request.context[extensionManagementRevalidatorContextKey];
  if (revalidator is ExtensionManagementRevalidator) {
    final denial = await revalidator.denial();
    if (denial != null) {
      _log.warning(
        '$action refused (${denial.statusCode}) by live authorization',
      );
    }
    return denial;
  }
  return requireExtensionManagement(request, action: action);
}

Future<bool> mayManageExtensionsLive(Request request) async =>
    await requireLiveExtensionManagement(
      request,
      action: 'extension-management operation',
    ) ==
    null;

bool holdsExtensionManagementCredential(Request request) {
  final authorization = request.context[_authorizationContextKey];
  return authorization is ExtensionManagementAuthorization &&
      authorization.holdsCredential;
}

Future<Response?> _authorize(
  ExtensionManagementAuthorization authorization,
  String action, {
  String? alternative,
}) async {
  final denial = await authorization.denial(alternative: alternative);
  if (denial == null) {
    _log.info('$action authorized for ${authorization.callerDescription}');
  } else {
    _log.warning(
      '$action refused (${denial.statusCode}) for '
      '${authorization.callerDescription}',
    );
  }
  return denial;
}

bool _carriesHostToken(Request request, ProxyTokenService? tokens) {
  final authorization = request.headers['authorization'];
  if (authorization == null || tokens == null) return false;
  return authorization
      .split(RegExp(r'[\s,]+'))
      .any((part) => tokens.validate(part) != null);
}

Map<String, Object?> _withoutAuthorization(Request request) => {
  for (final name in request.headersAll.keys)
    if (name.toLowerCase() == 'authorization') name: null,
};

Future<bool> _resolveRequirement(
  Future<bool> Function()? readRequirement,
) async {
  if (readRequirement == null) return true;
  try {
    return await readRequirement();
  } catch (error, stackTrace) {
    _log.warning(
      'The extension management security setting is unreadable; keeping the '
      'management routes protected',
      error,
      stackTrace,
    );
    return true;
  }
}

final class ExtensionManagementRouteMatcher {
  // Matching is decided by status code, not response identity: shelf_router
  // serves an implicit HEAD through the GET handler and replaces the response
  // to drop its body, so an identity check would let HEAD skip the gate.
  static const _matchedStatus = 204;

  final Router _router = Router(
    notFoundHandler: (_) => Response.notFound(null),
  );

  ExtensionManagementRouteMatcher(Iterable<ExtensionManagementRoute> routes) {
    for (final route in routes) {
      _router.add(
        route.method,
        route.path,
        (Request _) => Response(_matchedStatus),
      );
    }
  }

  Future<bool> matches(Request request) async =>
      (await _router.call(request)).statusCode == _matchedStatus;
}

Response _unauthorized(String error, [String? remedy]) => Response(
  401,
  body: jsonEncode({'error': error, 'remedy': ?remedy}),
  headers: {'content-type': 'application/json', 'www-authenticate': 'Bearer'},
);

Response _json(int status, String error, String remedy) => Response(
  status,
  body: jsonEncode({'error': error, 'remedy': remedy}),
  headers: {'content-type': 'application/json'},
);
