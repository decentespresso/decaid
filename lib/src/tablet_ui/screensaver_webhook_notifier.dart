import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/network/local_mdns_resolver.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';

class ScreensaverWebhookNotifier {
  static const Duration defaultTimeout = Duration(seconds: 3);

  final Logger _log = Logger('ScreensaverWebhookNotifier');
  final TabletDisplayController _display;
  final SettingsController settings;
  final http.Client _client;
  final bool _ownsClient;
  final LocalMdnsResolver _mdnsResolver;
  final Duration timeout;

  final Map<String, String> _resolvedHosts = {};
  TabletDisplayMode? _lastMode;
  Future<void> _pending = Future<void>.value();
  bool _disposed = false;

  ScreensaverWebhookNotifier({
    required TabletDisplayController display,
    required this.settings,
    http.Client? httpClient,
    LocalMdnsResolver? mdnsResolver,
    this.timeout = defaultTimeout,
  }) : _display = display,
       _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _mdnsResolver = mdnsResolver ?? BonsoirHomeAssistantMdnsResolver(),
       _lastMode = display.isAttached ? display.mode : null {
    _display.addListener(_onDisplayChanged);
  }

  Future<void> get settled => _pending;

  static bool isLocalHost(String host) => host.toLowerCase().endsWith('.local');

  void _onDisplayChanged() {
    if (_disposed) return;
    if (!_display.isAttached) {
      _lastMode = null;
      return;
    }
    final previous = _lastMode;
    final current = _display.mode;
    _lastMode = current;
    if (previous == null) return;

    final wasPhotoFrame = previous == TabletDisplayMode.photoFrame;
    final isPhotoFrame = current == TabletDisplayMode.photoFrame;
    if (wasPhotoFrame == isPhotoFrame) return;

    final uri = _parseConfiguredUri();
    if (uri == null) return;

    final payload = jsonEncode({
      'active': !isPhotoFrame,
      'mode': current.wireName,
    });
    _pending = _pending.then((_) => _deliver(uri, payload)).catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _log.warning('Screensaver webhook delivery failed', error, stackTrace);
    });
  }

  Uri? _parseConfiguredUri() {
    final raw = settings.homeAssistantScreensaverWebhookUrl.trim();
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      _log.warning('Ignoring invalid screensaver webhook URL: $raw');
      return null;
    }
    return uri;
  }

  Future<void> _deliver(Uri uri, String payload) async {
    if (_disposed) return;
    if (!isLocalHost(uri.host)) {
      await _postSwallowingErrors(uri, payload);
      return;
    }

    final hostKey = uri.host.toLowerCase();
    final cachedIp = _resolvedHosts[hostKey];
    if (cachedIp != null) {
      await _deliverWithCachedIp(uri, hostKey, cachedIp, payload);
      return;
    }

    try {
      await _post(uri, payload);
    } catch (error) {
      _log.fine(
        'Direct POST to $uri failed; resolving $hostKey via mDNS',
        error,
      );
      await _resolveAndPost(uri, hostKey, payload);
    }
  }

  Future<void> _deliverWithCachedIp(
    Uri uri,
    String hostKey,
    String cachedIp,
    String payload,
  ) async {
    try {
      await _post(uri.replace(host: cachedIp), payload);
    } catch (error) {
      _log.fine(
        'Cached IP $cachedIp failed for $hostKey; invalidating and re-resolving',
        error,
      );
      _resolvedHosts.remove(hostKey);
      await _resolveAndPost(uri, hostKey, payload);
    }
  }

  Future<void> _resolveAndPost(Uri uri, String hostKey, String payload) async {
    final resolvedIp = await _resolveHost(hostKey);
    if (resolvedIp == null || _disposed) return;
    _resolvedHosts[hostKey] = resolvedIp;
    try {
      await _post(uri.replace(host: resolvedIp), payload);
    } catch (error, stackTrace) {
      _resolvedHosts.remove(hostKey);
      _log.warning(
        'Screensaver webhook POST failed for $hostKey ($resolvedIp)',
        error,
        stackTrace,
      );
    }
  }

  Future<String?> _resolveHost(String hostKey) async {
    try {
      final ip = await _mdnsResolver.resolve(hostKey);
      if (ip == null || ip.trim().isEmpty) {
        _log.warning('Could not resolve $hostKey via mDNS');
        return null;
      }
      return ip.trim();
    } catch (error, stackTrace) {
      _log.warning('mDNS resolution failed for $hostKey', error, stackTrace);
      return null;
    }
  }

  Future<void> _postSwallowingErrors(Uri uri, String payload) async {
    try {
      await _post(uri, payload);
    } catch (error, stackTrace) {
      _log.warning(
        'Screensaver webhook POST failed for $uri',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _post(Uri uri, String payload) async {
    final response = await _client
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: payload,
        )
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _log.warning(
        'Screensaver webhook $uri returned HTTP ${response.statusCode}',
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _display.removeListener(_onDisplayChanged);
    if (_ownsClient) {
      _client.close();
    }
  }
}
