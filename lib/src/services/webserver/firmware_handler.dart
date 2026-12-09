import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/firmware_artifact.dart';
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/bundled_firmware_catalog.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_coordinator.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_online_operation.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/firmware/firmware_validator.dart';
import 'package:reaprime/src/services/webserver/bounded_request_body.dart';
import 'package:reaprime/src/services/webserver/opaque_path_component.dart';
import 'package:shelf_plus/shelf_plus.dart';

const _maxRawFirmwareBodyBytes = 16 * 1024 * 1024;
const _rawFirmwareBodyReadTimeout = Duration(seconds: 60);
const _maxManagedFirmwareBodyBytes = 64 * 1024;
const _managedFirmwareBodyReadTimeout = Duration(seconds: 10);

/// Source of one bounded metadata-only release check.
///
/// Only an owner that has a producing format support installs one. The handler
/// never constructs a source of its own and never reads a machine for this
/// route, so an app without one reports an explicit unavailable result instead
/// of a hidden fallback or a synthetic observation. A configured
/// [FirmwareOnlinePreviewService] supplies the source instead, so this route and
/// a preview can never observe different sources.
typedef FirmwareReleaseDiscovery = Future<FirmwareReleaseCheck> Function({
  required FirmwareReleaseFamily family,
  required FirmwareReleaseChannel channel,
});

const Set<String> _checkRequestKeys = {'machineFamily', 'channel'};
const String _discoveryUnconfiguredReason = 'discovery_unconfigured';
const String _discoveryFailedReason = 'discovery_failed';
const String _prepareRequestKey = 'candidate';
const Set<String> _confirmRequestKeys = {
  'candidate',
  'userConfirmed',
  'warningCodes',
};
const int _maxWarningCodeLength = 64;
final RegExp _warningCodePattern = RegExp(r'^[a-z][a-z0-9_]*$');

/// What one confirmation route may truthfully report about durable activation
/// evidence: one state, one required fresh readback.
final class FirmwareOnlineActivationProjection {
  const FirmwareOnlineActivationProjection._(this.state);

  final FirmwareActivationState state;

  bool get requiresFreshReadback => true;

  Map<String, Object?> toJson() => {
    'state': state.wireName,
    'requiresFreshReadback': requiresFreshReadback,
  };
}

/// Projects a confirmation's durable evidence onto the activation it may report,
/// or null when it may report none. A historical `verified_active` record is
/// withheld, because this route performs no fresh readback of its own.
FirmwareOnlineActivationProjection? projectOnlineActivation(
  FirmwareActivationState? state,
) => switch (state) {
  null => null,
  FirmwareActivationState.transferIntent =>
    const FirmwareOnlineActivationProjection._(
      FirmwareActivationState.transferIntent,
    ),
  FirmwareActivationState.staged => const FirmwareOnlineActivationProjection._(
    FirmwareActivationState.staged,
  ),
  FirmwareActivationState.verifiedActive => null,
};

class FirmwareHandler {
  final De1Controller _controller;
  final BundledFirmwareCatalog _catalog;
  final FirmwareValidator _validator;
  final Logger _log;
  final int maxRawBodyBytes;
  final Duration rawBodyReadTimeout;
  final int maxManagedBodyBytes;
  final Duration managedBodyReadTimeout;
  final FirmwareReleaseDiscovery? _discovery;
  final FirmwareOnlinePreviewService? _onlinePreviews;
  final FirmwareOnlineOperationCoordinator<Request>? _onlineOperations;
  final FirmwareActivationCoordinator<Request>? _onlineActivation;

  FirmwareHandler({
    required this._controller,
    required this._catalog,
    this._discovery,
    FirmwareOnlinePreviewService? onlinePreviews,
    FirmwareOnlineOperationCoordinator<Request>? onlineOperations,
    this._onlineActivation,
    FirmwareValidator? validator,
    Logger? logger,
    this.maxRawBodyBytes = _maxRawFirmwareBodyBytes,
    this.rawBodyReadTimeout = _rawFirmwareBodyReadTimeout,
    this.maxManagedBodyBytes = _maxManagedFirmwareBodyBytes,
    this.managedBodyReadTimeout = _managedFirmwareBodyReadTimeout,
  }) : _onlineOperations = onlineOperations,
       _onlinePreviews = onlinePreviews ?? onlineOperations?.previews,
       _validator = validator ?? const FirmwareValidator(),
       _log = logger ?? Logger('FirmwareHandler') {
    if (_discovery != null && _onlinePreviews != null) {
      throw ArgumentError(
        'Configure one release source: either discovery or onlinePreviews, '
        'which supplies its own.',
      );
    }
    if (onlinePreviews != null &&
        onlineOperations != null &&
        !identical(onlinePreviews, onlineOperations.previews)) {
      throw ArgumentError(
        'Configure one preview owner: onlineOperations confirms and cancels '
        'the previews onlinePreviews prepares.',
      );
    }
  }

  void addRoutes(RouterPlus app) {
    app.get('/api/v1/machine/firmware', _getCatalog);
    app.post('/api/v1/machine/firmware', _uploadRaw);
    app.post('/api/v1/machine/firmware/apply', _applyManaged);
    app.post('/api/v1/machine/firmware/check', _checkReleaseMetadata);
    app.post('/api/v1/machine/firmware/online/prepare', _prepareOnlineInstall);
    app.delete(
      '/api/v1/machine/firmware/online/proposals/<operationId>',
      _abandonOnlineProposal,
    );
    app.post(
      '/api/v1/machine/firmware/online/proposals/<operationId>/confirm',
      _confirmOnlineOperation,
    );
    app.post(
      '/api/v1/machine/firmware/online/proposals/<operationId>/cancel',
      _cancelOnlineOperation,
    );
    app.get(
      '/api/v1/machine/firmware/online/proposals/<operationId>/activation',
      _activationStatus,
    );
    app.post(
      '/api/v1/machine/firmware/online/proposals/<operationId>/activation',
      _reconcileActivation,
    );
    app.delete('/api/v1/machine/firmware', _cancelUpdate);
  }

  Future<Response> _getCatalog(Request _) async {
    final manifest = await _catalog.loadManifest();

    String? connectedModel;
    String? installedBuild;
    try {
      final de1 = _controller.connectedDe1();
      final info = de1.machineInfo;
      connectedModel = info.model;
      installedBuild = info.version;
    } catch (_) {}

    final artifacts = <Map<String, dynamic>>[];
    FirmwareArtifact? recommended;
    var hasUnknownEligibility = false;

    for (final entry in manifest.entries) {
      final artifact = entry.artifact;
      final eligibility = _validator.evaluateEligibility(
        artifact,
        connectedModel: connectedModel,
        installedBuild: installedBuild,
      );

      if (eligibility.status == FirmwareEligibilityStatus.applicable &&
          (recommended == null || artifact.build > recommended.build)) {
        recommended = artifact;
      }
      hasUnknownEligibility |=
          eligibility.status == FirmwareEligibilityStatus.unknown;

      artifacts.add({
        ...artifact.toJson(),
        'eligibility': eligibility.toJson(),
      });
    }

    final bool? updateAvailable =
        connectedModel == null || hasUnknownEligibility
        ? null
        : recommended != null;

    return Response.ok(
      jsonEncode({
        'artifacts': artifacts,
        'machine': connectedModel != null
            ? {
                'model': connectedModel,
                'build': int.tryParse(installedBuild ?? ''),
              }
            : null,
        'recommendedArtifactId': recommended?.id,
        'updateAvailable': updateAvailable,
        'operation': {'state': _resolveOperationState().name},
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  FirmwareUpdateState _resolveOperationState() {
    try {
      final de1 = _controller.connectedDe1();
      return de1.firmwareUpdateState;
    } catch (_) {
      return FirmwareUpdateState.idle;
    }
  }

  Future<Response> _uploadRaw(Request request) async {
    final Uint8List bodyBytes;
    try {
      bodyBytes = await readBoundedRequestBody(
        request,
        maxBytes: maxRawBodyBytes,
        timeout: rawBodyReadTimeout,
      );
    } on RequestBodyReadException catch (error) {
      return Response(
        error.statusCode,
        body: jsonEncode(
          error.statusCode == 413
              ? {
                  'error': 'payload_too_large',
                  'message': 'Firmware image exceeds the 16 MiB limit',
                }
              : {
                  'error': 'request_timeout',
                  'message':
                      'Firmware body was not received within the time limit',
                },
        ),
        headers: {'Content-Type': 'application/json'},
      );
    }
    if (bodyBytes.isEmpty) {
      return Response.badRequest(
        body: jsonEncode({
          'error': 'invalid_request',
          'message': 'Request body must not be empty',
        }),
      );
    }
    final de1 = _resolveDe1();
    if (de1 == null) return _machineUnavailable();

    return _streamFirmwareUpload(bodyBytes);
  }

  Future<Response> _applyManaged(Request request) async {
    final Object? decoded;
    try {
      final bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
      decoded = jsonDecode(utf8.decode(bytes));
    } on RequestBodyReadException catch (error) {
      return Response(
        error.statusCode,
        body: jsonEncode(
          error.statusCode == 413
              ? {
                  'error': 'payload_too_large',
                  'message':
                      'Managed firmware request exceeds the 64 KiB limit',
                }
              : {
                  'error': 'request_timeout',
                  'message':
                      'Managed firmware request was not received in time',
                },
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return _invalidRequest('Request body must be valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      return _invalidRequest('Request body must be a JSON object');
    }

    final artifactId = decoded['artifactId'];
    if (artifactId is! String || artifactId.isEmpty) {
      return _invalidRequest('artifactId is required');
    }
    final forceValue = decoded['force'];
    if (forceValue != null && forceValue is! bool) {
      return _invalidRequest('force must be a boolean');
    }
    final force = forceValue as bool? ?? false;

    if (_resolveDe1() == null) return _machineUnavailable();

    final manifest = await _catalog.loadManifest();
    FirmwareManifestEntry? entry;
    for (final candidate in manifest.entries) {
      if (candidate.artifact.id == artifactId) {
        entry = candidate;
        break;
      }
    }
    if (entry == null) {
      return Response.notFound(
        jsonEncode({
          'error': 'artifact_not_found',
          'message': 'Unknown artifact ID: $artifactId',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final image = await _catalog.loadImage(artifactId);

    try {
      _validator.validate(entry, image);
    } on FirmwareImageValidationException catch (e) {
      return Response(
        422,
        body: jsonEncode({
          'error': 'artifact_validation_failed',
          'message': e.reason,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final de1 = _resolveDe1();
    if (de1 == null) return _machineUnavailable();
    final info = de1.machineInfo;
    final eligibility = _validator.evaluateEligibility(
      entry.artifact,
      connectedModel: info.model,
      installedBuild: info.version,
    );

    final modelInvalid = eligibility.reasons.any(
      {
        FirmwareEligibilityReason.modelIncompatible.code,
        FirmwareEligibilityReason.machineModelUnknown.code,
      }.contains,
    );
    if (modelInvalid ||
        (eligibility.status != FirmwareEligibilityStatus.applicable &&
            !force)) {
      return Response(
        422,
        body: jsonEncode({
          'error': 'artifact_not_applicable',
          'reasons': eligibility.reasons,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    return _streamFirmwareUpload(image);
  }

  /// Manual metadata-only release check: strict body, no machine read, no
  /// download, no write, no install and no schedule.
  Future<Response> _checkReleaseMetadata(Request request) async {
    final Object? decoded;
    try {
      final bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
      decoded = jsonDecode(utf8.decode(bytes));
    } on RequestBodyReadException catch (error) {
      return Response(
        error.statusCode,
        body: jsonEncode(
          error.statusCode == 413
              ? {
                  'error': 'payload_too_large',
                  'message': 'Firmware check request exceeds the 64 KiB limit',
                }
              : {
                  'error': 'request_timeout',
                  'message': 'Firmware check request was not received in time',
                },
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return _invalidRequest('Request body must be valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      return _invalidRequest('Request body must be a JSON object');
    }
    final unknownKeys =
        decoded.keys.where((key) => !_checkRequestKeys.contains(key)).toList()
          ..sort();
    if (unknownKeys.isNotEmpty) {
      return _invalidRequest(
        'Unknown request field: ${unknownKeys.join(', ')}',
      );
    }
    final familyValue = decoded['machineFamily'];
    final family = familyValue is String
        ? FirmwareReleaseFamily.tryParse(familyValue)
        : null;
    if (family == null) {
      return _invalidRequest('machineFamily must be "de1" or "bengle"');
    }
    var channel = FirmwareReleaseChannel.stable;
    if (decoded.containsKey('channel')) {
      final channelValue = decoded['channel'];
      final parsedChannel = channelValue is String
          ? FirmwareReleaseChannel.tryParse(channelValue)
          : null;
      if (parsedChannel == null) {
        return _invalidRequest('channel must be "stable" or "nightly"');
      }
      channel = parsedChannel;
    }

    final discovery = _onlinePreviews?.releaseCheck ?? _discovery;
    if (discovery == null) {
      return _checkResponse(
        family: family,
        channel: channel,
        status: FirmwareReleaseCheckStatus.unavailable,
        reason: _discoveryUnconfiguredReason,
      );
    }
    final FirmwareReleaseCheck check;
    try {
      check = await discovery(family: family, channel: channel);
    } catch (_) {
      return _checkResponse(
        family: family,
        channel: channel,
        status: FirmwareReleaseCheckStatus.unavailable,
        reason: _discoveryFailedReason,
      );
    }
    if (check.family != family || check.channel != channel) {
      return _checkResponse(
        family: family,
        channel: channel,
        status: FirmwareReleaseCheckStatus.unavailable,
        reason: _discoveryFailedReason,
      );
    }
    return _checkResponse(
      family: family,
      channel: channel,
      status: check.status,
      reason: check.issue?.code,
      observed: check,
    );
  }

  Response _checkResponse({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
    required FirmwareReleaseCheckStatus status,
    String? reason,
    FirmwareReleaseCheck? observed,
  }) {
    final candidate = observed?.candidate;
    final staleEvidence = observed?.lastKnown;
    return Response.ok(
      jsonEncode({
        'metadataOnly': true,
        'stream': {
          'machineFamily': family.wireName,
          'channel': channel.wireName,
        },
        'status': _checkStatusCode(status),
        'reason': reason,
        'checkedAt': _timestamp(observed?.checkedAt),
        'retryAt': _timestamp(observed?.retryAt),
        'candidate': candidate == null ? null : _candidateIdentity(candidate),
        'staleEvidence': staleEvidence == null
            ? null
            : _staleEvidence(staleEvidence, observed!),
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  String _checkStatusCode(FirmwareReleaseCheckStatus status) =>
      switch (status) {
        FirmwareReleaseCheckStatus.available => 'available',
        FirmwareReleaseCheckStatus.nonePublished => 'none_published',
        FirmwareReleaseCheckStatus.incomplete => 'incomplete',
        FirmwareReleaseCheckStatus.unavailable => 'unavailable',
        FirmwareReleaseCheckStatus.failed => 'failed',
      };

  Map<String, Object?> _candidateIdentity(FirmwareReleaseCandidate candidate) =>
      _evidenceIdentity(
        candidate.identity,
        family: candidate.family,
        channel: candidate.channel,
      );

  Map<String, Object?> _staleEvidence(
    FirmwareReleaseLastKnown lastKnown,
    FirmwareReleaseCheck observed,
  ) => {
    'status': _checkStatusCode(lastKnown.status),
    'checkedAt': _timestamp(lastKnown.checkedAt),
    'ageSeconds': lastKnown.age.inSeconds,
    'candidate': lastKnown.identity == null
        ? null
        : _evidenceIdentity(
            lastKnown.identity!,
            family: observed.family,
            channel: observed.channel,
          ),
  };

  /// The one projection of the safe release identity shared by the current
  /// candidate and stale evidence.
  Map<String, Object?> _evidenceIdentity(
    FirmwareReleaseEvidenceIdentity identity, {
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) => {
    'repository': identity.repository,
    'releaseId': identity.releaseId,
    'releaseTag': identity.releaseTag,
    'releaseVersion': identity.releaseVersion.toString(),
    'machineFamily': family.wireName,
    'channel': channel.wireName,
    'isPrerelease': identity.isPrerelease,
    'descriptorAssetId': identity.descriptorAssetId,
    'descriptorByteLength': identity.descriptorByteLength,
    'descriptorSha256': identity.descriptorSha256,
    'archiveAssetId': identity.archiveAssetId,
    'archiveByteLength': identity.archiveByteLength,
    'archiveSha256': identity.archiveSha256,
  };

  String? _timestamp(DateTime? value) => value?.toUtc().toIso8601String();

  /// Checked-candidate install preview: strict bounded body, a fresh complete
  /// observation from the shared source, and the existing managed preparation.
  /// No write, no approval, no activation and no schedule.
  Future<Response> _prepareOnlineInstall(Request request) async {
    final Object? decoded;
    try {
      final bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
      decoded = jsonDecode(utf8.decode(bytes));
    } on RequestBodyReadException catch (error) {
      return Response(
        error.statusCode,
        body: jsonEncode(
          error.statusCode == 413
              ? {
                  'error': 'payload_too_large',
                  'message':
                      'Firmware preview request exceeds the 64 KiB limit',
                }
              : {
                  'error': 'request_timeout',
                  'message':
                      'Firmware preview request was not received in time',
                },
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return _invalidRequest('Request body must be valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      return _invalidRequest('Request body must be a JSON object');
    }
    final unknownKeys =
        decoded.keys.where((key) => key != _prepareRequestKey).toList()..sort();
    if (unknownKeys.isNotEmpty) {
      return _invalidRequest(
        'Unknown request field: ${unknownKeys.join(', ')}',
      );
    }
    final FirmwareOnlineCandidateIdentity candidate;
    try {
      candidate = FirmwareOnlineCandidateIdentity.fromJson(
        decoded[_prepareRequestKey],
      );
    } on FormatException catch (error) {
      return _invalidRequest(error.message);
    }

    final previews = _onlinePreviews;
    if (previews == null) {
      return _prepareResponse(
        const FirmwareOnlinePrepareResult.unavailable(
          FirmwareOnlinePreviewRefusal.unconfigured,
        ),
      );
    }
    return _prepareResponse(await previews.prepare(candidate: candidate));
  }

  /// Abandons exactly one preview named by an opaque operation id.
  Future<Response> _abandonOnlineProposal(
    Request request,
    String rawOperationId,
  ) async {
    final String operationId;
    try {
      operationId = decodeOpaquePathComponent(rawOperationId);
    } on FormatException {
      return _invalidRequest('operationId is not a valid path component');
    }
    final previews = _onlinePreviews;
    if (previews == null) {
      return _abandonResponse(
        FirmwareOnlineAbandonResult.unavailable(
          operationId,
          FirmwareOnlinePreviewRefusal.unconfigured,
        ),
      );
    }
    return _abandonResponse(previews.abandon(operationId: operationId));
  }

  /// Admits one explicit, fully validated confirmation of exactly the named
  /// operation and reports what the existing single-use confirmation decided.
  Future<Response> _confirmOnlineOperation(
    Request request,
    String rawOperationId,
  ) async {
    final String operationId;
    try {
      operationId = decodeOpaquePathComponent(rawOperationId);
    } on FormatException {
      return _invalidRequest('operationId is not a valid path component');
    }

    final Object? decoded;
    try {
      final bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
      decoded = jsonDecode(utf8.decode(bytes));
    } on RequestBodyReadException catch (error) {
      return _bodyReadFailure(error, 'confirmation');
    } on FormatException {
      return _invalidRequest('Request body must be valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      return _invalidRequest('Request body must be a JSON object');
    }
    final unknownKeys =
        decoded.keys.where((key) => !_confirmRequestKeys.contains(key)).toList()
          ..sort();
    if (unknownKeys.isNotEmpty) {
      return _invalidRequest(
        'Unknown request field: ${unknownKeys.join(', ')}',
      );
    }
    final FirmwareOnlineCandidateIdentity candidate;
    try {
      candidate = FirmwareOnlineCandidateIdentity.fromJson(
        decoded['candidate'],
      );
    } on FormatException catch (error) {
      return _invalidRequest(error.message);
    }
    final userConfirmed = decoded['userConfirmed'];
    if (userConfirmed is! bool) {
      return _invalidRequest('userConfirmed must be a boolean');
    }
    final submittedWarnings = decoded['warningCodes'];
    if (submittedWarnings is! List) {
      return _invalidRequest('warningCodes must be an array');
    }
    if (submittedWarnings.length > firmwareManagedMaxWarningCodes) {
      return _invalidRequest(
        'warningCodes must not contain more than '
        '$firmwareManagedMaxWarningCodes codes',
      );
    }
    final warningCodes = <String>[];
    for (final code in submittedWarnings) {
      if (code is! String || !_isWarningCode(code)) {
        return _invalidRequest(
          'warningCodes must contain only bounded snake_case codes',
        );
      }
      warningCodes.add(code);
    }

    final operations = _onlineOperations;
    if (operations == null) {
      return _confirmResponse(
        operationId: operationId,
        status: 'unavailable',
        reason: FirmwareOnlineOperationRefusal.unconfigured,
      );
    }
    final result = await operations.confirm(
      confirmation: FirmwareOnlineConfirmation(
        operationId: operationId,
        candidate: candidate,
        warningCodes: warningCodes,
        userConfirmed: userConfirmed,
      ),
      context: request,
    );
    return _confirmResponse(
      operationId: result.operationId,
      status: _confirmStatusCode(result.status),
      reason: result.reason,
      activationState: result.activation?.state,
    );
  }

  /// Requests a stop for exactly the named, admitted confirmation and never
  /// reports that a stop ended anything.
  Future<Response> _cancelOnlineOperation(
    Request request,
    String rawOperationId,
  ) async {
    final String operationId;
    try {
      operationId = decodeOpaquePathComponent(rawOperationId);
    } on FormatException {
      return _invalidRequest('operationId is not a valid path component');
    }

    final Uint8List bytes;
    try {
      bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
    } on RequestBodyReadException catch (error) {
      return _bodyReadFailure(error, 'cancellation');
    }
    if (bytes.isNotEmpty) {
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        return _invalidRequest('Request body must be valid JSON');
      }
      if (decoded is! Map<String, dynamic>) {
        return _invalidRequest(
          'A cancellation body must be absent or an empty JSON object',
        );
      }
      if (decoded.isNotEmpty) {
        return _invalidRequest('A cancellation takes no request fields');
      }
    }

    final operations = _onlineOperations;
    if (operations == null) {
      return _cancelResponse(
        operationId: operationId,
        status: 'unavailable',
        reason: FirmwareOnlineOperationRefusal.unconfigured,
      );
    }
    final result = operations.cancel(
      operationId: operationId,
      context: request,
    );
    return _cancelResponse(
      operationId: result.operationId,
      status: switch (result.status) {
        FirmwareOnlineCancelStatus.requested => 'requested',
        FirmwareOnlineCancelStatus.refused => 'refused',
        FirmwareOnlineCancelStatus.unavailable => 'unavailable',
      },
      reason: result.reason,
    );
  }

  /// Reports the durable activation record of exactly one operation. It reads
  /// no machine, source, preview or readback and writes nothing.
  Future<Response> _activationStatus(
    Request request,
    String rawOperationId,
  ) async {
    final String operationId;
    try {
      operationId = decodeOpaquePathComponent(rawOperationId);
    } on FormatException {
      return _invalidRequest('operationId is not a valid path component');
    }
    final activation = _onlineActivation;
    if (activation == null) {
      return _activationStatusResponse(
        FirmwareActivationStatusResult.unavailable(
          operationId,
          FirmwareActivationRefusal.unconfigured,
        ),
      );
    }
    return _activationStatusResponse(
      activation.status(operationId: operationId, context: request),
    );
  }

  /// Runs one manual readback and reconciliation for exactly one staged
  /// operation. It accepts no request field, so no evidence is client-supplied.
  Future<Response> _reconcileActivation(
    Request request,
    String rawOperationId,
  ) async {
    final String operationId;
    try {
      operationId = decodeOpaquePathComponent(rawOperationId);
    } on FormatException {
      return _invalidRequest('operationId is not a valid path component');
    }

    final Uint8List bytes;
    try {
      bytes = await readBoundedRequestBody(
        request,
        maxBytes: maxManagedBodyBytes,
        timeout: managedBodyReadTimeout,
      );
    } on RequestBodyReadException catch (error) {
      return _bodyReadFailure(error, 'activation');
    }
    if (bytes.isNotEmpty) {
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        return _invalidRequest('Request body must be valid JSON');
      }
      if (decoded is! Map<String, dynamic>) {
        return _invalidRequest(
          'An activation body must be absent or an empty JSON object',
        );
      }
      if (decoded.isNotEmpty) {
        return _invalidRequest('An activation check takes no request fields');
      }
    }

    final activation = _onlineActivation;
    if (activation == null) {
      return _reconcileActivationResponse(
        FirmwareActivationReconcileResult.unavailable(
          operationId,
          FirmwareActivationRefusal.unconfigured,
        ),
      );
    }
    return _reconcileActivationResponse(
      await activation.reconcile(operationId: operationId, context: request),
    );
  }

  /// Projects one durable status read onto a status and a stable code. It
  /// carries no record, store path, pin, digest, machine identity, session or
  /// raw diagnostic, and a historical verification is never reported as
  /// running now.
  Response _activationStatusResponse(FirmwareActivationStatusResult result) {
    return Response.ok(
      jsonEncode({
        'operationId': result.operationId,
        'status': result.status.wireName,
        'reason': result.reason,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  /// Projects one reconciliation onto a status, a stable code and, only for a
  /// verification this request made, its freshness.
  Response _reconcileActivationResponse(
    FirmwareActivationReconcileResult result,
  ) {
    return Response.ok(
      jsonEncode({
        'operationId': result.operationId,
        'status': result.status.wireName,
        'reason': result.reason,
        'freshness': result.freshness?.code,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _bodyReadFailure(RequestBodyReadException error, String subject) {
    return Response(
      error.statusCode,
      body: jsonEncode(
        error.statusCode == 413
            ? {
                'error': 'payload_too_large',
                'message': 'Firmware $subject request exceeds the 64 KiB limit',
              }
            : {
                'error': 'request_timeout',
                'message': 'Firmware $subject request was not received in time',
              },
      ),
      headers: {'Content-Type': 'application/json'},
    );
  }

  String _confirmStatusCode(FirmwareOnlineConfirmStatus status) =>
      switch (status) {
        FirmwareOnlineConfirmStatus.refused => 'refused',
        FirmwareOnlineConfirmStatus.notStarted => 'not_started',
        FirmwareOnlineConfirmStatus.indeterminate => 'indeterminate',
        FirmwareOnlineConfirmStatus.staged => 'staged',
      };

  /// Projects one confirmation onto what this route can truthfully report: a
  /// status, a stable code and, when a durable record exists, only its state.
  /// No raw detail, adapter message, activation record, store path, session or
  /// machine identity is exposed, and `staged` is never reported as active.
  Response _confirmResponse({
    required String operationId,
    required String status,
    String? reason,
    FirmwareActivationState? activationState,
  }) {
    return Response.ok(
      jsonEncode({
        'operationId': operationId,
        'status': status,
        'reason': reason,
        'activation': projectOnlineActivation(activationState)?.toJson(),
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _cancelResponse({
    required String operationId,
    required String status,
    String? reason,
  }) {
    return Response.ok(
      jsonEncode({
        'operationId': operationId,
        'status': status,
        'reason': reason,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  bool _isWarningCode(String code) =>
      code.length <= _maxWarningCodeLength &&
      _warningCodePattern.hasMatch(code);

  Response _prepareResponse(FirmwareOnlinePrepareResult result) {
    return Response.ok(
      jsonEncode({
        'previewOnly': true,
        'status': switch (result.status) {
          FirmwareOnlinePreviewStatus.prepared => 'prepared',
          FirmwareOnlinePreviewStatus.refused => 'refused',
          FirmwareOnlinePreviewStatus.unavailable => 'unavailable',
        },
        'reason': result.reason,
        'preview': result.preview == null
            ? null
            : _previewJson(result.preview!),
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _abandonResponse(FirmwareOnlineAbandonResult result) {
    return Response.ok(
      jsonEncode({
        'status': switch (result.status) {
          FirmwareOnlineAbandonStatus.abandoned => 'abandoned',
          FirmwareOnlineAbandonStatus.refused => 'refused',
          FirmwareOnlineAbandonStatus.unavailable => 'unavailable',
        },
        'reason': result.reason,
        'operationId': result.operationId,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Map<String, Object?> _previewJson(FirmwareOnlinePreview preview) => {
    'operationId': preview.operationId,
    'candidate': _candidateIdentity(preview.candidate),
    'target': {'family': preview.family.wireName, 'model': preview.model},
    'installedBuild': preview.installedBuild,
    'expectedBuild': preview.expectedBuild,
    'compatibility': preview.compatibility,
    'warningCodes': preview.warningCodes,
    'expiresAt': _timestamp(preview.expiresAt),
  };

  Future<Response> _cancelUpdate(Request _) async {
    FirmwareUpdateState state = FirmwareUpdateState.idle;
    try {
      await _controller.cancelFirmwareUpload();
      state = _resolveOperationState();
    } catch (_) {}
    return Response(
      202,
      body: jsonEncode({
        'operation': {'state': state.name},
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  De1Interface? _resolveDe1() {
    try {
      return _controller.connectedDe1();
    } catch (_) {
      return null;
    }
  }

  Response _invalidRequest(String message) {
    return Response.badRequest(
      body: jsonEncode({'error': 'invalid_request', 'message': message}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _machineUnavailable() {
    return Response(
      503,
      body: jsonEncode({
        'error': 'machine_unavailable',
        'message': 'No machine is connected',
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _streamFirmwareUpload(Uint8List image) {
    final progressController = StreamController<List<int>>();

    void emit(Map<String, dynamic> event) {
      if (!progressController.isClosed) {
        progressController.add(utf8.encode('${jsonEncode(event)}\n'));
      }
    }

    progressController.onCancel = () async {
      _log.warning('firmware upload: client disconnected, cancelling');
      try {
        await _controller.cancelFirmwareUpload();
      } on DeviceNotConnectedException {
        _log.fine(
          'firmware upload: machine already disconnected during cancellation',
        );
      }
    };

    var lastProgress = -1.0;
    try {
      _controller
          .updateFirmware(
            image,
            onStart: () => emit({'status': 'erasing', 'progress': 0.0}),
            onProgress: (progress) {
              if (progress - lastProgress < 0.01) return;
              lastProgress = progress;
              if (!progressController.isClosed) {
                emit({'status': 'uploading', 'progress': progress});
              }
            },
          )
          .then(
            (_) {
              emit({'status': 'done', 'progress': 1.0});
              progressController.close();
            },
            onError: (Object error, StackTrace stackTrace) {
              if (error is FirmwareUpdateCancelledException) {
                emit({
                  'status': 'error',
                  'progress': -1.0,
                  'error': error.toString(),
                });
                progressController.close();
                return;
              }
              final stage = error is FirmwareUpdateStageException
                  ? error.stage
                  : 'firmware-upload';
              final cause = error is FirmwareUpdateStageException
                  ? error.cause.toString()
                  : error.toString();
              final logError = error is FirmwareUpdateStageException
                  ? error.cause
                  : error;
              final logStackTrace = error is FirmwareUpdateStageException
                  ? error.stackTrace
                  : stackTrace;
              _log.warning(
                'firmware upload failed stage=$stage cause=$cause',
                logError,
                logStackTrace,
              );
              final event = <String, dynamic>{
                'status': 'error',
                'progress': -1.0,
                'error': error.toString(),
                'cause': cause,
                'stage': stage,
              };
              emit(event);
              progressController.close();
            },
          );
    } on FirmwareUpdateInProgressException {
      unawaited(progressController.close());
      return Response(
        409,
        body: jsonEncode({
          'error': 'firmware_update_in_progress',
          'message': 'A firmware update is already in progress',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on De1WriteQueueFullException catch (e) {
      unawaited(progressController.close());
      return Response(
        503,
        body: jsonEncode({
          'error': 'Machine write queue is full',
          'message': '$e',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    return Response.ok(
      progressController.stream,
      headers: {'Content-Type': 'application/x-ndjson'},
      context: const {'shelf.io.buffer_output': false},
    );
  }
}
