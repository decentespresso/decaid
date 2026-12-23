import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:logging/logging.dart';

abstract class LocalMdnsResolver {
  Future<String?> resolve(String host);
}

class BonsoirHomeAssistantMdnsResolver implements LocalMdnsResolver {
  static const String serviceType = '_home-assistant._tcp';
  static const Duration defaultTimeout = Duration(seconds: 3);

  static final RegExp _ipv4Pattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  final Logger _log = Logger('BonsoirHomeAssistantMdnsResolver');
  final Duration timeout;
  final Map<String, Future<String?>> _inFlight = {};

  BonsoirHomeAssistantMdnsResolver({this.timeout = defaultTimeout});

  @override
  Future<String?> resolve(String host) {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return Future<String?>.value(null);
    final existing = _inFlight[normalized];
    if (existing != null) return existing;
    final pending = _discover(normalized).whenComplete(() {
      _inFlight.remove(normalized);
    });
    _inFlight[normalized] = pending;
    return pending;
  }

  Future<String?> _discover(String targetHost) async {
    final discovery = BonsoirDiscovery(type: serviceType);
    final completer = Completer<String?>();
    StreamSubscription<BonsoirDiscoveryEvent>? subscription;
    Timer? timer;
    String? fallbackIp;

    void finish(String? ip) {
      if (!completer.isCompleted) {
        completer.complete(ip);
      }
    }

    void inspectService(BonsoirService service, {required bool resolved}) {
      final ip = selectPreferredAddress(service.hostAddresses);
      if (ip == null) return;
      final serviceHost = service.hostname == null
          ? ''
          : normalizeHost(service.hostname!);
      if (serviceHost == targetHost || (resolved && serviceHost.isEmpty)) {
        finish(ip);
        return;
      }
      fallbackIp ??= ip;
    }

    try {
      await discovery.initialize();
      final events = discovery.eventStream;
      if (events == null) return null;
      subscription = events.listen(
        (event) {
          switch (event) {
            case BonsoirDiscoveryServiceFoundEvent():
              inspectService(event.service, resolved: false);
              if (!completer.isCompleted) {
                unawaited(event.service.resolve(discovery.serviceResolver));
              }
            case BonsoirDiscoveryServiceResolvedEvent():
              inspectService(event.service, resolved: true);
            case BonsoirDiscoveryServiceResolveFailedEvent():
              _log.fine(
                'Home Assistant mDNS resolve failed for ${event.service?.name}',
              );
            default:
              break;
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _log.warning('Home Assistant mDNS stream error', error, stackTrace);
          finish(fallbackIp);
        },
      );
      timer = Timer(timeout, () => finish(fallbackIp));
      await discovery.start();
      return await completer.future;
    } catch (error, stackTrace) {
      _log.warning(
        'Home Assistant mDNS lookup failed for $targetHost',
        error,
        stackTrace,
      );
      return fallbackIp;
    } finally {
      timer?.cancel();
      await subscription?.cancel();
      try {
        await discovery.stop();
      } catch (error) {
        _log.fine('Home Assistant mDNS stop failed', error);
      }
    }
  }

  static String normalizeHost(String host) {
    final trimmed = host.trim().toLowerCase();
    return trimmed.endsWith('.')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  static String? selectPreferredAddress(List<String> addresses) {
    for (final address in addresses) {
      if (_ipv4Pattern.hasMatch(address)) return address;
    }
    for (final address in addresses) {
      if (address.isNotEmpty) return address;
    }
    return null;
  }
}
