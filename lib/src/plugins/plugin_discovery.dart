import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

const maxPluginDiscoveryResults = 32;
const defaultPluginDiscoveryTimeout = Duration(seconds: 3);
const minPluginDiscoveryTimeout = Duration(milliseconds: 250);
const maxPluginDiscoveryTimeout = Duration(seconds: 10);
const pluginDiscoveryStopTimeout = Duration(seconds: 2);
const maxInFlightPluginDiscoveryResolutions = 8;

final _serviceTypePattern = RegExp(
  r'^_[A-Za-z0-9][A-Za-z0-9-]{0,62}\._(tcp|udp)$',
);

class PluginMdnsDeclaration {
  const PluginMdnsDeclaration({
    required this.serviceType,
    required this.namePrefix,
  });

  final String serviceType;
  final String namePrefix;

  Map<String, dynamic> toJson() => {
    'type': serviceType,
    'namePrefix': namePrefix,
  };
}

List<PluginMdnsDeclaration> parsePluginDiscovery(dynamic json) {
  if (json == null) return const [];
  if (json is! Map) {
    throw const FormatException('Plugin discovery must be an object');
  }
  if (!json.containsKey('mdns')) return const [];
  final mdns = json['mdns'];
  if (mdns is! List || mdns.isEmpty || mdns.length > 8) {
    throw const FormatException('Plugin mdns discovery must be 1-8 entries');
  }
  return List.unmodifiable(
    mdns.map((entry) {
      if (entry is! Map ||
          entry.length != 2 ||
          entry['type'] is! String ||
          !_serviceTypePattern.hasMatch(entry['type'] as String) ||
          entry['namePrefix'] is! String ||
          (entry['namePrefix'] as String).trim().isEmpty ||
          (entry['namePrefix'] as String).length > 63) {
        throw const FormatException('Invalid plugin mdns discovery entry');
      }
      return PluginMdnsDeclaration(
        serviceType: entry['type'] as String,
        namePrefix: entry['namePrefix'] as String,
      );
    }),
  );
}

typedef PluginDiscoveryRequest = ({
  String serviceType,
  List<String> namePrefixes,
  Duration timeout,
});

bool _sameServiceType(String left, String right) =>
    left.toLowerCase() == right.toLowerCase();

PluginDiscoveryRequest resolvePluginDiscoveryRequest(
  List<PluginMdnsDeclaration> declared,
  Object? options,
) {
  if (options is! Map) {
    throw const FormatException('discovery.browse needs an options object');
  }
  final serviceType = options.containsKey('serviceType')
      ? options['serviceType']
      : options['type'];
  if (serviceType is! String) {
    throw const FormatException(
      'serviceType is not declared in the manifest discovery.mdns',
    );
  }
  final matching = declared
      .where((entry) => _sameServiceType(entry.serviceType, serviceType))
      .toList();
  if (matching.isEmpty) {
    throw const FormatException(
      'serviceType is not declared in the manifest discovery.mdns',
    );
  }
  final prefixes = matching.map((entry) => entry.namePrefix);
  final requested = options['namePrefix'];
  if (requested != null && requested is! String) {
    throw const FormatException('namePrefix must be a string');
  }
  if (requested is String) {
    if (requested.trim().isEmpty) {
      throw const FormatException('namePrefix must not be empty');
    }
    if (!prefixes.any((prefix) => _startsWithIgnoreCase(requested, prefix))) {
      throw const FormatException(
        'namePrefix must start with a declared namePrefix for this serviceType',
      );
    }
  }
  final timeoutMs = options['timeoutMs'];
  if (timeoutMs != null && (timeoutMs is! num || !timeoutMs.isFinite)) {
    throw const FormatException('timeoutMs must be a number');
  }
  final timeout = timeoutMs == null
      ? defaultPluginDiscoveryTimeout
      : Duration(
          milliseconds: (timeoutMs as num).round().clamp(
            minPluginDiscoveryTimeout.inMilliseconds,
            maxPluginDiscoveryTimeout.inMilliseconds,
          ),
        );
  return (
    serviceType: matching.first.serviceType,
    namePrefixes: requested is String ? [requested] : prefixes.toList(),
    timeout: timeout,
  );
}

bool pluginDiscoveryNameMatches(String name, List<String> namePrefixes) =>
    namePrefixes.any((prefix) => _startsWithIgnoreCase(name, prefix));

bool _startsWithIgnoreCase(String value, String prefix) =>
    value.toLowerCase().startsWith(prefix.toLowerCase());

InternetAddress? _parseIpAddress(String address) {
  final scopeIndex = address.indexOf('%');
  final host = scopeIndex < 0 ? address : address.substring(0, scopeIndex);
  if (host.isEmpty) return null;
  return InternetAddress.tryParse(host);
}

bool _isIpv4Address(String address) =>
    _parseIpAddress(address)?.type == InternetAddressType.IPv4;

bool _isValidIpAddress(String address) => _parseIpAddress(address) != null;

class PluginMdnsService {
  const PluginMdnsService({
    required this.name,
    required this.host,
    required this.port,
    this.addresses = const [],
    this.txt = const {},
  });

  factory PluginMdnsService.fromBonsoir(BonsoirService service) {
    final addresses = [
      ...service.hostAddresses.where(_isIpv4Address),
      ...service.hostAddresses.where(
        (address) => !_isIpv4Address(address) && _isValidIpAddress(address),
      ),
    ];
    final hostname = service.hostname;
    final trimmedHostname = hostname != null && hostname.isNotEmpty
        ? (hostname.endsWith('.')
              ? hostname.substring(0, hostname.length - 1)
              : hostname)
        : '';
    return PluginMdnsService(
      name: service.name,
      host: trimmedHostname.isNotEmpty
          ? trimmedHostname
          : (addresses.isEmpty ? service.name : addresses.first),
      port: service.port,
      addresses: addresses,
      txt: Map.of(service.attributes),
    );
  }

  final String name;
  final String host;
  final int port;
  final List<String> addresses;
  final Map<String, String> txt;

  Map<String, dynamic> toJson() => {
    'name': name,
    'host': host,
    'port': port,
    'addresses': addresses,
    'txt': txt,
  };
}

typedef PluginMdnsBrowser = Future<List<PluginMdnsService>> Function(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
);

typedef PluginMdnsBrowseStarter = PluginMdnsBrowseSession Function(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
);

abstract interface class PluginMdnsBrowseSession {
  Future<List<PluginMdnsService>> get result;

  /// Whether native browsing resources are confirmed stopped.
  bool get shutdownConfirmed;

  Future<void> cancel();
}

class PluginDiscoveryTimeoutException implements Exception {
  const PluginDiscoveryTimeoutException();

  @override
  String toString() => 'Discovery timed out';
}

class PluginDiscoveryCancelledException implements Exception {
  const PluginDiscoveryCancelledException();

  @override
  String toString() => 'Discovery cancelled';
}

class PluginMdnsFutureBrowse implements PluginMdnsBrowseSession {
  PluginMdnsFutureBrowse(Future<List<PluginMdnsService>> future) {
    future.then(
      (value) {
        if (!_result.isCompleted) _result.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_result.isCompleted) _result.completeError(error, stackTrace);
      },
    );
  }

  final Completer<List<PluginMdnsService>> _result = Completer();

  @override
  Future<List<PluginMdnsService>> get result => _result.future;

  @override
  bool get shutdownConfirmed => true;

  @override
  Future<void> cancel() async {
    if (!_result.isCompleted) {
      _result.completeError(const PluginDiscoveryCancelledException());
    }
  }
}

PluginMdnsBrowseSession startBonsoirMdnsBrowse(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => _BonsoirMdnsBrowse(serviceType, timeout, accepts);

Future<List<PluginMdnsService>> browseMdnsWithBonsoir(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => startBonsoirMdnsBrowse(serviceType, timeout, accepts).result;

class _BonsoirMdnsBrowse implements PluginMdnsBrowseSession {
  _BonsoirMdnsBrowse(this.serviceType, this.timeout, this.accepts) {
    _result = _run();
  }

  final String serviceType;
  final Duration timeout;
  final bool Function(String name) accepts;
  late final Future<List<PluginMdnsService>> _result;
  final Completer<void> _timerDone = Completer<void>();
  final Completer<Object> _abort = Completer<Object>();
  final Completer<void> _cleanupDone = Completer<void>();
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _subscription;
  Timer? _timer;
  Future<void>? _stopOperation;
  Object? _stopFailure;
  StackTrace? _stopFailureStack;
  bool _shutdownConfirmed = false;
  bool _started = false;
  bool _cancelled = false;
  bool _closed = false;

  @override
  Future<List<PluginMdnsService>> get result => _result;

  @override
  bool get shutdownConfirmed => _shutdownConfirmed;

  void _abortWith(Object reason) {
    if (_abort.isCompleted) return;
    _abort.complete(reason);
  }

  Future<T> _race<T>(Future<T> operation) {
    final completer = Completer<T>();
    operation.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    _abort.future.then((reason) {
      if (!completer.isCompleted) {
        completer.completeError(
          reason is Exception ? reason : StateError('$reason'),
        );
      }
    });
    return completer.future;
  }

  Future<void> _stopNativeWithTimeout() async {
    final discovery = _discovery;
    if (discovery == null || _shutdownConfirmed) {
      _shutdownConfirmed = true;
      return;
    }
    var stop = _stopOperation;
    if (stop == null) {
      _stopFailure = null;
      _stopFailureStack = null;
      stop = _stopOperation = Future<void>.sync(discovery.stop);
    }
    try {
      await stop.timeout(pluginDiscoveryStopTimeout);
      _shutdownConfirmed = true;
      _stopOperation = null;
      _stopFailure = null;
      _stopFailureStack = null;
    } catch (error, stackTrace) {
      _stopFailure = error;
      _stopFailureStack = stackTrace;
      if (error is TimeoutException) {
        // Keep the pending stop future tracked. If it settles later, update
        // shutdown state instead of allowing a replacement browse to overlap.
        unawaited(
          stop.then(
            (_) {
              _shutdownConfirmed = true;
              if (identical(_stopOperation, stop)) _stopOperation = null;
              _stopFailure = null;
              _stopFailureStack = null;
            },
            onError: (Object error, StackTrace stackTrace) {
              if (identical(_stopOperation, stop)) _stopOperation = null;
              _stopFailure = error;
              _stopFailureStack = stackTrace;
            },
          ),
        );
      } else if (identical(_stopOperation, stop)) {
        // A rejected stop may be retried by a later cancel attempt.
        _stopOperation = null;
      }
    }
  }

  Future<List<PluginMdnsService>> _run() async {
    final resolved = <String, BonsoirService>{};
    final pendingResolves = ListQueue<BonsoirService>();
    final activeResolveNames = <String>{};
    var inFlightResolves = 0;

    int occupiedSlots() {
      var count = resolved.length;
      for (final name in activeResolveNames) {
        if (!resolved.containsKey(name)) count++;
      }
      return count;
    }

    void retainResolved(BonsoirService service) {
      if (resolved.containsKey(service.name)) {
        resolved[service.name] = service;
      } else if (activeResolveNames.contains(service.name) ||
          occupiedSlots() < maxPluginDiscoveryResults) {
        resolved[service.name] = service;
      }
    }

    late void Function() drainResolves;
    void resolveFinished(String name) {
      inFlightResolves--;
      activeResolveNames.remove(name);
      if (!_closed) drainResolves();
    }

    drainResolves = () {
      final discovery = _discovery;
      if (_closed || discovery == null) return;
      while (inFlightResolves < maxInFlightPluginDiscoveryResolutions &&
          pendingResolves.isNotEmpty) {
        final service = pendingResolves.removeFirst();
        final name = service.name;
        inFlightResolves++;
        Future<void> operation;
        try {
          operation = service.resolve(discovery.serviceResolver);
        } catch (_) {
          resolveFinished(name);
          continue;
        }
        unawaited(
          operation.then<void>(
            (_) => resolveFinished(name),
            onError: (Object _, StackTrace _) => resolveFinished(name),
          ),
        );
      }
    };

    try {
      _timer = Timer(timeout, () {
        if (_abort.isCompleted || _timerDone.isCompleted) return;
        if (!_started) {
          _abortWith(const PluginDiscoveryTimeoutException());
        } else {
          _timerDone.complete();
        }
      });
      final discovery = BonsoirDiscovery(type: serviceType);
      _discovery = discovery;
      await _race(discovery.initialize());
      if (_cancelled) throw const PluginDiscoveryCancelledException();
      final stream = discovery.eventStream;
      if (stream == null) {
        throw StateError('Bonsoir discovery did not expose an event stream');
      }
      _subscription = stream.listen((event) {
        switch (event) {
          case BonsoirDiscoveryServiceFoundEvent():
            final name = event.service.name;
            if (!accepts(name) ||
                resolved.containsKey(name) ||
                activeResolveNames.contains(name) ||
                occupiedSlots() >= maxPluginDiscoveryResults) {
              break;
            }
            activeResolveNames.add(name);
            pendingResolves.add(event.service);
            drainResolves();
          case BonsoirDiscoveryServiceResolvedEvent():
            if (accepts(event.service.name)) {
              retainResolved(event.service);
            }
          case BonsoirDiscoveryServiceUpdatedEvent():
            if (accepts(event.service.name)) {
              retainResolved(event.service);
            }
          case BonsoirDiscoveryServiceLostEvent():
            final lostName = event.service.name;
            resolved.remove(lostName);
            if (pendingResolves.any((service) => service.name == lostName)) {
              pendingResolves.removeWhere(
                (service) => service.name == lostName,
              );
              activeResolveNames.remove(lostName);
            }
          default:
        }
      });
      await _race(discovery.start());
      if (_cancelled) throw const PluginDiscoveryCancelledException();
      _started = true;
      await _race(_timerDone.future);
      if (_cancelled) throw const PluginDiscoveryCancelledException();
      return resolved.values.map(PluginMdnsService.fromBonsoir).toList();
    } finally {
      _closed = true;
      pendingResolves.clear();
      _timer?.cancel();
      final subscription = _subscription;
      _subscription = null;
      try {
        await subscription?.cancel();
      } catch (_) {}
      await _stopNativeWithTimeout();
      if (!_cleanupDone.isCompleted) _cleanupDone.complete();
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _abortWith(const PluginDiscoveryCancelledException());
    await _cleanupDone.future;
    if (!_shutdownConfirmed && _stopOperation == null) {
      await _stopNativeWithTimeout();
    }
    if (!_shutdownConfirmed) {
      final failure = _stopFailure;
      if (failure != null && failure is! TimeoutException) {
        Error.throwWithStackTrace(
          failure,
          _stopFailureStack ?? StackTrace.current,
        );
      }
      throw TimeoutException(
        'Discovery shutdown was not confirmed',
        pluginDiscoveryStopTimeout,
      );
    }
  }
}
