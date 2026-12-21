part of 'unified_de1.dart';

final class _MmrGateWaiter {
  final Completer<void> completer = Completer<void>();
  bool granted = false;
  bool cancelled = false;
}

final class _MmrReadDeadline {
  _MmrReadDeadline(this.timeout) : _started = clock.now();

  final Duration timeout;
  final DateTime _started;

  Duration get remaining => timeout - clock.now().difference(_started);
  bool get isExpired => remaining <= Duration.zero;
}

class _FirmwareMmrGate {
  var _activeMmrOperations = 0;
  var _firmwareActive = false;
  final _mmrWaiters = Queue<_MmrGateWaiter>();
  final _firmwareWaiters = Queue<Completer<void>>();

  bool get _canAcquireMmrImmediately =>
      !_firmwareActive && _activeMmrOperations == 0 && _firmwareWaiters.isEmpty;

  Future<T> runMmr<T>(Future<T> Function() operation) async {
    await _acquireMmr();
    try {
      return await operation();
    } finally {
      _releaseMmr();
    }
  }

  Future<T> runMmrBounded<T>({
    required Duration timeout,
    required Object Function() timeoutError,
    required Future<T> Function(_MmrReadDeadline deadline) operation,
  }) async {
    final deadline = _MmrReadDeadline(timeout);
    if (deadline.isExpired) throw timeoutError();
    if (_canAcquireMmrImmediately) {
      _activeMmrOperations++;
    } else {
      final waiter = _MmrGateWaiter();
      _mmrWaiters.add(waiter);
      final timer = Timer(deadline.remaining, () {
        if (waiter.granted || waiter.cancelled) return;
        waiter.cancelled = true;
        _mmrWaiters.remove(waiter);
        if (!waiter.completer.isCompleted) waiter.completer.complete();
      });
      await waiter.completer.future;
      timer.cancel();
      if (waiter.cancelled) throw timeoutError();
    }
    if (deadline.isExpired) {
      _releaseMmr();
      throw timeoutError();
    }
    try {
      return await operation(deadline);
    } finally {
      _releaseMmr();
    }
  }

  Future<T> runFirmwareExclusive<T>(Future<T> Function() operation) async {
    await _acquireFirmware();
    try {
      return await operation();
    } finally {
      _releaseFirmware();
    }
  }

  Future<void> _acquireMmr() async {
    if (_canAcquireMmrImmediately) {
      _activeMmrOperations++;
      return;
    }
    final waiter = _MmrGateWaiter();
    _mmrWaiters.add(waiter);
    await waiter.completer.future;
  }

  void _releaseMmr() {
    _activeMmrOperations--;
    if (_firmwareWaiters.isNotEmpty) {
      _grantNextFirmware();
    } else {
      _grantNextMmr();
    }
  }

  Future<void> _acquireFirmware() {
    if (!_firmwareActive &&
        _activeMmrOperations == 0 &&
        _firmwareWaiters.isEmpty) {
      _firmwareActive = true;
      return Future<void>.value();
    }
    final waiter = Completer<void>();
    _firmwareWaiters.add(waiter);
    return waiter.future;
  }

  void _releaseFirmware() {
    _firmwareActive = false;
    if (_firmwareWaiters.isNotEmpty) {
      _grantNextFirmware();
      return;
    }
    _grantNextMmr();
  }

  void _grantNextMmr() {
    while (_mmrWaiters.isNotEmpty) {
      final waiter = _mmrWaiters.removeFirst();
      if (waiter.cancelled) continue;
      waiter.granted = true;
      _activeMmrOperations++;
      waiter.completer.complete();
      return;
    }
  }

  void _grantNextFirmware() {
    _firmwareActive = true;
    _firmwareWaiters.removeFirst().complete();
  }
}
