import 'dart:async';

import 'package:reaprime/src/services/firmware/firmware_release_admission_ledger.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// Minimum spacing between automatic metadata checks of the one release
/// repository.
const Duration firmwareAutomaticCheckInterval = Duration(hours: 24);

/// One metadata-only check of one stream, as [FirmwareReleaseProvider.check]
/// performs it.
typedef FirmwareReleaseStreamCheck = Future<FirmwareReleaseCheck> Function({
  required FirmwareReleaseFamily family,
  required FirmwareReleaseChannel channel,
});

/// Why an automatic trigger made no call.
enum FirmwareAutomaticCheckRefusal {
  /// Automatic checks are off, or the injected preference could not be read.
  preferenceOff,

  /// An automatic check is still pending, or the interval has not elapsed.
  notDue,

  /// The provider reported a rate limit that has not expired.
  cooldown,

  /// The configured ledger could not be read, or does not hold a state this
  /// build understands. Only a genuinely missing ledger may be initialized.
  ledgerUnreadable,

  /// The ledger rejected the reservation of this admission, so no automatic
  /// check was started and no window was consumed.
  admissionRefused,

  /// The owning service is shutting down, so no admission was attempted and no
  /// provider request was started.
  shuttingDown,
}

/// Outcome of one automatic trigger.
sealed class FirmwareAutomaticCheckOutcome {
  const FirmwareAutomaticCheckOutcome();
}

final class FirmwareAutomaticCheckObserved
    extends FirmwareAutomaticCheckOutcome {
  const FirmwareAutomaticCheckObserved(this.check);

  /// The provider result, unchanged.
  final FirmwareReleaseCheck check;
}

final class FirmwareAutomaticCheckSkipped
    extends FirmwareAutomaticCheckOutcome {
  const FirmwareAutomaticCheckSkipped(this.refusal, {this.retryAt});

  final FirmwareAutomaticCheckRefusal refusal;

  /// A future lower bound for the next automatic trigger when the policy can
  /// name one, otherwise null.
  final DateTime? retryAt;
}

/// The one seam through which automatic, manual REST and native callers reach
/// [FirmwareReleaseProvider.check].
///
/// [check] is ungated; [checkAutomatically] admits at most one repository-wide
/// check per [automaticInterval], gated by the injected preference, the
/// provider's reported cooldown and, when [admissionLedger] is configured, the
/// durable admission bound of a previous run.
///
/// Persistence is optional. With a ledger, an automatic trigger records the
/// next bound before it calls the provider, so a process that restarts cannot
/// scan again merely because its in-memory cadence was reset. Because the
/// durable read and the reservation await, the preference and the provider
/// cooldown are read once more immediately before the call: a trigger that
/// reserved a window and then loses its reason to call keeps the reservation
/// and issues nothing. A ledger that is unreadable, corrupt or written by a
/// newer schema is never initialized over and never overwritten: automatic
/// checks stay off until an operator clears it. Adoption is bounded by one
/// file, one process and the reading clock: a forward jump shortens the wait,
/// and two processes sharing one file are not coordinated.
///
/// Manual checks consume nothing and are never gated here. Only the provider's
/// own in-process cooldown can answer a manual check without a request, and a
/// ledger read or write failure never changes a manual result, though a result
/// that carries a provider deadline waits for its write, so ledger latency is
/// added on top of the provider result.
///
/// A configured [shuttingDown] probe is read at every await boundary of an
/// automatic admission. An admission already waiting on the preference or the
/// ledger finishes that read and then reports
/// [FirmwareAutomaticCheckRefusal.shuttingDown] instead of reserving a window
/// or starting a request; a reservation or request already started may finish
/// or abort. Manual checks are unaffected: they belong to a caller that already
/// holds the result.
///
/// Construction performs no I/O: the ledger is read when a trigger reaches the
/// durable bound, and its bounds are held in memory from then on.
final class FirmwareReleaseCheckCadence {
  FirmwareReleaseCheckCadence(
    this._releaseCheck,
    this._automaticChecksEnabled,
    this._now, {
    this.automaticInterval = firmwareAutomaticCheckInterval,
    this.admissionLedger,
    bool Function()? shuttingDown,
  }) {
    _shuttingDown = shuttingDown;
    if (automaticInterval <= Duration.zero) {
      throw ArgumentError.value(
        automaticInterval,
        'automaticInterval',
        'must be positive',
      );
    }
  }

  /// The one check every caller shares; pass `FirmwareReleaseProvider.check`.
  final FirmwareReleaseStreamCheck _releaseCheck;

  final Future<bool> Function() _automaticChecksEnabled;
  final DateTime Function() _now;

  /// Spacing of automatic checks of the whole repository.
  final Duration automaticInterval;

  /// Durable admission state, or null for an in-memory-only cadence.
  final FirmwareReleaseAdmissionLedger? admissionLedger;

  /// Synchronous shutdown probe of the owner. It is read at every await
  /// boundary of an admission, so a read that was already waiting cannot start
  /// a later admission, a reservation or a provider request once the owner is
  /// shutting down. Null means the owner never shuts down.
  late final bool Function()? _shuttingDown;

  bool get _stopped => _shuttingDown?.call() ?? false;

  static const FirmwareAutomaticCheckSkipped _shutdownSkipped =
      FirmwareAutomaticCheckSkipped(FirmwareAutomaticCheckRefusal.shuttingDown);

  final _inFlight =
      <
        (FirmwareReleaseFamily, FirmwareReleaseChannel),
        Future<FirmwareReleaseCheck>
      >{};
  FirmwareReleaseCheckPolicy _policy = FirmwareReleaseCheckPolicy.none;
  bool _automaticCheckClaimed = false;

  /// One ungated check of [family] and [channel], joining a check of the same
  /// stream that is already running.
  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    final key = (family, channel);
    final running = _inFlight[key];
    if (running != null) return running;
    late final Future<FirmwareReleaseCheck> check;
    check = _observe(family: family, channel: channel).whenComplete(() {
      if (identical(_inFlight[key], check)) _inFlight.remove(key);
    });
    _inFlight[key] = check;
    return check;
  }

  /// At most one repository-wide check per [automaticInterval], gated by the
  /// injected preference, the provider's cooldown and, when configured, the
  /// durable admission bound.
  ///
  /// With [admissionLedger], the next bound is written before the provider is
  /// asked, and the trigger holds its claim synchronously before any ledger
  /// await, so a parallel trigger of another stream cannot slip into the same
  /// window. The preference and the provider cooldown are read once more
  /// immediately before the call, because either can change while the ledger
  /// awaits; an accepted reservation is kept when they refuse.
  Future<FirmwareAutomaticCheckOutcome> checkAutomatically({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    if (_stopped) return _shutdownSkipped;
    if (!await _automaticChecksOn()) {
      return const FirmwareAutomaticCheckSkipped(
        FirmwareAutomaticCheckRefusal.preferenceOff,
      );
    }
    if (_stopped) return _shutdownSkipped;

    final running = _inFlight[(family, channel)];
    if (running != null) {
      return FirmwareAutomaticCheckObserved(await running);
    }

    final refusal = _refusalAt(_now());
    if (refusal != null) return refusal;

    if (_automaticCheckClaimed) {
      return const FirmwareAutomaticCheckSkipped(
        FirmwareAutomaticCheckRefusal.notDue,
      );
    }
    _automaticCheckClaimed = true;
    try {
      final ledger = admissionLedger;
      if (ledger != null) {
        final durable = await _readLedger(ledger);
        if (_stopped) return _shutdownSkipped;
        switch (durable) {
          case FirmwareReleaseAdmissionUnusable():
            return const FirmwareAutomaticCheckSkipped(
              FirmwareAutomaticCheckRefusal.ledgerUnreadable,
            );
          case FirmwareReleaseAdmissionRecorded(:final policy):
            _policy = _policy.mergedWith(policy);
          case FirmwareReleaseAdmissionMissing():
            break;
        }

        final durableRefusal = _refusalAt(_now());
        if (durableRefusal != null) return durableRefusal;
      }

      final admittedAt = _now();
      final next = admittedAt.add(automaticInterval);
      if (ledger != null) {
        final reserved = await _mergeLedger(
          ledger,
          FirmwareReleaseCheckPolicy(
            nextAutomaticCheckAt: next,
            providerRetryAt: _policy.providerRetryAt,
          ),
        );
        if (!reserved) {
          return const FirmwareAutomaticCheckSkipped(
            FirmwareAutomaticCheckRefusal.admissionRefused,
          );
        }
        if (_stopped) return _shutdownSkipped;
        if (!await _automaticChecksOn()) {
          return const FirmwareAutomaticCheckSkipped(
            FirmwareAutomaticCheckRefusal.preferenceOff,
          );
        }
        if (_stopped) return _shutdownSkipped;
        final cooldown = _cooldownAt(_now());
        if (cooldown != null) return cooldown;
      }
      _policy = _policy.mergedWith(
        FirmwareReleaseCheckPolicy(nextAutomaticCheckAt: next),
      );

      return FirmwareAutomaticCheckObserved(
        await check(family: family, channel: channel),
      );
    } finally {
      _automaticCheckClaimed = false;
    }
  }

  /// The cooldown refusal a trigger at [now] must report, if any. This is the
  /// only bound a trigger may answer with after it reserved its own window.
  FirmwareAutomaticCheckSkipped? _cooldownAt(DateTime now) {
    final retryAt = _policy.providerRetryAt;
    if (retryAt != null && now.isBefore(retryAt)) {
      return FirmwareAutomaticCheckSkipped(
        FirmwareAutomaticCheckRefusal.cooldown,
        retryAt: retryAt,
      );
    }
    return null;
  }

  /// The refusal a trigger at [now] must report before it may admit, if any.
  FirmwareAutomaticCheckSkipped? _refusalAt(DateTime now) {
    final cooldown = _cooldownAt(now);
    if (cooldown != null) return cooldown;

    final eligibleAt = _policy.nextAutomaticCheckAt;
    if (eligibleAt != null && now.isBefore(eligibleAt)) {
      return FirmwareAutomaticCheckSkipped(
        FirmwareAutomaticCheckRefusal.notDue,
        retryAt: eligibleAt,
      );
    }
    return null;
  }

  Future<FirmwareReleaseAdmissionState> _readLedger(
    FirmwareReleaseAdmissionLedger ledger,
  ) async {
    try {
      return await ledger.read();
    } catch (_) {
      return const FirmwareReleaseAdmissionUnusable();
    }
  }

  Future<bool> _mergeLedger(
    FirmwareReleaseAdmissionLedger ledger,
    FirmwareReleaseCheckPolicy update,
  ) async {
    try {
      return await ledger.merge(update);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _automaticChecksOn() async {
    try {
      return await _automaticChecksEnabled();
    } catch (_) {
      return false;
    }
  }

  Future<FirmwareReleaseCheck> _observe({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    final check = await _releaseCheck(family: family, channel: channel);
    final retryAt = check.retryAt;
    if (retryAt == null) return check;

    _policy = _policy.mergedWith(
      FirmwareReleaseCheckPolicy(providerRetryAt: retryAt),
    );
    final ledger = admissionLedger;
    if (ledger != null) {
      await _mergeLedger(
        ledger,
        FirmwareReleaseCheckPolicy(providerRetryAt: retryAt),
      );
    }
    return check;
  }
}
