import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' show DocumentType;
import 'package:html/parser.dart' show parse;
import 'package:logging/logging.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shelf_plus/shelf_plus.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:reaprime/src/services/app_events_service.dart';
import 'package:reaprime/src/services/webserver/listener_health.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/services/webserver/request_host.dart';
import 'package:reaprime/src/skin_feature/skin_publication_bridge.dart'
    show skinPublicationBridgeObjectName, skinPublicationShareStateName;
import 'package:reaprime/src/webui_support/webui_storage.dart'
    show skinHostInstallationMarkerFileName;

/// Whether [path] addresses the host-owned installation identity marker.
///
/// The comparison is case-insensitive because some host filesystems resolve
/// the marker by a differently cased path.
bool isReservedSkinHostMarkerPath(String path) {
  final marker = skinHostInstallationMarkerFileName.toLowerCase();
  return path.split('/').any((segment) => segment.toLowerCase() == marker);
}

@immutable
class SkinOverride {
  final SkinSource source;
  final String? value;

  const SkinOverride.registry() : source = SkinSource.registry, value = null;

  const SkinOverride.path(String path) : source = SkinSource.path, value = path;

  const SkinOverride.id(String skinId) : source = SkinSource.id, value = skinId;
}

@immutable
final class SkinServingSelection {
  const SkinServingSelection.notServing({required this.declaredOverride})
    : servedPath = null;

  const SkinServingSelection.serving({
    required this.declaredOverride,
    required String this.servedPath,
  });

  final SkinOverride declaredOverride;
  final String? servedPath;

  bool get isServing => servedPath != null;
}

abstract interface class SkinServingSelectionSource {
  SkinServingSelection observeServingSelection();
}

enum SkinSource { registry, path, id }

@immutable
class _ResolvedHost {
  const _ResolvedHost(this.addresses, this.expiresAt);

  final List<String> addresses;
  final DateTime expiresAt;

  bool get isFresh => DateTime.now().isBefore(expiresAt);
}

const skinApiScriptPath = '/__decent/skin-api.js';
const skinExitDashboardPath = '/__decent/exit-dashboard';
const skinSwitchPath = '/__decent/switch-skin';
const skinExitAppPath = '/__decent/exit-app';
const skinSwitchNonceGlobal = '__DECENT_SWITCH_NONCE__';
const skinExitDashboardUrl = 'http://localhost:3000$skinExitDashboardPath';
const _skinProxyTokenMetaName = 'reaprime-proxy-token';
const _htmlAttributeEscape = HtmlEscape(HtmlEscapeMode.attribute);

String injectSkinApiScriptTag(
  String html, {
  required String scriptUrl,
  String? token,
}) {
  final escapedScriptUrl = _htmlAttributeEscape.convert(scriptUrl);
  final escapedToken = token == null || token.isEmpty
      ? ''
      : '<meta name="$_skinProxyTokenMetaName" content="'
            '${_htmlAttributeEscape.convert(token)}">';
  final injection = '$escapedToken<script src="$escapedScriptUrl"></script>';
  final bomLength = html.startsWith('\uFEFF') ? 1 : 0;
  final document = parse(html.substring(bomLength), generateSpans: true);
  final headOffset = document.head?.endSourceSpan?.start.offset;
  final bodyOffset = document.body?.endSourceSpan?.start.offset;
  var offset = headOffset ?? bodyOffset;
  if (offset == null) {
    for (final node in document.nodes) {
      if (node is DocumentType && node.sourceSpan != null) {
        offset = node.sourceSpan!.end.offset;
        break;
      }
    }
  }
  offset = (offset ?? 0) + bomLength;
  return '${html.substring(0, offset)}$injection'
      '${html.substring(offset)}';
}

List<int> injectSkinApiScriptTagBytes(
  List<int> bytes,
  Encoding encoding, {
  required String scriptUrl,
  String? token,
}) {
  final decoded = encoding.decode(bytes);
  final hasUtf8Bom =
      encoding.name.toLowerCase() == 'utf-8' &&
      bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  final html = hasUtf8Bom && !decoded.startsWith('\uFEFF')
      ? '\uFEFF$decoded'
      : decoded;
  return encoding.encode(
    injectSkinApiScriptTag(html, scriptUrl: scriptUrl, token: token),
  );
}

String skinExitDashboardUrlForPort(int port) =>
    'http://localhost:$port$skinExitDashboardPath';

String skinSwitchUrlForPort(int port) =>
    'http://localhost:$port$skinSwitchPath';

String skinExitAppUrlForPort(int port) =>
    'http://localhost:$port$skinExitAppPath';

String buildSkinApiJavaScript({int port = 3000}) {
  return 'var tokenMeta=document.querySelector('
      '${jsonEncode('meta[name="$_skinProxyTokenMetaName"]')});'
      'if(tokenMeta)window.__REA_PROXY_TOKEN__=tokenMeta.content;'
      'window.decentApp=window.decentApp||{};'
      'window.decentApp.exitToDashboard=function(){'
      'if(window.__DECENT_HOST__)window.location.assign('
      '${jsonEncode(skinExitDashboardUrlForPort(port))});'
      '};'
      'window.decentApp.switchSkin=function(skinId){'
      'if(!window.__DECENT_HOST__)return false;'
      'if(typeof skinId!=="string"||skinId.length===0)return false;'
      'var nonce=window.$skinSwitchNonceGlobal;'
      'if(typeof nonce!=="string"||nonce.length===0)return false;'
      'window.location.assign(${jsonEncode(skinSwitchUrlForPort(port))}'
      '+"?id="+encodeURIComponent(skinId)'
      '+"&nonce="+encodeURIComponent(nonce));'
      'return true;'
      '};'
      'window.decentApp.exitApp=function(){'
      'if(!window.__DECENT_HOST__)return false;'
      'var nonce=window.$skinSwitchNonceGlobal;'
      'if(typeof nonce!=="string"||nonce.length===0)return false;'
      'window.location.assign(${jsonEncode(skinExitAppUrlForPort(port))}'
      '+"?nonce="+encodeURIComponent(nonce));'
      'return true;'
      '};'
      'window.decentApp.shareShot=function(serial,shotId){'
      'var bridge=window.$skinPublicationBridgeObjectName;'
      'if(bridge&&typeof bridge.postMessage==="function"){'
      'return new Promise(function(resolve){'
      'try{'
      'var state=window.$skinPublicationShareStateName;'
      'if(!state){state={next:1,pending:{}};'
      'window.$skinPublicationShareStateName=state;'
      'bridge.onmessage=function(event){'
      'var m=null;try{m=JSON.parse(event.data);}catch(e){}'
      'var p=state.pending;'
      'if(m&&typeof m.id==="number"&&p[m.id]){'
      'var done=p[m.id];delete p[m.id];'
      'done({status:m.status,body:m.body});return;}'
      'var err=(m&&typeof m.status==="number")'
      '?{status:m.status,body:m.body}'
      ':{status:502,body:{error:"Shot publication failed",'
      'code:"outcome_unknown"}};'
      'Object.keys(p).forEach(function(k){'
      'var cb=p[k];delete p[k];cb(err);});'
      '};}'
      'var id=state.next++;'
      'state.pending[id]=resolve;'
      'bridge.postMessage(JSON.stringify('
      '{id:id,serial:serial,shotId:shotId}));'
      '}catch(e){resolve({status:502,body:{'
      'error:"Shot publication failed",code:"outcome_unknown"}});}'
      '});}'
      'var headers={"Content-Type":"application/json"};'
      'var token=window.__REA_PROXY_TOKEN__;'
      'if(token)headers["Authorization"]="Bearer "+token;'
      'return fetch(location.protocol+"//"+location.hostname'
      '+":8080/api/v1/account/shots/share",{method:"POST",headers:headers,'
      'body:JSON.stringify({serial:serial,shotId:shotId})})'
      '.then(function(r){return r.json().then(function(body){'
      'return{status:r.status,body:body};},function(){'
      'return{status:r.status,body:null};});});'
      '};';
}

Future<List<String>> _listDeviceAddresses() async {
  final interfaces = await NetworkInterface.list(includeLoopback: false);
  return [
    for (final interface in interfaces)
      for (final address in interface.addresses) address.address,
  ];
}

class WebUIService implements SkinServingSelectionSource {
  final _log = Logger("WebUIService");
  final AppEventsService appEvents = AppEventsService();
  final Future<List<String>> Function() _listLocalAddresses;
  final Future<Map<String, int>> Function()? _loadSkinPortAssignments;
  final Future<void> Function(Map<String, int>)? _saveSkinPortAssignments;
  final Duration _wifiIpResolutionTimeout;
  final Duration _deviceAddressTimeout;
  HttpServer? _server;
  HttpServer? _entryServer;
  final Map<int, HttpServer> _aliasServers = {};
  final Expando<String> _listenerIds = Expando<String>();
  int _lifecycleVersion = 0;
  Map<String, int>? _skinPortAssignments;
  int _entryPort = 3000;
  int port = 3000;
  final ValueNotifier<int> _serveGeneration = ValueNotifier<int>(0);

  @visibleForTesting
  int entryStartCount = 0;
  String _path = "";
  String? _servedPath;
  String? _localIP;
  String? _activeSkinIdentity;
  ({HttpServer server, String? skinId, int port})? _announcedServing;
  String? _skinListenerId;
  String? _entryListenerId;
  Handler? _handler;
  int? _servingVersion;
  final Set<Completer<void>> _pendingShutdowns = {};
  Future<void>? _recovery;
  ({int version, String? identity})? _pendingRecoveryGeneration;

  @visibleForTesting
  void Function(Future<void> pendingShutdown)? pendingShutdownJoinObserver;

  @visibleForTesting
  static Future<String?> Function() resolveWifiIP = NetworkInfo().getWifiIP;

  @visibleForTesting
  static Future<List<InternetAddress>> Function(String host) resolveHost =
      InternetAddress.lookup;

  @visibleForTesting
  static Duration hostResolutionTtl = const Duration(seconds: 30);

  @visibleForTesting
  static Future<void> Function()? aliasBindBarrier;

  @visibleForTesting
  static Future<void> Function()? servingShutdownBarrier;

  @visibleForTesting
  static Future<void> Function()? entryCloseBarrier;

  @visibleForTesting
  static Future<void> Function()? failedCleanupBarrier;

  @visibleForTesting
  static int skinPortRangeStart = 24800;

  @visibleForTesting
  static int skinPortRangeSize = 4096;

  static const Set<int> _reservedSkinPorts = {3000, 4001, 8080};
  static const int _skinPortBindAttempts = 3;
  static const int _temporarySkinPortAttempts = 8;
  static const Duration _skinPortBindRetryDelay = Duration(milliseconds: 150);

  static const int _resolvedHostLimit = 128;
  final Map<String, _ResolvedHost> _resolvedHosts = {};

  WebUIService({
    Future<List<String>> Function()? listLocalAddresses,
    this._loadSkinPortAssignments,
    this._saveSkinPortAssignments,
    this._wifiIpResolutionTimeout = const Duration(seconds: 2),
    this._deviceAddressTimeout = const Duration(seconds: 1),
  }) : _listLocalAddresses = listLocalAddresses ?? _listDeviceAddresses;

  Future<String> _resolveLocalIP() async {
    try {
      final ip = await resolveWifiIP().timeout(_wifiIpResolutionTimeout);
      if (ip != null && ip.isNotEmpty) return ip;
    } catch (e) {
      _log.warning('Failed to resolve WiFi IP, falling back to localhost', e);
    }
    return 'localhost';
  }

  ValueListenable<int> get serveGeneration => _serveGeneration;

  int get servingGeneration => _serveGeneration.value;

  SkinOverride skinOverride = const SkinOverride.registry();

  String? skinProxyToken;
  String? Function(String path)? skinProxyTokenProvider;
  void Function()? skinProxyTokenRevoker;
  String? Function(String path)? skinIdentityProvider;
  String? Function(String path)? publicSkinIdProvider;
  Iterable<String> Function(String path)? legacySkinPathsProvider;
  Iterable<String> Function()? allowedHostNamesProvider;

  /// The DNS names, besides numeric, loopback and `.local` hosts, that the
  /// skin and API servers answer: the `allowedHostNames` setting plus this
  /// device's own host name.
  Set<String> admittedHostNames() =>
      hostNameAllowlist(allowedHostNamesProvider?.call() ?? const []);

  late final Middleware _hostAdmission = admittedHostMiddleware(
    admittedHostNames,
  );

  static bool _isLoopbackHost(String host) =>
      host == 'localhost' || host == '127.0.0.1' || host == '::1';

  Future<bool> _isDeviceAddress(String host) async =>
      _isLoopbackHost(host) || (await _deviceAddresses()).contains(host);

  Future<bool> _isDeviceHost(String host) async {
    if (_isLoopbackHost(host)) return true;
    final local = await _deviceAddresses();
    return local.contains(host) ||
        (await _resolvedAddresses(host)).any(local.contains);
  }

  Future<List<String>> _resolvedAddresses(String host) async {
    final cached = _resolvedHosts[host];
    if (cached != null && cached.isFresh) return cached.addresses;
    List<String> addresses;
    try {
      addresses = [
        for (final address in await resolveHost(host)) address.address,
      ];
    } catch (e) {
      _log.fine('Failed to resolve host $host: $e');
      addresses = const [];
    }
    if (_resolvedHosts.length >= _resolvedHostLimit) _resolvedHosts.clear();
    _resolvedHosts[host] = _ResolvedHost(
      addresses,
      DateTime.now().add(hostResolutionTtl),
    );
    return addresses;
  }

  Future<String?> _skinApiUrl(RequestHost host, int port) async {
    if ((host.port ?? 80) != port) return null;
    if (!await _isDeviceHost(host.host)) return null;
    return Uri(
      scheme: 'http',
      host: host.host,
      port: port,
      path: skinApiScriptPath,
    ).toString();
  }

  Future<void> serveFolderAtPath(String path, {int port = 3000}) async {
    final version = ++_lifecycleVersion;
    _pendingRecoveryGeneration = null;
    _servingVersion = version;
    final previousServer = _server;
    final previousServing = _announcedServing;
    _server = null;
    _servedPath = null;
    _announcedServing = null;
    if (previousServer != null) {
      await _withPendingShutdown(() async {
        await previousServer.close(force: true);
        if (previousServing != null &&
            identical(previousServing.server, previousServer)) {
          _publishServerStopped(
            skinId: previousServing.skinId,
            stoppedPort: previousServing.port,
          );
        }
      });
      if (version != _lifecycleVersion) {
        if (_servingVersion == version) _servingVersion = null;
        return;
      }
    }
    await _awaitPendingShutdown();
    if (version != _lifecycleVersion) {
      if (_servingVersion == version) _servingVersion = null;
      return;
    }
    _resolvedHosts.clear();
    final tokenProvider = skinProxyTokenProvider;
    if (tokenProvider != null) _revokeSkinProxyToken();
    final resolvedIP = await _resolveLocalIP();
    if (version != _lifecycleVersion) {
      if (_servingVersion == version) _servingVersion = null;
      return;
    }
    _localIP = resolvedIP;

    late Handler webUI;

    FutureOr<Response> skinHandler(Request request) {
      if (isReservedSkinHostMarkerPath(request.url.path)) {
        return Response.notFound('Not found');
      }
      if (request.url.path == skinApiScriptPath.substring(1)) {
        return Response.ok(
          request.method == 'HEAD'
              ? null
              : buildSkinApiJavaScript(port: this.port),
          headers: {
            'Content-Type': 'application/javascript; charset=utf-8',
            'Cache-Control': 'no-store',
            'Cross-Origin-Resource-Policy': 'same-origin',
            'X-Content-Type-Options': 'nosniff',
          },
        );
      }
      return webUI(request);
    }

    Future<Response> Function(Request request) expirationModifier(
      Handler innerHandler,
    ) {
      return (Request request) async {
        _log.fine("handling request: ${request.requestedUri.path}");
        final response = await innerHandler(request);

        if (request.requestedUri.path.startsWith('/ws')) {
          return response;
        }

        return response.change(
          headers: {
            ...response.headersAll,
            'Cache-Control': 'no-cache, no-store, must-revalidate',
            'Expires': "0",
          },
        );
      };
    }

    Future<Response> Function(Request request) skinApiInjector(
      Handler innerHandler,
    ) {
      return (Request request) async {
        final response = await innerHandler(request);
        final contentType = response.headers['content-type'] ?? '';
        if (request.method == 'HEAD' ||
            response.statusCode != HttpStatus.ok ||
            !contentType.toLowerCase().startsWith('text/html') ||
            response.headers.containsKey('content-encoding')) {
          return response;
        }
        final host = directRequestHost(request);
        if (host == null) return response;
        final scriptUrl = await _skinApiUrl(host, this.port);
        if (scriptUrl == null) return response;
        final token = await _isDeviceAddress(host.host) ? skinProxyToken : null;
        final encoding = response.encoding ?? utf8;
        final body = await response.read().expand((chunk) => chunk).toList();
        final injected = injectSkinApiScriptTagBytes(
          body,
          encoding,
          scriptUrl: scriptUrl,
          token: token,
        );
        return response.change(
          body: injected,
          headers: {
            'accept-ranges': null,
            'content-length': null,
            'content-md5': null,
            'content-range': null,
            'etag': null,
            'last-modified': null,
          },
        );
      };
    }

    final handler = const Pipeline()
        .addMiddleware(_hostAdmission)
        .addMiddleware(frameAncestorsMiddleware(() => const <int>[]))
        .addMiddleware(logRequests())
        .addMiddleware(expirationModifier)
        .addMiddleware(skinApiInjector)
        .addHandler(skinHandler);
    _handler = handler;

    try {
      webUI = createStaticHandler(
        path,
        defaultDocument: 'index.html',
        serveFilesOutsidePath: false,
        listDirectories: true,
      );
      if (version != _lifecycleVersion) {
        if (_servingVersion == version) _servingVersion = null;
        return;
      }
      final identityProvider = skinIdentityProvider;
      final identity = identityProvider == null ? path : identityProvider(path);
      _activeSkinIdentity = identity;
      if (tokenProvider != null) skinProxyToken = tokenProvider(path);
      if (version != _lifecycleVersion) {
        if (_servingVersion == version) _servingVersion = null;
        return;
      }
      final activeServer = await _serveStable(handler, identity);
      if (version != _lifecycleVersion) {
        await activeServer.close(force: true);
        if (_servingVersion == version) _servingVersion = null;
        return;
      }
      _server = activeServer;
      _skinListenerId = _listenerIds[activeServer];
      _servedPath = path;
      this.port = activeServer.port;
      await _serveEntryPoint(port);
      await _reconcileAliasServers();
      if (version != _lifecycleVersion) {
        if (_servingVersion == version) _servingVersion = null;
        return;
      }
      if (_servingVersion == version) _servingVersion = null;
      _log.fine("serving $path");
      _path = path;
      final skinId = _publicSkinId(path);
      _serveGeneration.value++;
      if (version != _lifecycleVersion) return;
      _announcedServing = (
        server: activeServer,
        skinId: skinId,
        port: this.port,
      );
      _publishServerReady(skinId: skinId);
    } catch (e, st) {
      if (version == _lifecycleVersion) {
        final failedServer = _server;
        final failedEntryServer = _entryServer;
        final failedAliases = Map<int, HttpServer>.from(_aliasServers);
        final failedToken = skinProxyToken;
        _aliasServers.removeWhere(
          (port, server) => identical(failedAliases[port], server),
        );
        await _withPendingShutdown(() async {
          await failedServer?.close(force: true);
          await failedEntryServer?.close(force: true);
          for (final server in failedAliases.values) {
            await server.close(force: true);
          }
        });
        final barrier = failedCleanupBarrier;
        if (barrier != null) await barrier();
        if (version == _lifecycleVersion) {
          _server = null;
          _entryServer = null;
          _servedPath = null;
          _activeSkinIdentity = null;
          _announcedServing = null;
          _skinListenerId = null;
          _entryListenerId = null;
          _handler = null;
        }
        if (_servingVersion == version) _servingVersion = null;
        if (version == _lifecycleVersion &&
            identical(skinProxyToken, failedToken)) {
          _revokeSkinProxyToken();
        }
      }
      _log.severe("failed to start serving", e, st);
      rethrow;
    }
  }

  String? _publicSkinId(String path) {
    final provider = publicSkinIdProvider;
    final provided = provider == null ? null : provider(path);
    if (provided != null && isSafePathComponent(provided)) return provided;
    final override = skinOverride;
    final overrideId = override.value;
    if (override.source == SkinSource.id &&
        overrideId != null &&
        isSafePathComponent(overrideId)) {
      return overrideId;
    }
    return null;
  }

  void _publishServerReady({required String? skinId}) {
    appEvents.publish(
      event: AppEventNames.webuiServerReady,
      data: {'skinId': ?skinId, 'port': port},
    );
  }

  void _publishServerStopped({
    required String? skinId,
    required int stoppedPort,
  }) {
    appEvents.publish(
      event: AppEventNames.webuiServerStopped,
      data: {'skinId': ?skinId, 'port': stoppedPort},
    );
  }

  void _revokeSkinProxyToken() {
    if (skinProxyToken != null) skinProxyTokenRevoker?.call();
    skinProxyToken = null;
  }

  int _fnv1a(String value) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(value)) {
      hash = (hash ^ byte) & 0xFFFFFFFF;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  Future<Map<String, int>> _loadedSkinPortAssignments() async {
    final cached = _skinPortAssignments;
    if (cached != null) return cached;
    final loader = _loadSkinPortAssignments;
    var loaded = <String, int>{};
    if (loader != null) {
      try {
        loaded = _validSkinPortAssignments(await loader());
      } catch (e) {
        _log.warning('Failed to load skin port assignments', e);
      }
    }
    _skinPortAssignments = loaded;
    return loaded;
  }

  Map<String, int> _validSkinPortAssignments(Map<String, int> stored) {
    final valueCounts = <int, int>{};
    for (final port in stored.values) {
      valueCounts[port] = (valueCounts[port] ?? 0) + 1;
    }
    final rangeEnd = skinPortRangeStart + skinPortRangeSize;
    final valid = <String, int>{};
    for (final entry in stored.entries) {
      final port = entry.value;
      if (port < skinPortRangeStart ||
          port >= rangeEnd ||
          _reservedSkinPorts.contains(port) ||
          valueCounts[port] != 1) {
        _log.warning(
          'Dropping stored skin port $port for ${entry.key}: '
          'outside the skin port range or not unique',
        );
        continue;
      }
      valid[entry.key] = port;
    }
    return valid;
  }

  Future<HttpServer> _serveIdentifiedSkinPort(Handler handler, int port) async {
    final listenerId = newListenerIdentity();
    Future<Response> boundHandler(Request request) async {
      final response = await handler(request);
      return response.change(
        headers: {...response.headersAll, listenerIdentityHeader: listenerId},
      );
    }

    final server = await shelf_io.serve(boundHandler, '0.0.0.0', port);
    _listenerIds[server] = listenerId;
    return server;
  }

  Future<HttpServer?> _bindSkinPort(Handler handler, int port) async {
    try {
      return await _serveIdentifiedSkinPort(handler, port);
    } on SocketException catch (e) {
      _log.fine('Skin port $port unavailable: $e');
      return null;
    }
  }

  Future<HttpServer?> _bindAssignedSkinPort(Handler handler, int port) async {
    for (var attempt = 0; attempt < _skinPortBindAttempts; attempt++) {
      final server = await _bindSkinPort(handler, port);
      if (server != null) return server;
      if (attempt < _skinPortBindAttempts - 1) {
        await Future<void>.delayed(_skinPortBindRetryDelay);
      }
    }
    return null;
  }

  Future<HttpServer> _serveStable(Handler handler, String? identity) async {
    final assignments = await _loadedSkinPortAssignments();
    if (identity == null) {
      _log.warning('Skin has no identity; serving on a temporary port');
      return _serveTemporarySkinPort(handler, assignments);
    }
    if (!assignments.containsKey(identity)) {
      final legacyPath = legacySkinPathsProvider
          ?.call(identity)
          .where(assignments.containsKey)
          .firstOrNull;
      if (legacyPath != null) {
        assignments[identity] = assignments.remove(legacyPath)!;
        await _persistSkinPortAssignments(assignments);
      }
    }
    final assigned = assignments[identity];
    if (assigned != null) {
      await _closeAliasServer(assigned);
      final server = await _bindAssignedSkinPort(handler, assigned);
      if (server != null) return server;
      _log.severe(
        'Skin port $assigned for $identity is in use; '
        'serving this session on a temporary port',
      );
      return _serveTemporarySkinPort(handler, assignments);
    }

    final taken = assignments.values.toSet();
    final seed = _fnv1a(identity) % skinPortRangeSize;
    for (var offset = 0; offset < skinPortRangeSize; offset++) {
      final candidate =
          skinPortRangeStart + (seed + offset) % skinPortRangeSize;
      if (taken.contains(candidate) || _reservedSkinPorts.contains(candidate)) {
        continue;
      }
      final server = await _bindSkinPort(handler, candidate);
      if (server == null) continue;
      assignments[identity] = candidate;
      await _persistSkinPortAssignments(assignments);
      return server;
    }

    _log.severe('No free skin port for $identity; serving on a temporary port');
    return _serveTemporarySkinPort(handler, assignments);
  }

  Future<HttpServer> _serveTemporarySkinPort(
    Handler handler,
    Map<String, int> assignments,
  ) async {
    final avoid = {...assignments.values, ..._reservedSkinPorts};
    var server = await _serveIdentifiedSkinPort(handler, 0);
    for (
      var attempt = 1;
      attempt < _temporarySkinPortAttempts && avoid.contains(server.port);
      attempt++
    ) {
      await server.close(force: true);
      server = await _serveIdentifiedSkinPort(handler, 0);
    }
    if (avoid.contains(server.port)) {
      _log.severe(
        'Temporary skin port ${server.port} collides with an assigned port',
      );
    }
    return server;
  }

  Future<void> _persistSkinPortAssignments(Map<String, int> assignments) async {
    final saver = _saveSkinPortAssignments;
    if (saver == null) return;
    try {
      await saver(Map<String, int>.from(assignments));
    } catch (e) {
      _log.warning('Failed to persist skin port assignments', e);
    }
  }

  Handler _redirectHandler(int Function() targetPort) =>
      _hostAdmission((request) => _redirectResponse(request, targetPort()));

  Future<Response> _redirectResponse(Request request, int targetPort) async {
    final direct = directRequestHost(request);
    if (direct == null) return Response.notFound('Not found');
    final host = await _redirectHost(request, direct.host);
    if (host == null) return Response.notFound('Not found');
    final location = request.requestedUri.replace(
      scheme: 'http',
      host: host,
      port: targetPort,
    );
    return Response(
      HttpStatus.temporaryRedirect,
      headers: {
        HttpHeaders.locationHeader: location.toString(),
        HttpHeaders.cacheControlHeader: 'no-store',
      },
    );
  }

  Future<String?> _redirectHost(Request request, String host) async {
    if (host.toLowerCase() == 'localhost' || _isLoopbackHost(host)) {
      return host;
    }
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      final local = await _deviceAddresses();
      final matched = local.any((address) {
        if (_numericAddress(address) == null) return false;
        return InternetAddress.tryParse(address) == literal;
      });
      return matched ? host : null;
    }
    final local = await _deviceAddresses();
    final resolved = await _resolvedAddresses(host);
    final verified = local.contains(host) || resolved.any(local.contains);
    if (resolved.isNotEmpty && !verified) return null;
    final device = {for (final address in local) ?_numericAddress(address)};
    final named = <String>{};
    for (final address in resolved) {
      final numeric = _numericAddress(address);
      if (numeric != null && device.contains(numeric)) named.add(numeric);
    }
    final numeric = _canonicalNumericHost(
      request,
      named.isEmpty ? device : named,
    );
    if (verified) return numeric ?? host;
    return numeric;
  }

  String? _canonicalNumericHost(Request request, Set<String> candidates) {
    final info = request.context['shelf.io.connection_info'];
    if (info is! HttpConnectionInfo) return null;
    try {
      final peer = info.remoteAddress;
      return canonicalPageHost(peer: peer, addresses: candidates) ??
          onLinkPageHost(peer: peer, addresses: candidates);
    } catch (e) {
      _log.fine('Could not pick a numeric skin address: $e');
      return null;
    }
  }

  Future<void> _serveEntryPoint(
    int requestedPort, {
    bool Function()? isCancelled,
  }) async {
    final version = _lifecycleVersion;
    if (_entryServer != null &&
        _entryPort == requestedPort &&
        await _entryListenerServing(requestedPort)) {
      return;
    }
    if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) return;
    _entryPort = requestedPort;
    final closing = _entryServer;
    await closing?.close(force: true);
    final barrier = entryCloseBarrier;
    if (barrier != null) await barrier();
    if (identical(_entryServer, closing)) {
      _entryServer = null;
      _entryListenerId = null;
    }
    if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) return;
    final listenerId = newListenerIdentity();
    Future<Response> boundHandler(Request request) async {
      final response = await _redirectHandler(() => port)(request);
      return response.change(
        headers: {...response.headersAll, listenerIdentityHeader: listenerId},
      );
    }

    final server = await shelf_io.serve(boundHandler, '0.0.0.0', requestedPort);
    _listenerIds[server] = listenerId;
    if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
      await server.close(force: true);
      return;
    }
    _entryServer = server;
    _entryListenerId = listenerId;
    _entryPort = server.port;
    entryStartCount++;
  }

  Future<bool> _entryListenerServing(int entryPort) {
    final listenerId = _entryListenerId;
    if (listenerId == null || listenerId.isEmpty) return Future.value(false);
    return ListenerHealth.probe(
      Uri(scheme: 'http', host: '127.0.0.1', port: entryPort, path: '/'),
      expectedStatus: HttpStatus.temporaryRedirect,
      expectedLocation: Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: '/',
      ).toString(),
      expectedListenerId: listenerId,
    );
  }

  Future<void> _withPendingShutdown(Future<void> Function() shutdown) async {
    final pending = Completer<void>();
    _pendingShutdowns.add(pending);
    try {
      await shutdown();
      final barrier = servingShutdownBarrier;
      if (barrier != null) await barrier();
    } finally {
      _pendingShutdowns.remove(pending);
      if (!pending.isCompleted) pending.complete();
    }
  }

  Future<void> _awaitPendingShutdown() async {
    while (_pendingShutdowns.isNotEmpty) {
      final aggregate = Future.wait([
        for (final pending in _pendingShutdowns) pending.future,
      ]);
      pendingShutdownJoinObserver?.call(aggregate);
      await aggregate;
    }
  }

  Future<void> _closeAliasServer(int aliasPort) async {
    final server = _aliasServers.remove(aliasPort);
    await server?.close(force: true);
  }

  Future<void> _reconcileAliasServers({bool Function()? isCancelled}) async {
    final version = _lifecycleVersion;
    final assignments = await _loadedSkinPortAssignments();
    if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) return;
    final desired = {
      for (final entry in assignments.entries)
        if (entry.key != _activeSkinIdentity && entry.value != port)
          entry.value,
    };
    for (final aliasPort in _aliasServers.keys.toList()) {
      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        return;
      }
      if (!desired.contains(aliasPort)) await _closeAliasServer(aliasPort);
    }
    for (final aliasPort in desired) {
      if (_aliasServers.containsKey(aliasPort)) continue;
      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        return;
      }
      HttpServer? server;
      try {
        server = await _bindSkinPort(
          _redirectHandler(() => _entryPort),
          aliasPort,
        );
      } catch (e) {
        _log.warning('Failed to bind skin port alias $aliasPort', e);
      }
      if (server == null) {
        _log.warning('Failed to bind skin port alias $aliasPort');
        continue;
      }
      final barrier = aliasBindBarrier;
      if (barrier != null) await barrier();
      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        await server.close(force: true);
        return;
      }
      _aliasServers[aliasPort] = server;
    }
  }

  String serverIP() {
    _log.fine("server ip: ${_server?.address.address}");
    return Platform.isAndroid
        ? _server?.address.address ?? "localhost"
        : "localhost";
  }

  String deviceIp() {
    return _localIP ?? "";
  }

  String serverPath() {
    return _path;
  }

  @override
  SkinServingSelection observeServingSelection() {
    final override = skinOverride;
    final servedPath = _servedPath;
    if (_server == null || servedPath == null) {
      return SkinServingSelection.notServing(declaredOverride: override);
    }
    return SkinServingSelection.serving(
      declaredOverride: override,
      servedPath: servedPath,
    );
  }

  bool get isServing => _server != null;

  bool get hasActiveSkin => _path.isNotEmpty;

  Set<int> get browserOriginPorts => _server == null ? const {} : {port};

  Future<bool> checkHealth() async {
    final skinListenerId = _skinListenerId;
    final entryListenerId = _entryListenerId;
    if (_server == null ||
        _entryServer == null ||
        _path.isEmpty ||
        skinListenerId == null ||
        skinListenerId.isEmpty ||
        entryListenerId == null ||
        entryListenerId.isEmpty) {
      return false;
    }
    final skinHealthy = await ListenerHealth.probe(
      Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/'),
      expectedStatus: HttpStatus.ok,
      expectedListenerId: skinListenerId,
    );
    if (!skinHealthy) return false;
    return ListenerHealth.probe(
      Uri(scheme: 'http', host: '127.0.0.1', port: _entryPort, path: '/'),
      expectedStatus: HttpStatus.temporaryRedirect,
      expectedLocation: Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: '/',
      ).toString(),
      expectedListenerId: entryListenerId,
    );
  }

  Future<void> recover({bool Function()? isCancelled}) {
    final current = _recovery;
    if (current != null) return current;
    final recovery = _recoverInternal(isCancelled);
    _recovery = recovery.whenComplete(() => _recovery = null);
    return _recovery!;
  }

  Future<void> _recoverInternal(bool Function()? isCancelled) async {
    final version = _lifecycleVersion;
    final path = _path;
    final handler = _handler;
    final identity = _activeSkinIdentity;
    if (path.isEmpty || handler == null || _servingVersion != null) return;

    final previousSkin = _server;
    final previousEntry = _entryServer;
    final previousAliases = Map<int, HttpServer>.from(_aliasServers);
    try {
      final skinServer = _server;
      final skinListenerId = _skinListenerId;
      final skinHealthy =
          skinServer != null &&
          skinListenerId != null &&
          skinListenerId.isNotEmpty &&
          await ListenerHealth.probe(
            Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/'),
            expectedStatus: HttpStatus.ok,
            expectedListenerId: skinListenerId,
          );
      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        return;
      }
      if (!skinHealthy) {
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        final announced = _announcedServing;
        await skinServer?.close(force: true);
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        if (identical(_server, skinServer)) {
          _server = null;
          _servedPath = null;
          _announcedServing = null;
          if (announced != null && identical(announced.server, skinServer)) {
            _publishServerStopped(
              skinId: announced.skinId,
              stoppedPort: announced.port,
            );
          }
        }
        final replacement = await _serveStable(handler, identity);
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          await replacement.close(force: true);
          return;
        }
        _server = replacement;
        _servedPath = path;
        _skinListenerId = _listenerIds[replacement];
        port = replacement.port;
        _pendingRecoveryGeneration = (version: version, identity: identity);
      }

      final entryServer = _entryServer;
      final entryListenerId = _entryListenerId;
      final entryHealthy =
          entryServer != null &&
          entryListenerId != null &&
          entryListenerId.isNotEmpty &&
          await ListenerHealth.probe(
            Uri(scheme: 'http', host: '127.0.0.1', port: _entryPort, path: '/'),
            expectedStatus: HttpStatus.temporaryRedirect,
            expectedLocation: Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: port,
              path: '/',
            ).toString(),
            expectedListenerId: entryListenerId,
          );
      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        return;
      }
      if (!entryHealthy) {
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        await entryServer?.close(force: true);
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        if (identical(_entryServer, entryServer)) _entryServer = null;
        await _serveEntryPoint(_entryPort, isCancelled: isCancelled);
      }

      if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
        return;
      }
      if (_pendingRecoveryGeneration ==
          (version: version, identity: identity)) {
        await _reconcileAliasServers(isCancelled: isCancelled);
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        _pendingRecoveryGeneration = null;
        final skinId = _publicSkinId(path);
        _serveGeneration.value++;
        if (version != _lifecycleVersion || (isCancelled?.call() ?? false)) {
          return;
        }
        final serving = _server;
        if (serving != null) {
          _announcedServing = (server: serving, skinId: skinId, port: port);
        }
        _publishServerReady(skinId: skinId);
      }
    } finally {
      if ((isCancelled?.call() ?? false) && version == _lifecycleVersion) {
        final cancelledServers = <HttpServer>[];
        final pendingGeneration =
            _pendingRecoveryGeneration ==
            (version: version, identity: identity);
        if (pendingGeneration) _pendingRecoveryGeneration = null;
        final skin = _server;
        if (skin != null &&
            (!identical(skin, previousSkin) || pendingGeneration)) {
          _server = null;
          _servedPath = null;
          _announcedServing = null;
          cancelledServers.add(skin);
        }
        final entry = _entryServer;
        if (entry != null && !identical(entry, previousEntry)) {
          _entryServer = null;
          cancelledServers.add(entry);
        }
        for (final alias in _aliasServers.entries.toList()) {
          if (!identical(alias.value, previousAliases[alias.key])) {
            _aliasServers.remove(alias.key);
            cancelledServers.add(alias.value);
          }
        }
        for (final server in cancelledServers) {
          await server.close(force: true);
        }
      }
    }
  }

  @visibleForTesting
  Future<void> closeSkinListenerForTesting() async {
    final server = _server;
    await server?.close(force: true);
  }

  @visibleForTesting
  Future<void> closeEntryListenerForTesting() async {
    final server = _entryServer;
    await server?.close(force: true);
  }

  @visibleForTesting
  Future<void> closeListenersForTesting() async {
    await closeSkinListenerForTesting();
    await closeEntryListenerForTesting();
    final servers = _aliasServers.values.toList();
    _aliasServers.clear();
    for (final server in servers) {
      await server.close(force: true);
    }
  }

  /// The device's interface addresses, which LAN browser API requests, skin
  /// pages and the entry redirect wait on. The read is bounded by
  /// [_deviceAddressTimeout]; when it fails or stalls, the cached Wi-Fi
  /// address stands in.
  Future<List<String>> _deviceAddresses() async {
    try {
      return await _listLocalAddresses().timeout(_deviceAddressTimeout);
    } catch (e) {
      _log.fine('Failed to enumerate network interfaces: $e');
      return [?_localIP];
    }
  }

  Future<Set<String>> currentBrowserOriginAddresses() async => {
    for (final address in await _deviceAddresses()) ?_numericAddress(address),
  };

  String? _numericAddress(String address) {
    if (address.contains('%')) return null;
    return InternetAddress.tryParse(address)?.address;
  }

  Future<void> stopServing() async {
    final version = ++_lifecycleVersion;
    _pendingRecoveryGeneration = null;
    final server = _server;
    final entryServer = _entryServer;
    final aliasServers = _aliasServers.values.toList();
    final announced = _announcedServing;
    _aliasServers.clear();
    _server = null;
    _entryServer = null;
    _servedPath = null;
    _path = "";
    _activeSkinIdentity = null;
    _announcedServing = null;
    _skinListenerId = null;
    _entryListenerId = null;
    _handler = null;
    _servingVersion = null;
    if (server != null || entryServer != null || aliasServers.isNotEmpty) {
      _log.info('Stopping WebUI server on port $port');
      await _withPendingShutdown(() async {
        if (server != null) {
          await server.close(force: true);
          if (announced != null && identical(announced.server, server)) {
            _publishServerStopped(
              skinId: announced.skinId,
              stoppedPort: announced.port,
            );
          }
        }
        await entryServer?.close(force: true);
        for (final aliasServer in aliasServers) {
          await aliasServer.close(force: true);
        }
      });
      _log.info('WebUI server stopped');
    }
    _resolvedHosts.clear();
    if (version == _lifecycleVersion) _revokeSkinProxyToken();
  }
}
