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
const maxPluginDiscoveryResolutionTombstones = 64;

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
    serviceType: matching.first.serviceType.toLowerCase(),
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

bool _isCompleteMdnsService(BonsoirService service) {
  final hostname = service.hostname?.trim();
  return service.port > 0 &&
      (service.hostAddresses.any(_isValidIpAddress) ||
          (hostname != null && hostname.isNotEmpty));
}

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

  /// Extra time the manager should allow after the requested browse timeout
  /// for bounded native shutdown confirmation.
  Duration get shutdownTimeoutGrace;

  Future<void> cancel();

  /// Releases observation resources when the owner abandons this session.
  Future<void> abandon();

  /// Number of tracked resolution tombstones; exposed for regression tests.
  int get debugTrackedResolutionStateCount;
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
  Duration get shutdownTimeoutGrace => const Duration(seconds: 1);

  @override
  Future<void> cancel() async {
    if (!_result.isCompleted) {
      _result.completeError(const PluginDiscoveryCancelledException());
    }
  }

  @override
  Future<void> abandon() => cancel();

  @override
  int get debugTrackedResolutionStateCount => 0;
}

PluginMdnsBrowseSession startBonsoirMdnsBrowse(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts, {
  bool? stopAckConfirmsAfterTimeout,
  Duration? stopTimeout,
}) => _BonsoirMdnsBrowse(
  serviceType,
  timeout,
  accepts,
  stopAckConfirmsAfterTimeout:
      stopAckConfirmsAfterTimeout ?? (Platform.isMacOS || Platform.isIOS),
  stopTimeout: stopTimeout ?? pluginDiscoveryStopTimeout,
);

Future<List<PluginMdnsService>> browseMdnsWithBonsoir(
  String serviceType,
  Duration timeout,
  bool Function(String name) accepts,
) => startBonsoirMdnsBrowse(serviceType, timeout, accepts).result;

class _NativeResolutionAttempt {
  _NativeResolutionAttempt(this.name);

  final String name;
  bool released = false;
  bool lost = false;
}

class _PrunedResolutionTombstones {
  _PrunedResolutionTombstones(this.count);

  int count;
}

class _BonsoirMdnsBrowse implements PluginMdnsBrowseSession {
  _BonsoirMdnsBrowse(
    String serviceType,
    this.timeout,
    this.accepts, {
    required this.stopAckConfirmsAfterTimeout,
    required this.stopTimeout,
  }) : serviceType = serviceType.toLowerCase() {
    _result = _run();
  }

  final String serviceType;
  final Duration timeout;
  final bool Function(String name) accepts;
  // bonsoir_darwin's dispose() only cancels the browser in .setup/.ready.
  // A permission-denied browser can sit in .waiting and never emit stopped,
  // even though stop() acknowledged disposal, so Apple relies on a bounded
  // fallback instead of holding the plugin busy forever.
  final bool stopAckConfirmsAfterTimeout;
  final Duration stopTimeout;
  late final Future<List<PluginMdnsService>> _result;
  final Completer<void> _timerDone = Completer<void>();
  final Completer<Object> _abort = Completer<Object>();
  final Completer<void> _cleanupDone = Completer<void>();
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _subscription;
  Future<void>? _cancelSubscriptionOperation;
  Timer? _timer;
  Future<void>? _stopOperation;
  bool _stopAcknowledged = false;
  Timer? _stopConfirmationFallback;
  Completer<void>? _stopAckSignal;
  Completer<void>? _nativeStopSignal;
  bool _nativeStopped = false;
  bool _streamClosed = false;
  bool _abandoned = false;
  Object? _nativeStopError;
  StackTrace? _nativeStopErrorStack;
  Object? _terminalStreamError;
  StackTrace? _terminalStreamErrorStack;
  Object? _stopFailure;
  StackTrace? _stopFailureStack;
  bool _shutdownConfirmed = false;
  bool _started = false;
  bool _cancelled = false;
  bool _closed = false;
  int _debugTrackedResolutionStateCount = 0;

  @override
  Future<List<PluginMdnsService>> get result => _result;

  @override
  Duration get shutdownTimeoutGrace =>
      (stopAckConfirmsAfterTimeout ? stopTimeout * 2 : stopTimeout) +
      const Duration(seconds: 1);

  @override
  bool get shutdownConfirmed => _shutdownConfirmed;

  @override
  int get debugTrackedResolutionStateCount => _debugTrackedResolutionStateCount;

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

  Future<void> _cancelSubscription() {
    final existing = _cancelSubscriptionOperation;
    if (existing != null) return existing;
    final subscription = _subscription;
    _subscription = null;
    final operation = () async {
      try {
        await subscription?.cancel();
      } catch (_) {}
    }();
    _cancelSubscriptionOperation = operation;
    return operation;
  }

  void _notifyNativeStopChanged() {
    final signal = _nativeStopSignal;
    if (signal != null && !signal.isCompleted) signal.complete();
  }

  void _cancelStopConfirmationFallback() {
    _stopConfirmationFallback?.cancel();
    _stopConfirmationFallback = null;
  }

  bool _tryConfirmAcknowledgedStop() {
    if (!stopAckConfirmsAfterTimeout ||
        !_stopAcknowledged ||
        _abandoned ||
        _nativeStopped ||
        _shutdownConfirmed ||
        _streamClosed ||
        _nativeStopError != null ||
        _terminalStreamError != null) {
      return false;
    }
    _cancelStopConfirmationFallback();
    _nativeStopped = true;
    _shutdownConfirmed = true;
    _notifyNativeStopChanged();
    return true;
  }

  void _handleNativeStopped() {
    if (_abandoned || _shutdownConfirmed) return;
    _cancelStopConfirmationFallback();
    _nativeStopped = true;
    _notifyNativeStopChanged();
  }

  void _handleDiscoveryStreamError(Object error, StackTrace stackTrace) {
    if (_abandoned || _shutdownConfirmed) return;
    if (_stopOperation != null) {
      _nativeStopError = error;
      _nativeStopErrorStack = stackTrace;
      _notifyNativeStopChanged();
      return;
    }
    _terminalStreamError = error;
    _terminalStreamErrorStack = stackTrace;
    if (!_closed && !_abort.isCompleted) {
      _abortWith(error);
    }
  }

  void _handleDiscoveryStreamDone() {
    if (_abandoned || _shutdownConfirmed || _nativeStopped) return;
    final error = StateError(
      'Discovery event stream closed before shutdown was confirmed',
    );
    _streamClosed = true;
    if (_stopOperation != null) {
      _nativeStopError ??= error;
      _nativeStopErrorStack ??= StackTrace.current;
      _notifyNativeStopChanged();
      return;
    }
    _terminalStreamError ??= error;
    _terminalStreamErrorStack ??= StackTrace.current;
    if (!_closed && !_abort.isCompleted) {
      _abortWith(error);
    }
  }

  Future<void> _stopNativeWithTimeout() async {
    if (_abandoned) {
      await _cancelSubscription();
      return;
    }
    final discovery = _discovery;
    if (discovery == null || _shutdownConfirmed) {
      _shutdownConfirmed = true;
      await _cancelSubscription();
      return;
    }
    var stop = _stopOperation;
    if (stop == null) {
      _cancelStopConfirmationFallback();
      _stopFailure = null;
      _stopFailureStack = null;
      _nativeStopError = null;
      _nativeStopErrorStack = null;
      final signal = _nativeStopSignal = Completer<void>();
      final ackSignal = _stopAckSignal = Completer<void>();
      _stopAcknowledged = false;
      final ack = Future<void>.sync(discovery.stop);
      stop = _stopOperation = () async {
        await ack;
        _stopAcknowledged = true;
        if (!ackSignal.isCompleted) ackSignal.complete();
        if (_abandoned) throw const PluginDiscoveryCancelledException();
        if (stopAckConfirmsAfterTimeout) {
          // bonsoir_darwin can acknowledge dispose while NWBrowser is in
          // .waiting and never emit a stopped event. Start the bounded
          // confirmation window as soon as ownership was acknowledged.
          _cancelStopConfirmationFallback();
          _stopConfirmationFallback = Timer(stopTimeout, () {
            _stopConfirmationFallback = null;
            _tryConfirmAcknowledgedStop();
          });
        }
        while (!_nativeStopped) {
          if (_abandoned) throw const PluginDiscoveryCancelledException();
          final failure = _nativeStopError ?? _terminalStreamError;
          if (failure != null) {
            Error.throwWithStackTrace(
              failure,
              _nativeStopErrorStack ??
                  _terminalStreamErrorStack ??
                  StackTrace.current,
            );
          }
          if (_streamClosed) {
            throw StateError(
              'Discovery event stream closed before shutdown was confirmed',
            );
          }
          if (_subscription == null) return;
          await signal.future;
        }
        if (_abandoned) throw const PluginDiscoveryCancelledException();
      }();
    }
    try {
      if (stopAckConfirmsAfterTimeout) {
        // Bound the acknowledgement wait, then let the post-ack fallback timer
        // bound the remaining confirmation window. A late acknowledgement must
        // still receive its full bounded window before fallback confirmation.
        if (!_stopAcknowledged) {
          final ackSignal = _stopAckSignal;
          if (ackSignal == null) {
            throw StateError('Discovery stop acknowledgement was not tracked');
          }
          await Future.any<void>([ackSignal.future, stop]).timeout(stopTimeout);
        }
        await stop;
      } else {
        await stop.timeout(stopTimeout);
      }
      if (_abandoned) throw const PluginDiscoveryCancelledException();
      _shutdownConfirmed = true;
      _cancelStopConfirmationFallback();
      _stopOperation = null;
      _nativeStopSignal = null;
      _stopFailure = null;
      _stopFailureStack = null;
      _nativeStopError = null;
      _nativeStopErrorStack = null;
      await _cancelSubscription();
    } catch (error, stackTrace) {
      _stopFailure = error;
      _stopFailureStack = stackTrace;
      if (error is TimeoutException) {
        // Keep the pending stop confirmation tracked until the native stopped
        // callback or failure arrives.
        unawaited(
          stop.then(
            (_) async {
              if (_abandoned) {
                _cancelStopConfirmationFallback();
                if (identical(_stopOperation, stop)) {
                  _stopOperation = null;
                  _nativeStopSignal = null;
                }
                await _cancelSubscription();
                return;
              }
              _shutdownConfirmed = true;
              _cancelStopConfirmationFallback();
              if (identical(_stopOperation, stop)) {
                _stopOperation = null;
                _nativeStopSignal = null;
                _stopAckSignal = null;
              }
              _stopFailure = null;
              _stopFailureStack = null;
              _nativeStopError = null;
              _nativeStopErrorStack = null;
              await _cancelSubscription();
            },
            onError: (Object error, StackTrace stackTrace) {
              if (identical(_stopOperation, stop)) {
                _cancelStopConfirmationFallback();
                _stopOperation = null;
                _nativeStopSignal = null;
              }
              _stopFailure = error;
              _stopFailureStack = stackTrace;
            },
          ),
        );
      } else if (identical(_stopOperation, stop)) {
        // A rejected stop may be retried by a later cancel attempt.
        _cancelStopConfirmationFallback();
        _stopOperation = null;
        _nativeStopSignal = null;
      }
    }
  }

  Future<List<PluginMdnsService>> _run() async {
    final resolved = <String, BonsoirService>{};
    final pendingResolves = ListQueue<BonsoirService>();
    final activeResolveNames = <String>{};
    final inFlightResolveSet = <String>{};
    final nativeAttempts = ListQueue<Object>();
    final lostResolveNames = <String>{};
    final pendingTxtUpdates = <String, Map<String, String>>{};
    var releasedAttemptCount = 0;
    var resolutionAborted = false;

    void updateResolutionStateCount() {
      _debugTrackedResolutionStateCount =
          nativeAttempts.length + lostResolveNames.length;
    }

    int occupiedSlots() {
      var count = resolved.length;
      for (final name in activeResolveNames) {
        if (!resolved.containsKey(name)) count++;
      }
      return count;
    }

    int nativeRequestCount() {
      var count = 0;
      for (final entry in nativeAttempts) {
        if (entry is _NativeResolutionAttempt) {
          count++;
        } else if (entry is _PrunedResolutionTombstones) {
          count += entry.count;
        }
      }
      return count;
    }

    int liveAttemptCount() {
      var count = 0;
      for (final entry in nativeAttempts) {
        if (entry is _NativeResolutionAttempt && !entry.released) count++;
      }
      return count;
    }

    void recordPendingTxt(String name, Map<String, String> attributes) {
      pendingTxtUpdates.remove(name);
      pendingTxtUpdates[name] = Map.of(attributes);
      while (pendingTxtUpdates.length > maxPluginDiscoveryResults) {
        pendingTxtUpdates.remove(pendingTxtUpdates.keys.first);
      }
    }

    void retainResolved(BonsoirService service) {
      if (lostResolveNames.contains(service.name) ||
          !_isCompleteMdnsService(service)) {
        return;
      }
      final pending = pendingTxtUpdates.remove(service.name);
      // A complete update that arrived while resolution was in flight is at
      // least as fresh as the resolver outcome. Never let the older outcome
      // overwrite that endpoint or its TXT record.
      if (resolved.containsKey(service.name)) return;
      final effective = pending == null
          ? service
          : service.copyWith(attributes: Map.of(pending));
      if (activeResolveNames.contains(service.name) ||
          occupiedSlots() < maxPluginDiscoveryResults) {
        resolved[service.name] = effective;
      }
    }

    void handleServiceUpdated(BonsoirService update) {
      if (!_sameServiceType(update.type, serviceType)) return;
      final name = update.name;
      if (!accepts(name) || lostResolveNames.contains(name)) return;
      final existing = resolved[name];
      final complete = _isCompleteMdnsService(update);
      if (existing != null) {
        if (complete) {
          pendingTxtUpdates.remove(name);
          resolved[name] = update;
        } else {
          resolved[name] = existing.copyWith(
            attributes: Map.of(update.attributes),
          );
        }
        return;
      }
      if (!complete) {
        if (activeResolveNames.contains(name)) {
          recordPendingTxt(name, update.attributes);
        }
        return;
      }
      // Complete updates carry the full current endpoint and TXT record, so
      // discard any older TXT-only snapshot instead of merging deleted keys.
      pendingTxtUpdates.remove(name);
      if (activeResolveNames.contains(name) ||
          occupiedSlots() < maxPluginDiscoveryResults) {
        resolved[name] = update;
      }
    }

    late void Function() drainResolves;
    bool releaseInFlight(String name) {
      if (!inFlightResolveSet.remove(name)) return false;
      activeResolveNames.remove(name);
      return true;
    }

    void resolveFinished(String name) {
      if (releaseInFlight(name) && !_closed && !resolutionAborted) {
        drainResolves();
      }
    }

    void appendTombstones(ListQueue<Object> queue, int count) {
      if (count <= 0) return;
      if (queue.isNotEmpty && queue.last is _PrunedResolutionTombstones) {
        (queue.last as _PrunedResolutionTombstones).count += count;
      } else {
        queue.add(_PrunedResolutionTombstones(count));
      }
    }

    void pruneReleasedAttempts() {
      while (releasedAttemptCount > maxPluginDiscoveryResolutionTombstones) {
        _NativeResolutionAttempt? victim;
        for (final entry in nativeAttempts) {
          if (entry is _NativeResolutionAttempt && entry.released) {
            victim = entry;
            break;
          }
        }
        if (victim == null) {
          releasedAttemptCount = 0;
          break;
        }
        final rebuilt = ListQueue<Object>();
        var replaced = false;
        for (final entry in nativeAttempts) {
          if (!replaced && identical(entry, victim)) {
            appendTombstones(rebuilt, 1);
            replaced = true;
          } else if (entry is _PrunedResolutionTombstones) {
            appendTombstones(rebuilt, entry.count);
          } else {
            rebuilt.add(entry);
          }
        }
        nativeAttempts
          ..clear()
          ..addAll(rebuilt);
        releasedAttemptCount--;
      }
    }

    void recordLostName(String name) {
      lostResolveNames.remove(name);
      lostResolveNames.add(name);
      while (lostResolveNames.length > maxPluginDiscoveryResolutionTombstones) {
        lostResolveNames.remove(lostResolveNames.first);
      }
    }

    bool hasReleasedAttemptNamed(String name) => nativeAttempts.any(
      (entry) =>
          entry is _NativeResolutionAttempt &&
          entry.name == name &&
          entry.released,
    );

    _NativeResolutionAttempt? takeLiveAttempt(String name) {
      for (final entry in nativeAttempts) {
        if (entry is _NativeResolutionAttempt &&
            entry.name == name &&
            !entry.released) {
          nativeAttempts.remove(entry);
          updateResolutionStateCount();
          return entry;
        }
      }
      return null;
    }

    bool consumeSentinelTombstone() {
      _PrunedResolutionTombstones? sentinel;
      for (final entry in nativeAttempts) {
        if (entry is _PrunedResolutionTombstones && entry.count > 0) {
          sentinel = entry;
          break;
        }
      }
      if (sentinel == null) return false;
      sentinel.count--;
      if (sentinel.count <= 0) nativeAttempts.remove(sentinel);
      return true;
    }

    bool takeReleasedTombstone(String name) {
      _NativeResolutionAttempt? named;
      for (final entry in nativeAttempts) {
        if (entry is _NativeResolutionAttempt &&
            entry.name == name &&
            entry.released) {
          named = entry;
          break;
        }
      }
      if (named != null) {
        nativeAttempts.remove(named);
        releasedAttemptCount--;
        updateResolutionStateCount();
        return true;
      }
      if (consumeSentinelTombstone()) {
        updateResolutionStateCount();
        return true;
      }
      return false;
    }

    void releaseAttempt(_NativeResolutionAttempt attempt, {bool lost = false}) {
      if (!attempt.released) {
        attempt.released = true;
        releasedAttemptCount++;
      }
      if (lost) attempt.lost = true;
      resolveFinished(attempt.name);
      pruneReleasedAttempts();
      updateResolutionStateCount();
    }

    void rejectAttempt(_NativeResolutionAttempt attempt) {
      var freedNativeSlot = false;
      final removed = nativeAttempts.remove(attempt);
      if (removed) {
        if (attempt.released) releasedAttemptCount--;
        freedNativeSlot = true;
      } else if (attempt.released && consumeSentinelTombstone()) {
        freedNativeSlot = true;
      }
      final wasReleased = attempt.released;
      attempt.released = true;
      // Only a failed live attempt owns the pending TXT metadata. A late
      // rejection from an older released attempt must not clear metadata for
      // a newer same-name resolution queued behind its tombstone.
      if (!wasReleased) pendingTxtUpdates.remove(attempt.name);
      resolveFinished(attempt.name);
      updateResolutionStateCount();
      if (freedNativeSlot && !_closed && !resolutionAborted) {
        drainResolves();
      }
    }

    drainResolves = () {
      final discovery = _discovery;
      if (_closed || resolutionAborted || discovery == null) return;
      while (nativeRequestCount() < maxInFlightPluginDiscoveryResolutions &&
          pendingResolves.isNotEmpty) {
        BonsoirService? nextService;
        for (final candidate in pendingResolves) {
          if (!hasReleasedAttemptNamed(candidate.name)) {
            nextService = candidate;
            break;
          }
        }
        if (nextService == null) break;
        pendingResolves.remove(nextService);
        final service = nextService;
        final name = service.name;
        inFlightResolveSet.add(name);
        final awaitsNativeOutcome = service.hostAddresses.isEmpty;
        _NativeResolutionAttempt? attempt;
        if (awaitsNativeOutcome) {
          attempt = _NativeResolutionAttempt(name);
          nativeAttempts.add(attempt);
          updateResolutionStateCount();
        }
        Future<void> operation;
        try {
          operation = service.resolve(discovery.serviceResolver);
        } catch (_) {
          if (attempt != null) {
            rejectAttempt(attempt);
          } else {
            pendingTxtUpdates.remove(name);
            resolveFinished(name);
          }
          continue;
        }
        unawaited(
          operation.then<void>(
            (_) {
              if (!awaitsNativeOutcome) {
                retainResolved(service);
                resolveFinished(name);
              }
            },
            onError: (Object _, StackTrace _) {
              if (attempt != null) {
                rejectAttempt(attempt);
              } else {
                pendingTxtUpdates.remove(name);
                resolveFinished(name);
              }
            },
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
      _subscription = stream.listen(
        (event) {
          switch (event) {
            case BonsoirDiscoveryStoppedEvent():
              _handleNativeStopped();
            case BonsoirDiscoveryServiceFoundEvent():
              if (_closed || resolutionAborted) break;
              if (!_sameServiceType(event.service.type, serviceType)) break;
              final name = event.service.name;
              if (!accepts(name) ||
                  resolved.containsKey(name) ||
                  activeResolveNames.contains(name) ||
                  occupiedSlots() >= maxPluginDiscoveryResults) {
                break;
              }
              lostResolveNames.remove(name);
              pendingTxtUpdates.remove(name);
              updateResolutionStateCount();
              activeResolveNames.add(name);
              pendingResolves.add(event.service);
              drainResolves();
            case BonsoirDiscoveryServiceResolvedEvent():
              if (_closed || resolutionAborted) break;
              if (!_sameServiceType(event.service.type, serviceType)) break;
              final name = event.service.name;
              if (!accepts(name)) break;
              final attempt = takeLiveAttempt(name);
              final wasLost = lostResolveNames.contains(name);
              if (attempt != null) {
                resolveFinished(name);
                if (!wasLost) {
                  retainResolved(event.service);
                }
              } else {
                final consumedTombstone = takeReleasedTombstone(name);
                if (!wasLost &&
                    !consumedTombstone &&
                    !resolved.containsKey(name)) {
                  retainResolved(event.service);
                }
                if (consumedTombstone && !_closed && !resolutionAborted) {
                  drainResolves();
                }
              }
            case BonsoirDiscoveryServiceResolveFailedEvent():
              if (_closed || resolutionAborted) break;
              if (nativeAttempts.isEmpty) break;
              final liveCount = liveAttemptCount();
              final tombstoneCount = nativeRequestCount() - liveCount;
              if (liveCount == 0) {
                final entry = nativeAttempts.removeFirst();
                if (entry is _PrunedResolutionTombstones) {
                  entry.count--;
                  if (entry.count > 0) nativeAttempts.addFirst(entry);
                } else if (entry is _NativeResolutionAttempt) {
                  // liveCount == 0 means this entry was already released by
                  // Lost; its pending TXT metadata was cleared then and a
                  // newer same-name attempt may own pendingTxtUpdates now.
                  if (entry.released) {
                    releasedAttemptCount--;
                  } else {
                    pendingTxtUpdates.remove(entry.name);
                    resolveFinished(entry.name);
                  }
                }
                updateResolutionStateCount();
                if (!_closed && !resolutionAborted) drainResolves();
              } else if (liveCount == 1 && tombstoneCount == 0) {
                final entry = nativeAttempts.removeFirst();
                if (entry is _NativeResolutionAttempt && !entry.released) {
                  updateResolutionStateCount();
                  pendingTxtUpdates.remove(entry.name);
                  resolveFinished(entry.name);
                } else {
                  updateResolutionStateCount();
                }
              } else {
                resolutionAborted = true;
                pendingResolves.clear();
                pendingTxtUpdates.clear();
                _abortWith(
                  StateError('Ambiguous plugin discovery resolution failure'),
                );
              }
            case BonsoirDiscoveryServiceUpdatedEvent():
              if (_closed || resolutionAborted) break;
              handleServiceUpdated(event.service);
            case BonsoirDiscoveryServiceLostEvent():
              if (_closed || resolutionAborted) break;
              if (!_sameServiceType(event.service.type, serviceType)) break;
              final lostName = event.service.name;
              if (!accepts(lostName)) break;
              recordLostName(lostName);
              resolved.remove(lostName);
              pendingTxtUpdates.remove(lostName);
              if (pendingResolves.any((service) => service.name == lostName)) {
                pendingResolves.removeWhere(
                  (service) => service.name == lostName,
                );
                activeResolveNames.remove(lostName);
              } else if (inFlightResolveSet.contains(lostName)) {
                _NativeResolutionAttempt? liveAttempt;
                for (final entry in nativeAttempts) {
                  if (entry is _NativeResolutionAttempt &&
                      entry.name == lostName &&
                      !entry.released) {
                    liveAttempt = entry;
                    break;
                  }
                }
                if (liveAttempt != null) {
                  releaseAttempt(liveAttempt, lost: true);
                } else {
                  resolveFinished(lostName);
                }
              } else {
                for (final entry in nativeAttempts) {
                  if (entry is _NativeResolutionAttempt &&
                      entry.name == lostName &&
                      !entry.lost) {
                    entry.lost = true;
                    break;
                  }
                }
              }
              updateResolutionStateCount();
            default:
          }
        },
        onError: _handleDiscoveryStreamError,
        onDone: _handleDiscoveryStreamDone,
      );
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
        stopTimeout,
      );
    }
    await _cancelSubscription();
  }

  @override
  Future<void> abandon() async {
    _abandoned = true;
    _cancelled = true;
    _cancelStopConfirmationFallback();
    _abortWith(const PluginDiscoveryCancelledException());
    await _cancelSubscription();
    _notifyNativeStopChanged();
    if (!_cleanupDone.isCompleted) _cleanupDone.complete();
  }
}
