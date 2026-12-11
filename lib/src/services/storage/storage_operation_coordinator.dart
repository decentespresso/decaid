import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:logging/logging.dart';

class StorageOperationLimits {
  const StorageOperationLimits({
    this.operationTimeout = const Duration(seconds: 5),
    this.maxOutstandingPerNamespace = 32,
    this.maxWaitingPerNamespace = 256,
  });

  final Duration operationTimeout;
  final int maxOutstandingPerNamespace;
  final int maxWaitingPerNamespace;
}

enum StorageErrorCode {
  invalidCommand('invalid_command', 'The storage command is invalid.'),
  invalidKey('invalid_key', 'Storage keys must be at most 255 bytes of UTF-8.'),
  capacity('capacity', 'Too many storage operations are outstanding.'),
  quarantined(
    'quarantined',
    'An earlier write to this key has not settled; retry later.',
  ),
  maintenance('maintenance', 'Storage is under maintenance; retry later.'),
  timeout('timeout', 'The storage operation did not complete in time.'),
  writeIndeterminate(
    'write_indeterminate',
    'The write did not settle in time; its outcome is unknown.',
  ),
  storageError('storage_error', 'The storage operation failed.'),
  unresolvedWrites('unresolved_writes', 'Storage has unresolved writes.');

  const StorageErrorCode(this.wireName, this.message);

  final String wireName;
  final String message;

  Map<String, String> toJson() => {'code': wireName, 'message': message};
}

class StorageOperationException implements Exception {
  const StorageOperationException(this.code);

  final StorageErrorCode code;

  @override
  String toString() => 'StorageOperationException(${code.wireName})';
}

/// An operation was refused by the caller's dispatch-time authorization check.
/// The response is intentionally opaque to this storage layer.
class StorageOperationDispatchException implements Exception {
  const StorageOperationDispatchException(this.response);

  final Object response;
}

typedef StoragePublicationSerializer = Future<T> Function<T>(
  Set<String> namespaces,
  Future<T> Function() action,
);

class StorageOperationCoordinator {
  StorageOperationCoordinator({this.limits = const StorageOperationLimits()});

  static final _log = Logger('StorageOperationCoordinator');

  final StorageOperationLimits limits;
  final Map<String, int> _outstanding = {};
  final Map<String, Queue<Completer<void>>> _waiting = {};
  final Map<String, Set<Future<void>>> _pendingWrites = {};
  final Map<String, Set<Future<void>>> _activeOperations = {};
  final Map<(String, String), Future<void>> _writeTails = {};
  final Set<(String, String)> _quarantined = {};
  final Set<String> _guarded = {};
  final Map<String, Future<void>> _publicationReleases = {};

  /// Whether [key] fits Hive's one-byte UTF-8 key length. Hive only asserts
  /// the UTF-16 length, so a longer key writes a frame the box cannot reopen.
  static bool isValidKey(String key) => utf8.encode(key).length <= 255;

  int outstanding(String namespace) => _outstanding[namespace] ?? 0;

  bool isQuarantined(String namespace, String key) =>
      _quarantined.contains((namespace, key));

  Future<Object?> read(
    String namespace,
    String? key,
    Future<Object?> Function() backend, {
    bool waitForCapacity = false,
    Future<void> Function()? beforeDispatch,
  }) {
    final rejection = _admissionError(namespace, key, waitForCapacity);
    if (rejection != null) {
      return Future.error(StorageOperationException(rejection));
    }
    final waiter = _acquire(namespace);
    var cancelled = false;
    final active = Completer<void>();
    Future<Object?> run() async {
      if (waiter != null) await waiter.future;
      if (cancelled) return null;
      _beginActive(namespace, active.future);
      try {
        await _awaitPublication(namespace);
        await beforeDispatch?.call();
        return await backend();
      } finally {
        _endActive(namespace, active);
      }
    }

    final operation = run();
    unawaited(
      _settled(operation).whenComplete(() {
        if (!cancelled) _release(namespace);
      }),
    );
    return _bounded(operation, () {
      cancelled = _cancelWait(namespace, waiter);
      return cancelled ? StorageErrorCode.capacity : StorageErrorCode.timeout;
    });
  }

  Future<void> write(
    String namespace,
    String key,
    Future<void> Function() backend, {
    bool waitForCapacity = false,
    Future<void> Function()? beforeDispatch,
  }) {
    final slot = (namespace, key);
    final rejection =
        _admissionError(namespace, key, waitForCapacity) ??
        (_quarantined.contains(slot) ? StorageErrorCode.quarantined : null);
    if (rejection != null) {
      return Future.error(StorageOperationException(rejection));
    }

    final previous = _writeTails[slot];
    final waiter = _acquire(namespace);
    var started = false;
    var abandoned = false;
    var cancelled = false;
    var quarantinedByThisWrite = false;
    final active = Completer<void>();
    Future<void> run() async {
      if (waiter != null) await waiter.future;
      if (previous != null) await previous;
      if (abandoned) return;
      _beginActive(namespace, active.future);
      try {
        await _awaitPublication(namespace);
        if (abandoned) return;
        await beforeDispatch?.call();
        if (abandoned) return;
        started = true;
        await backend();
      } finally {
        _endActive(namespace, active);
      }
    }

    final operation = run();
    final settled = _settled(operation);
    _writeTails[slot] = settled;
    final writes = _pendingWrites.putIfAbsent(namespace, () => {})
      ..add(settled);
    var released = false;
    void release() {
      if (released) return;
      released = true;
      if (!cancelled) _release(namespace);
      writes.remove(settled);
      if (writes.isEmpty && identical(_pendingWrites[namespace], writes)) {
        _pendingWrites.remove(namespace);
      }
    }

    unawaited(
      settled.whenComplete(() {
        if (identical(_writeTails[slot], settled)) _writeTails.remove(slot);
        if (quarantinedByThisWrite) _quarantined.remove(slot);
        release();
      }),
    );

    return _bounded(operation, () {
      if (!started) {
        abandoned = true;
        cancelled = _cancelWait(namespace, waiter);
        release();
        return cancelled ? StorageErrorCode.capacity : StorageErrorCode.timeout;
      }
      quarantinedByThisWrite = true;
      _quarantined.add(slot);
      return StorageErrorCode.writeIndeterminate;
    });
  }

  Future<T> serializePublication<T>(
    Set<String> namespaces,
    Future<T> Function() action,
  ) async {
    final guarded = namespaces.toSet();
    if (guarded.every(_guarded.contains)) return action();
    if (guarded.any(_guarded.contains)) {
      throw const StorageOperationException(StorageErrorCode.maintenance);
    }
    final release = Completer<void>();
    _guarded.addAll(guarded);
    for (final namespace in guarded) {
      _publicationReleases[namespace] = release.future;
    }
    try {
      final active = [
        for (final namespace in guarded) ...?_activeOperations[namespace],
      ];
      await Future.wait(active).timeout(
        limits.operationTimeout,
        onTimeout: () => throw const StorageOperationException(
          StorageErrorCode.unresolvedWrites,
        ),
      );
      return await action();
    } finally {
      _guarded.removeAll(guarded);
      for (final namespace in guarded) {
        if (identical(_publicationReleases[namespace], release.future)) {
          _publicationReleases.remove(namespace);
        }
      }
      if (!release.isCompleted) release.complete();
    }
  }

  Future<void> _awaitPublication(String namespace) async {
    await _publicationReleases[namespace];
  }

  Future<T> runMaintenance<T>(
    Set<String> namespaces,
    Future<T> Function() action,
  ) async {
    final guarded = namespaces.toSet();
    if (guarded.any(_guarded.contains)) {
      throw const StorageOperationException(StorageErrorCode.maintenance);
    }
    _guarded.addAll(guarded);
    try {
      final writes = [
        for (final namespace in guarded) ...?_pendingWrites[namespace],
      ];
      await Future.wait(writes).timeout(
        limits.operationTimeout,
        onTimeout: () => throw const StorageOperationException(
          StorageErrorCode.unresolvedWrites,
        ),
      );
      return await action();
    } finally {
      _guarded.removeAll(guarded);
    }
  }

  void _beginActive(String namespace, Future<void> active) {
    _activeOperations.putIfAbsent(namespace, () => {}).add(active);
  }

  void _endActive(String namespace, Completer<void> active) {
    final operations = _activeOperations[namespace];
    operations?.remove(active.future);
    if (operations != null && operations.isEmpty) {
      _activeOperations.remove(namespace);
    }
    if (!active.isCompleted) active.complete();
  }

  StorageErrorCode? _admissionError(
    String namespace,
    String? key,
    bool waitForCapacity,
  ) {
    if (key != null && !isValidKey(key)) return StorageErrorCode.invalidKey;
    if (_guarded.contains(namespace)) return StorageErrorCode.maintenance;
    if ((_outstanding[namespace] ?? 0) < limits.maxOutstandingPerNamespace) {
      return null;
    }
    final waiting = _waiting[namespace]?.length ?? 0;
    return waitForCapacity && waiting < limits.maxWaitingPerNamespace
        ? null
        : StorageErrorCode.capacity;
  }

  Completer<void>? _acquire(String namespace) {
    final outstanding = _outstanding[namespace] ?? 0;
    if (outstanding < limits.maxOutstandingPerNamespace) {
      _outstanding[namespace] = outstanding + 1;
      return null;
    }
    final waiter = Completer<void>();
    _waiting.putIfAbsent(namespace, Queue.new).add(waiter);
    return waiter;
  }

  bool _cancelWait(String namespace, Completer<void>? waiter) {
    if (waiter == null || waiter.isCompleted) return false;
    final waiting = _waiting[namespace]!..remove(waiter);
    if (waiting.isEmpty) _waiting.remove(namespace);
    waiter.complete();
    return true;
  }

  void _release(String namespace) {
    final waiting = _waiting[namespace];
    if (waiting != null) {
      final next = waiting.removeFirst();
      if (waiting.isEmpty) _waiting.remove(namespace);
      next.complete();
      return;
    }
    final remaining = _outstanding[namespace]! - 1;
    if (remaining == 0) {
      _outstanding.remove(namespace);
    } else {
      _outstanding[namespace] = remaining;
    }
  }

  static Future<void> _settled(Future<Object?> operation) =>
      operation.then((_) {}, onError: (Object _) {});

  Future<T> _bounded<T>(
    Future<T> operation,
    StorageErrorCode Function() onTimeout,
  ) {
    final result = Completer<T>();
    final timer = Timer(limits.operationTimeout, () {
      if (!result.isCompleted) {
        result.completeError(StorageOperationException(onTimeout()));
      }
    });
    operation.then(
      (value) {
        timer.cancel();
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        timer.cancel();
        if (error is StorageOperationDispatchException) {
          if (!result.isCompleted) result.completeError(error, stackTrace);
          return;
        }
        _log.warning('Storage backend failed: ${error.runtimeType}');
        if (!result.isCompleted) {
          result.completeError(
            const StorageOperationException(StorageErrorCode.storageError),
          );
        }
      },
    );
    return result.future;
  }
}
