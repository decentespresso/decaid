/// Composition of one captured machine connection with the managed apply seams.
///
/// Scope of this slice: no REST route, no UI, no schedule and no production
/// caller. A session is captured from one controller connection and always
/// composes with injected collaborators, so every claim below is demonstrated
/// against fakes.
///
/// What a session establishes:
///
/// * Exactly one device object, one controller connection generation and one
///   [ManagedFirmwareUploadCapability.managedFirmwareBoundary] snapshot are
///   captured. The machine identity and installed readback come from the injected
///   [FirmwareManagedIdentityReader], never from a cached or effective-value view
///   of the device. The freshly read durable identity is compared verbatim with
///   the captured boundary's and has to agree with it, including which of the two
///   genuinely reports nothing, so an absent readback stays absent instead of
///   inheriting a cached identity; the session identity and connection generation
///   handed to the managed service are the captured boundary's, so they are the
///   very values the device's erase guard compares.
/// * Every await re-checks that capture: the connected device is still that device
///   object, the controller generation is unchanged, and the capability still
///   reports the captured boundary. A replacement during a read, a queued dispatch
///   or the erase boundary itself refuses the operation instead of continuing on
///   the replacement, and the refusal names which capture was lost.
/// * The transfer is dispatched through the injected seam, which is the
///   machine's own exclusive write queue and guarded uploader. No erase can be
///   approved without the managed service's own guard approving it as well, so a
///   session that lost its capture erases nothing. This session's own guard
///   approves at most one erase, only while its transfer is armed and only before
///   a cancellation, and a transfer that finishes without that approval is never
///   reported as succeeded.
/// * The capture is re-checked once more when the admission reports its terminal
///   result, so a device, controller generation or session lost after the erase
///   was approved is reported as an indeterminate transfer instead of a verified
///   one, and never reaches a staged record.
/// * Cancellation is scoped to the one upload this session admitted. A session
///   whose transfer already finished, a replacement connection and any later
///   raw, bundled or managed upload are never cancelled by it.
///
/// What a session deliberately does not establish:
///
/// * [FirmwareManagedIdentityReader] is external evidence. This library defines
///   no firmware register, readback offset, legacy field or family fallback, and
///   it never turns an advertised device name into an identity. A family adapter
///   that does not supply trusted, normalized readback values leaves real online
///   install disabled.
/// * Progress reported by the machine is forwarded as transfer evidence only. It
///   is not transfer completion and never activation, and this library writes no
///   activation state of its own.
library;

// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:typed_data';

import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

/// Which part of a captured session no longer describes the live connection.
enum FirmwareManagedSessionRejection {
  /// The controller is connected to another device object than the captured one.
  deviceReplaced('device_replaced'),

  /// The controller connection generation advanced since the session was captured.
  controllerGenerationChanged('controller_generation_changed'),

  /// The device's transport session boundary changed since it was captured.
  sessionChanged('session_changed'),

  /// The freshly read identity is not the machine the captured session is bound
  /// to.
  identityChanged('identity_changed');

  const FirmwareManagedSessionRejection(this.code);

  final String code;
}

/// Thrown instead of reading or erasing when a captured session no longer
/// describes the live machine connection.
class FirmwareManagedSessionChangedException implements Exception {
  const FirmwareManagedSessionChangedException(this.reason, this.message);

  final FirmwareManagedSessionRejection reason;
  final String message;

  @override
  String toString() =>
      'FirmwareManagedSessionChangedException(${reason.code}): $message';
}

/// Fresh machine identity and installed readback of one read.
///
/// Every optional field is absent evidence, never a default: this library fills
/// neither a family, a model, a durable identity nor a build in.
final class FirmwareManagedIdentityReading {
  const FirmwareManagedIdentityReading({
    this.family,
    this.model,
    this.durableMachineId,
    this.installedBuild,
    this.installedSourceCommit,
    this.installedSourceDirty,
  });

  /// Reported machine family, or null when the machine did not report one.
  final FirmwareReleaseFamily? family;

  /// Reported machine model, or null when it did not report one.
  final String? model;

  /// Durable identity the machine itself reports, or null when it reports none.
  final String? durableMachineId;

  /// Installed numeric build, or null when not read back.
  final int? installedBuild;

  /// Installed source revision, or null when not read back.
  final String? installedSourceCommit;

  /// Whether the installed build came from a dirty tree, or null when unknown.
  final bool? installedSourceDirty;
}

/// Injected source of fresh machine identity and installed readback.
///
/// An implementation is trusted, family-specific evidence: it reads the machine
/// itself, normalizes what it read, and answers "absent" instead of falling back
/// to a cached, effective or advertised value such as a shared device name.
abstract interface class FirmwareManagedIdentityReader {
  Future<FirmwareManagedIdentityReading> read();
}

/// One managed firmware upload admitted to the machine's own write queue.
final class FirmwareManagedUploadAdmission {
  const FirmwareManagedUploadAdmission({
    required this.done,
    required this.cancel,
  });

  /// Completes when the admitted upload ends, successfully or not.
  final Future<void> done;

  /// Cancels this admitted upload only.
  ///
  /// It does nothing once this upload ended and never affects another upload the
  /// machine started afterwards.
  final void Function() cancel;
}

/// Dispatch seam: the machine's own admission, write queue and guarded upload.
typedef FirmwareManagedUploadDispatch = FirmwareManagedUploadAdmission Function(
  Uint8List image, {
  required void Function(double progress) onProgress,
  required FirmwareManagedPreEraseGuard guard,
});

/// Reads one captured machine connection and dispatches its managed upload.
///
/// One adapter is one operation's view of one captured connection: it serves both
/// managed apply seams ([FirmwareManagedSessionReader] and
/// [FirmwareManagedUploader]) and its [cancel] stops only the upload it admitted.
final class FirmwareManagedSessionAdapter
    implements FirmwareManagedSessionReader, FirmwareManagedUploader {
  FirmwareManagedSessionAdapter._({
    required ManagedFirmwareUploadCapability device,
    required FirmwareManagedEraseBoundary boundary,
    required int controllerGeneration,
    required ManagedFirmwareUploadCapability? Function() connectedDevice,
    required int Function() currentGeneration,
    required FirmwareManagedIdentityReader identityReader,
    required FirmwareManagedUploadDispatch dispatch,
    void Function(double progress)? onProgress,
  }) : _device = device,
       _boundary = boundary,
       _controllerGeneration = controllerGeneration,
       _connectedDevice = connectedDevice,
       _currentGeneration = currentGeneration,
       _identityReader = identityReader,
       _dispatch = dispatch,
       _onProgress = onProgress;

  /// Captures the connection this controller is on right now.
  ///
  /// It refuses a connection that is not the current one and a device without an
  /// active transport session, because neither can supply the boundary an erase
  /// would have to be approved on.
  factory FirmwareManagedSessionAdapter.capture({
    required ManagedFirmwareUploadCapability device,
    required int controllerGeneration,
    required ManagedFirmwareUploadCapability? Function() connectedDevice,
    required int Function() currentGeneration,
    required FirmwareManagedIdentityReader identityReader,
    required FirmwareManagedUploadDispatch dispatch,
    void Function(double progress)? onProgress,
  }) {
    final boundary = device.managedFirmwareBoundary;
    if (boundary == null) {
      throw StateError(
        'a managed firmware session requires an active transport session',
      );
    }
    if (!identical(connectedDevice(), device) ||
        currentGeneration() != controllerGeneration) {
      throw StateError(
        'a managed firmware session must be captured on the current machine '
        'connection',
      );
    }
    return FirmwareManagedSessionAdapter._(
      device: device,
      boundary: boundary,
      controllerGeneration: controllerGeneration,
      connectedDevice: connectedDevice,
      currentGeneration: currentGeneration,
      identityReader: identityReader,
      dispatch: dispatch,
      onProgress: onProgress,
    );
  }

  final ManagedFirmwareUploadCapability _device;
  final FirmwareManagedEraseBoundary _boundary;
  final int _controllerGeneration;
  final ManagedFirmwareUploadCapability? Function() _connectedDevice;
  final int Function() _currentGeneration;
  final FirmwareManagedIdentityReader _identityReader;
  final FirmwareManagedUploadDispatch _dispatch;
  final void Function(double progress)? _onProgress;

  FirmwareManagedUploadAdmission? _admission;
  bool _transferred = false;
  bool _transferInFlight = false;
  bool _approved = false;
  bool _cancelRequested = false;

  /// The exact boundary this session was captured on.
  FirmwareManagedEraseBoundary get boundary => _boundary;

  /// The controller connection generation this session was captured on.
  int get controllerGeneration => _controllerGeneration;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    _requireCapture();
    final reading = await _identityReader.read();
    _requireCapture();
    final capturedIdentity = _reportedIdentity(_boundary.durableMachineId);
    final readIdentity = _reportedIdentity(reading.durableMachineId);
    if (readIdentity != capturedIdentity) {
      throw const FirmwareManagedSessionChangedException(
        FirmwareManagedSessionRejection.identityChanged,
        'the freshly read machine identity is not the one this session is '
        'bound to',
      );
    }
    return FirmwareManagedMachineEvidence(
      family: reading.family,
      model: reading.model,
      durableMachineId: readIdentity,
      sessionId: _boundary.sessionId,
      connectionGeneration: _boundary.connectionGeneration,
      installedBuild: reading.installedBuild,
      installedSourceCommit: reading.installedSourceCommit,
      installedSourceDirty: reading.installedSourceDirty,
    );
  }

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    if (_transferred) {
      return const FirmwareManagedTransferOutcome.failedBeforeErase(
        'this managed session already dispatched one transfer',
      );
    }
    _transferred = true;
    if (_cancelRequested) {
      return const FirmwareManagedTransferOutcome.cancelled(
        'the managed session was cancelled before dispatch',
      );
    }
    final problem = _captureProblem();
    if (problem != null) {
      return FirmwareManagedTransferOutcome.failedBeforeErase(problem.code);
    }
    _transferInFlight = true;
    _watchCancellation(cancellation);
    try {
      final admission = _dispatch(
        package.copyImageBytes(),
        onProgress: _onProgress ?? (_) {},
        guard: _guarded(guard),
      );
      _admission = admission;
      if (_cancelRequested) admission.cancel();
      try {
        await admission.done;
      } on FirmwareUpdateCancelledException catch (_) {
        return FirmwareManagedTransferOutcome.cancelled(
          _cancelRequested
              ? 'the managed session was cancelled'
              : 'the upload was cancelled',
        );
      } on Object catch (error) {
        return _approved
            ? FirmwareManagedTransferOutcome.failedAfterErase(
                'upload_failed: ${error.runtimeType}',
              )
            : FirmwareManagedTransferOutcome.failedBeforeErase(
                'upload_failed: ${error.runtimeType}',
              );
      }
      if (!_approved) {
        return FirmwareManagedTransferOutcome.indeterminate(
          _cancelRequested
              ? 'the upload ended after this session was cancelled without a '
                    'pre-erase approval'
              : 'the upload reported completion without a pre-erase approval',
        );
      }
      final lostCapture = _captureProblem();
      if (lostCapture != null) {
        return FirmwareManagedTransferOutcome.indeterminate(
          '${lostCapture.code}: the captured machine connection was lost before '
          'the upload reported its result',
        );
      }
      return const FirmwareManagedTransferOutcome.succeeded();
    } finally {
      _transferInFlight = false;
      _admission = null;
    }
  }

  /// Cancels the one upload this session admitted.
  ///
  /// Before dispatch it refuses the transfer; after it, it cancels that admitted
  /// upload only. It does nothing once the transfer ended, so a later raw, bundled
  /// or managed upload on the same machine is untouched.
  void cancel() {
    _cancelRequested = true;
    if (!_transferInFlight) return;
    _admission?.cancel();
  }

  void _watchCancellation(Future<void>? cancellation) {
    cancellation?.then(
      (_) => cancel(),
      onError: (Object _, StackTrace _) => cancel(),
    );
  }

  FirmwareManagedPreEraseGuard _guarded(FirmwareManagedPreEraseGuard guard) {
    return (boundary) {
      if (_cancelRequested) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.cancelled,
          'this managed session was cancelled before its erase was approved',
        );
      }
      if (!_transferInFlight) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.notArmed,
          'this managed session is no longer dispatching this erase',
        );
      }
      if (_approved) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.alreadyApproved,
          'this managed session already approved one erase',
        );
      }
      if (_captureProblem() != null || !_sameBoundary(boundary, _boundary)) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.sessionMismatch,
          'the captured machine connection is no longer bound to this erase',
        );
      }
      guard(boundary);
      _approved = true;
    };
  }

  void _requireCapture() {
    final problem = _captureProblem();
    if (problem == null) return;
    throw FirmwareManagedSessionChangedException(problem, switch (problem) {
      FirmwareManagedSessionRejection.deviceReplaced =>
        'the machine connection was replaced before this session read it',
      FirmwareManagedSessionRejection.controllerGenerationChanged =>
        'the controller connection generation changed before this session '
            'read it',
      FirmwareManagedSessionRejection.sessionChanged =>
        'the transport session changed before this session read it',
      FirmwareManagedSessionRejection.identityChanged =>
        'the machine identity changed before this session read it',
    });
  }

  FirmwareManagedSessionRejection? _captureProblem() {
    if (!identical(_connectedDevice(), _device)) {
      return FirmwareManagedSessionRejection.deviceReplaced;
    }
    if (_currentGeneration() != _controllerGeneration) {
      return FirmwareManagedSessionRejection.controllerGenerationChanged;
    }
    if (!_sameBoundary(_device.managedFirmwareBoundary, _boundary)) {
      return FirmwareManagedSessionRejection.sessionChanged;
    }
    return null;
  }
}

/// The identity value the rest of the app uses for an unreported machine serial.
const String _unreportedIdentity = '0';

/// The reported identity with only genuine absence normalized away.
///
/// A missing value, the empty value and the unreported-identity sentinel mean
/// absent; every other value is kept verbatim, so padding, case or any other
/// drift stays another machine instead of becoming this one.
String? _reportedIdentity(String? reported) {
  if (reported == null || reported.isEmpty || reported == _unreportedIdentity) {
    return null;
  }
  return reported;
}

bool _sameBoundary(
  FirmwareManagedEraseBoundary? left,
  FirmwareManagedEraseBoundary? right,
) =>
    left != null &&
    right != null &&
    left.sessionId == right.sessionId &&
    left.connectionGeneration == right.connectionGeneration &&
    left.durableMachineId == right.durableMachineId;
