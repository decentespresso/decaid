import 'dart:typed_data';

import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';

/// Opt-in capability of a machine uploader that can honour a managed pre-erase
/// guard at the erase dispatch boundary itself.
///
/// The legacy `De1Interface.updateFirmware` path stays unguarded, so a managed
/// upload is only ever requested through [updateFirmwareManaged]. A device that
/// does not implement this capability must not be used for a managed upload.
abstract interface class ManagedFirmwareUploadCapability {
  /// Immutable snapshot of the boundary [updateFirmwareManaged] would dispatch
  /// on right now, or null when no transport session is active.
  ///
  /// The snapshot is the sole source both a reader and the synchronous
  /// pre-erase guard compare against, so neither can describe a different
  /// connection than the other. Its session token is an opaque per-connection
  /// identity: it carries no device name, address or serial, changes on every
  /// reconnect and is never persisted.
  ///
  /// The snapshot is a boundary, not a machine readback. An adapter that needs
  /// freshly read machine evidence must establish that freshness separately.
  FirmwareManagedEraseBoundary? get managedFirmwareBoundary;

  /// Uploads [fwImage], calling [guard] once, synchronously, immediately before
  /// the initial erase is dispatched.
  ///
  /// [guard] receives the transport identity bound at that moment. When it
  /// throws, no erase and no image byte is dispatched. Verification requests are
  /// not guarded and no write is replayed.
  Future<void> updateFirmwareManaged(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  });
}

/// Thrown when a managed upload is requested for a device that does not
/// implement [ManagedFirmwareUploadCapability].
class ManagedFirmwareUploadUnsupportedException implements Exception {
  const ManagedFirmwareUploadUnsupportedException(this.deviceId);

  final String deviceId;

  @override
  String toString() =>
      'ManagedFirmwareUploadUnsupportedException: $deviceId has no guarded '
      'managed firmware upload';
}
