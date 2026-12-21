import 'dart:async';

enum HostOperationKind {
  machineWrite,
  machineState,
  connection,
  scaleCommand,
  grinderCommand,
  auxiliaryScaleCommand,
  pluginDevice,
  transport,
  gatt,
  disconnect,
  stop,
  idle,
  abort,
  firmwareRecovery,
  bleCleanup,
  transportClose,
  lifecycleMutation,
}

enum AdmissionRefusalCode {
  activeOperation,
  restorationInProgress,
  unresolvedBackend,
  shutdown,
}

class DeviceOperationAdmissionException implements Exception {
  final AdmissionRefusalCode code;
  final String message;
  final int activeOperationCount;
  final int unresolvedBackendCount;
  final bool restoring;

  DeviceOperationAdmissionException(
    this.code, {
    String? message,
    this.activeOperationCount = 0,
    this.unresolvedBackendCount = 0,
    this.restoring = false,
  }) : message = message ?? 'Device operation refused: ${code.name}';

  @override
  String toString() => message;
}

class AdmissionResult<T> {
  final T? value;
  final AdmissionRefusalCode? code;

  const AdmissionResult.admitted(this.value) : code = null;
  const AdmissionResult.refused(this.code) : value = null;

  bool get isAdmitted => value != null;
  bool get isRefused => !isAdmitted;
  AdmissionRefusalCode? get refusal => code;
}

class HostOperationLease {
  HostOperationLease._(this.kind, this._owner, {this.cleanup = false});

  final HostOperationKind kind;
  final DeviceOperationAdmission _owner;
  final bool cleanup;
  bool _released = false;
  bool _tracking = false;

  bool get isReleased => _released;
}

class RestorationLease {
  RestorationLease._(this._owner);

  final DeviceOperationAdmission _owner;
  bool _released = false;

  bool get isReleased => _released;
}

class CleanupCapability {
  CleanupCapability._(this._owner, this._restorationOwner);

  final DeviceOperationAdmission _owner;
  final Object _restorationOwner;

  bool canRun(HostOperationKind kind) {
    final owner = _restorationOwner;
    if (owner is RestorationLease && !owner._released && _owner.isRestoring) {
      return _cleanupKinds.contains(kind);
    }
    return false;
  }

  void check(HostOperationKind kind) {
    if (!canRun(kind)) {
      throw DeviceOperationAdmissionException(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
  }

  Future<T> trackBackend<T>(HostOperationKind kind, Future<T> backend) {
    check(kind);
    _owner._activeOperations++;
    return _owner._trackCleanupBackend(this, backend);
  }
}

const _cleanupKinds = <HostOperationKind>{
  HostOperationKind.disconnect,
  HostOperationKind.stop,
  HostOperationKind.idle,
  HostOperationKind.abort,
  HostOperationKind.firmwareRecovery,
  HostOperationKind.bleCleanup,
  HostOperationKind.transportClose,
};

class DeviceOperationAdmission {
  DeviceOperationAdmission({this.closeTimeout = const Duration(seconds: 5)});

  final Duration closeTimeout;
  int _activeOperations = 0;
  int _unresolvedBackends = 0;
  bool _restoring = false;
  bool _closing = false;
  bool _closed = false;
  bool _restorationReleasePending = false;
  final StreamController<void> _restorationCompleted =
      StreamController<void>.broadcast(sync: true);
  Completer<void>? _closeCompleter;
  Timer? _closeTimer;

  int get activeOperationCount => _activeOperations;
  int get unresolvedBackendCount => _unresolvedBackends;

  bool ownsRestorationLease(RestorationLease lease) =>
      identical(lease._owner, this) && !lease._released;
  bool get isRestoring => _restoring;
  Stream<void> get restorationCompleted => _restorationCompleted.stream;
  bool get isClosing => _closing;
  bool get isClosed => _closed;

  AdmissionResult<HostOperationLease> tryAcquireHostOperation(
    HostOperationKind kind,
  ) {
    if (_closing || _closed) {
      return const AdmissionResult.refused(AdmissionRefusalCode.shutdown);
    }
    if (_restoring) {
      return const AdmissionResult.refused(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    final lease = HostOperationLease._(kind, this);
    _activeOperations++;
    return AdmissionResult.admitted(lease);
  }

  AdmissionResult<HostOperationLease> tryAcquireCleanupOperation(
    HostOperationKind kind,
  ) {
    if (_closing || _closed) {
      return const AdmissionResult.refused(AdmissionRefusalCode.shutdown);
    }
    if (!_cleanupKinds.contains(kind)) {
      return const AdmissionResult.refused(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    final lease = HostOperationLease._(kind, this, cleanup: true);
    _activeOperations++;
    return AdmissionResult.admitted(lease);
  }

  AdmissionResult<RestorationLease> tryAcquireRestoration() {
    if (_closing || _closed) {
      return const AdmissionResult.refused(AdmissionRefusalCode.shutdown);
    }
    if (_restoring) {
      return const AdmissionResult.refused(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    if (_activeOperations != 0) {
      return const AdmissionResult.refused(
        AdmissionRefusalCode.activeOperation,
      );
    }
    _restoring = true;
    return AdmissionResult.admitted(RestorationLease._(this));
  }

  Future<T> trackBackend<T>(HostOperationLease lease, Future<T> backend) async {
    if (lease._owner != this) {
      throw ArgumentError.value(lease, 'lease', 'belongs to another admission');
    }
    if (lease._released) return backend;
    if (lease._tracking) {
      throw StateError('Backend is already tracked for this lease');
    }
    lease._tracking = true;
    _unresolvedBackends++;
    try {
      return await backend;
    } finally {
      _unresolvedBackends--;
      lease._tracking = false;
      release(lease);
    }
  }

  void release(Object lease) {
    if (lease is HostOperationLease) {
      if (lease._owner != this || lease._released || lease._tracking) return;
      lease._released = true;
      _activeOperations--;
      _completeRestorationReleaseIfReady();
      _completeCloseIfReady();
      return;
    }
    if (lease is RestorationLease) {
      if (lease._owner != this || lease._released) return;
      lease._released = true;
      _restorationReleasePending = true;
      _completeRestorationReleaseIfReady();
      _completeCloseIfReady();
    }
  }

  CleanupCapability cleanup(Object owner) {
    if (owner is! RestorationLease || owner._owner != this || owner._released) {
      throw DeviceOperationAdmissionException(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    return CleanupCapability._(this, owner);
  }

  Future<void> close() {
    if (_closed) return Future<void>.value();
    _closing = true;
    _closeCompleter ??= Completer<void>();
    _closeTimer ??= Timer(closeTimeout, _reportCloseTimeout);
    _completeCloseIfReady();
    return _closeCompleter!.future;
  }

  void _completeRestorationReleaseIfReady() {
    if (!_restorationReleasePending || _activeOperations != 0) return;
    _restorationReleasePending = false;
    _restoring = false;
    if (!_restorationCompleted.isClosed) _restorationCompleted.add(null);
  }

  Future<T> _trackCleanupBackend<T>(
    CleanupCapability capability,
    Future<T> backend,
  ) async {
    _unresolvedBackends++;
    try {
      return await backend;
    } finally {
      _unresolvedBackends--;
      _activeOperations--;
      _completeRestorationReleaseIfReady();
      _completeCloseIfReady();
    }
  }

  void _completeCloseIfReady() {
    if (!_closing || _activeOperations != 0 || _restoring) return;
    _closed = true;
    _closeTimer?.cancel();
    _closeTimer = null;
    final completer = _closeCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  void _reportCloseTimeout() {
    if (!_closing || _closed || _activeOperations == 0 && !_restoring) return;
    final completer = _closeCompleter;
    if (completer == null || completer.isCompleted) return;
    completer.completeError(
      DeviceOperationAdmissionException(
        AdmissionRefusalCode.unresolvedBackend,
        message:
            'Device operation admission close timed out with '
            '$_activeOperations active operation(s), '
            '$_unresolvedBackends unresolved backend(s), '
            'restoring=$_restoring',
        activeOperationCount: _activeOperations,
        unresolvedBackendCount: _unresolvedBackends,
        restoring: _restoring,
      ),
    );
  }
}
