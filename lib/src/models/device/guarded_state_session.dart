import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';

/// Live-session evidence and dispatch a machine exposes so a guarded state
/// write stays bound to the session it was validated against.
abstract interface class GuardedStateSession implements De1Interface {
  /// Identifies the live transport session. It changes after any reconnect,
  /// including an in-place recovery that keeps the same device object.
  int get transportSessionGeneration;

  /// Freshest machine state the live session reported, including state
  /// notifications that arrive without a following shot sample. Null while the
  /// session holds no current state evidence.
  MachineState? get latestMachineState;

  /// Writes [newState] only while [stillCurrent] holds, rechecking it
  /// immediately before the wire dispatch. The write is never replayed after a
  /// transport recovery.
  Future<void> requestGuardedState(
    MachineState newState, {
    required bool Function() stillCurrent,
  });
}

/// A guarded machine state write was cancelled because its session evidence no
/// longer held at the wire dispatch boundary.
class GuardedStateDispatchRejectedException implements Exception {
  const GuardedStateDispatchRejectedException();

  @override
  String toString() => 'GuardedStateDispatchRejectedException';
}
