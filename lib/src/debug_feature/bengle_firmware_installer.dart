/// Native firmware install flow for a directly connected Bengle.
///
/// Scope of this slice: one tester-visible "install published firmware" flow,
/// reachable only from Machine Debug on a real Bengle connected over BLE or USB
/// serial, with no REST route, no skin, no schedule, no automatic attempt and no
/// public installation. Every collaborator that can write, acquire or read
/// published artifacts is injected, so this library invents no release source, no
/// archive and no pin.
///
/// What this flow establishes:
///
/// * The same build works on any number of compatible Bengles in sequence. No
///   device identity, count or seed is compiled in: the machine's model, durable
///   serial and installed build are read fresh from the machine on every attempt
///   through the injected [BenglePilotEvidenceReader], and every durable record
///   is stored per reported serial by [FirmwareActivationStore].
/// * One attempt is refused, before anything is acquired or written, when the
///   fresh readback is not the machine this screen was bound to, when the
///   transport is not one a native install is admitted on, when the transport
///   session or connection generation changed, when the machine did not
///   report a serial, when its cached connect-time serial disagrees with the
///   fresh one, when it is not in a quiescent operating state, when the published
///   release is not strictly newer than the installed build, or when durable
///   evidence for that serial is already pending.
/// * One captured [FirmwareManagedSessionAdapter] is retained from preparation
///   through confirmation. Confirmation never re-captures and never rebinds: a
///   connection that was replaced refuses instead of continuing on its
///   replacement, and an earlier consent cannot be replayed onto a reconnect or
///   another machine.
/// * Metadata checking, archive acquisition, verification, durable intent,
///   the pre-erase guard, the guarded upload and the staged record are the
///   existing managed services. This library only decides who may start one and
///   what it has to observe first.
/// * A staged record is never reported as success. After a deliberate restart the
///   next observation reconciles the durable staged record against a fresh
///   readback of the same serial, the expected build and the seven-nibble source
///   prefix of the pinned clean commit, and only then records and displays a
///   verified running identity.
///
/// What this flow deliberately does not establish:
///
/// * It does not verify vendor image provenance, the pinned release itself or
///   the producer's compatibility claims. Those are the injected release check
///   and package acquirer, which have to carry the exact pin.
/// * The reported source word is evidence the machine supplies. A missing,
///   legacy or unrecognized value, a build that differs or a dirty tree is never
///   read as the pinned candidate, and the flow keeps saying the firmware is
///   staged rather than verified.
/// * The operating-state check happens before the attempt is confirmed. It is not
///   a lock on the machine, so a state change between that check and the guarded
///   erase is not detectable here; the guarded upload still refuses a replaced
///   connection, session or serial.
library;

// ignore_for_file: prefer_initializing_formals

import 'dart:typed_data';

import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/device/simulated_device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_session.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

/// The release stream this installer reads: the Bengle family, on the channel a
/// binding was opened for. Stable is the default; `nightly` is the stream this app
/// offers as the user-facing beta. The exact release pin is the injected release
/// check's and package acquirer's business.
const FirmwareReleaseFamily benglePilotFamily = FirmwareReleaseFamily.bengle;

/// The transports a native install is admitted on: the two ways a Bengle is
/// connected to this app directly. Every other reported transport, including an
/// unknown one, is refused rather than routed elsewhere.
const Set<TransportType> benglePilotTransports = {
  TransportType.ble,
  TransportType.serial,
};

/// The model a Bengle reports.
const String benglePilotModel = 'Bengle';

/// The operating states an attempt is admitted from.
///
/// Every other reported state, and an unreported one, refuses the attempt: the
/// tester can let the machine settle and try again, and nothing was written in
/// the meantime.
const Set<MachineState> benglePilotQuiescentStates = {
  MachineState.idle,
  MachineState.schedIdle,
  MachineState.sleeping,
};

/// Stable refusal codes this flow reports itself. Every other code a refusal
/// carries is the managed service's own.
abstract final class BenglePilotRefusal {
  /// The connected machine is not the one this screen was opened for.
  static const String targetUnavailable = 'bengle_target_unavailable';

  /// The machine changed since this screen was bound to it.
  static const String targetChanged = 'bengle_target_changed';

  /// The cached connect-time serial and the fresh readback disagree.
  static const String serialMismatch = 'bengle_serial_mismatch';

  /// This connection is not one of the transports a native install is admitted
  /// on.
  static const String transportUnsupported = 'bengle_transport_unsupported';

  /// No active transport session to capture an erase boundary from.
  static const String sessionUnavailable = 'bengle_session_unavailable';

  /// The machine did not answer the identity/readback read.
  static const String evidenceUnreadable = 'bengle_evidence_unreadable';

  /// The machine is running an operation, or its state is unknown.
  static const String machineNotQuiescent = 'bengle_machine_not_quiescent';

  /// The machine reports no installed build, so "newer" cannot be established.
  static const String installedBuildUnknown = 'bengle_installed_build_unknown';

  /// The published build is not strictly newer than the installed one.
  static const String releaseNotNewer = 'bengle_release_not_newer';

  /// The candidate is not a release of this tester's stream.
  static const String streamUnsupported = 'bengle_stream_unsupported';

  /// Durable evidence for this serial is already pending.
  static const String pendingOperation = 'bengle_pending_operation';

  /// The durable evidence for this serial cannot be read.
  static const String storeUnreadable = 'bengle_evidence_store_unreadable';

  /// The confirmation does not restate the one prepared preview of this client.
  static const String consentStale = 'bengle_consent_stale';

  /// The confirmation did not record an explicit user affirmation.
  static const String consentRequired = 'bengle_consent_required';
}

/// Fresh facts one machine reported about itself.
///
/// Every optional field is absent evidence, never a default: this library fills
/// neither a model, a serial, a build nor a source identity in.
final class BenglePilotEvidence {
  const BenglePilotEvidence({
    required this.transport,
    this.model,
    this.serial,
    this.installedBuild,
    this.sourceCommit,
    this.sourceDirty,
    this.operatingState,
  });

  /// The transport this readback came over.
  final TransportType transport;

  /// Reported model, or null when the machine did not report a usable one.
  final String? model;

  /// Durable serial the machine itself reports, or null when it reports none.
  final String? serial;

  /// Installed numeric build, or null when the machine reported none.
  final int? installedBuild;

  /// Seven-nibble source prefix the machine reports, or null when absent.
  final String? sourceCommit;

  /// Whether that source was a clean tree, or null when unknown.
  final bool? sourceDirty;

  /// Reported operating state, or null when the machine reported none.
  final MachineState? operatingState;
}

/// Thrown by an evidence reader that could not produce a usable readback.
class BenglePilotEvidenceUnavailable implements Exception {
  const BenglePilotEvidenceUnavailable(this.reason);

  /// Stable snake_case reason, never remote text.
  final String reason;

  @override
  String toString() => 'BenglePilotEvidenceUnavailable($reason)';
}

/// Injected fresh machine evidence. An implementation reads the machine itself
/// and answers "absent" instead of falling back to a cached or advertised value.
abstract interface class BenglePilotEvidenceReader {
  /// Whether [machine] is connected over a transport a native install is
  /// admitted on.
  ///
  /// Synchronous and side-effect free, because it decides whether the flow is
  /// offered at all.
  bool supportsTransport(De1Interface machine);

  /// Reads model, serial, installed build, source identity and operating state
  /// from [machine] now.
  Future<BenglePilotEvidence> read(De1Interface machine);
}

/// Reports of one firmware source word: the built source and its dirty flag.
///
/// The word carries seven nibbles of the built commit and one flag nibble. An
/// absent word, a zero prefix and any flag other than clean or dirty are absent
/// evidence, so nothing is ever read as a verified source by accident.
final class BenglePilotSourceReadback {
  const BenglePilotSourceReadback({this.commitPrefix, this.dirty});

  /// Seven lowercase hex characters, or null when the word carries none.
  final String? commitPrefix;

  /// Whether the built tree was dirty, or null when the flag is unrecognized.
  final bool? dirty;
}

BenglePilotSourceReadback benglePilotSourceReadback(int word) {
  final value = word & 0xFFFFFFFF;
  final flag = value & 0xF;
  final prefix = (value >> 4) & 0x0FFFFFFF;
  if (prefix == 0) return const BenglePilotSourceReadback();
  return BenglePilotSourceReadback(
    commitPrefix: prefix.toRadixString(16).padLeft(7, '0'),
    dirty: switch (flag) {
      0 => false,
      1 => true,
      _ => null,
    },
  );
}

/// Reads a Bengle's identity and installed readback from the machine itself.
final class BengleMmrEvidenceReader implements BenglePilotEvidenceReader {
  const BengleMmrEvidenceReader();

  @override
  bool supportsTransport(De1Interface machine) =>
      machine is UnifiedDe1 &&
      benglePilotTransports.contains(machine.transportType);

  @override
  Future<BenglePilotEvidence> read(De1Interface machine) async {
    if (machine is! UnifiedDe1) {
      throw const BenglePilotEvidenceUnavailable('not_a_unified_machine');
    }
    final modelValue = await machine.readReportedWord(MMRItem.v13Model);
    final serialValue = await machine.readReportedWord(MMRItem.serialN);
    final buildValue = await machine.readReportedWord(MMRItem.cpuFirmwareBuild);
    final source = benglePilotSourceReadback(await _readSourceWord(machine));
    return BenglePilotEvidence(
      transport: machine.transportType,
      model: isBengleModelValue(modelValue) ? benglePilotModel : null,
      serial: serialValue > 0 ? '$serialValue' : null,
      installedBuild: buildValue > 0 ? buildValue : null,
      sourceCommit: source.commitPrefix,
      sourceDirty: source.dirty,
      operatingState: machine.latestMachineState,
    );
  }

  Future<int> _readSourceWord(UnifiedDe1 machine) async {
    try {
      return await machine.readReportedWord(BengleMmr.firmwareSource);
    } on MmrTimeoutException {
      return 0;
    } on EndpointUnavailableException {
      return 0;
    }
  }
}

/// Composes the existing managed install services for one connected Bengle at a
/// time and hands the debug view the client it opens.
///
/// One installer serves the whole app run: [bind] returns a binding per machine,
/// transport session and release channel, and each binding's client owns the
/// single preview of its own attempt. Stable and beta are separate bindings, so
/// neither a channel choice nor a consent carries to the other. Nothing here is
/// compiled per device, and nothing is admitted without an explicit confirmation
/// of the preview the user saw.
final class BengleFirmwareInstaller {
  BengleFirmwareInstaller({
    required De1Controller controller,
    required FirmwareActivationStore store,
    required FirmwareOnlineReleaseCheck checkRelease,
    required FirmwareManagedPackageAcquirer packageAcquirer,
    BenglePilotEvidenceReader evidenceReader = const BengleMmrEvidenceReader(),
    DateTime Function()? clock,
  }) : _controller = controller,
       _store = store,
       _checkRelease = checkRelease,
       _packageAcquirer = packageAcquirer,
       _evidenceReader = evidenceReader,
       _clock = clock ?? DateTime.now,
       _startedAt = (clock ?? DateTime.now)();

  final De1Controller _controller;
  final FirmwareActivationStore _store;
  final FirmwareOnlineReleaseCheck _checkRelease;
  final FirmwareManagedPackageAcquirer _packageAcquirer;
  final BenglePilotEvidenceReader _evidenceReader;
  final DateTime Function() _clock;

  /// When this process started observing, which is how a reconciler readback is
  /// placed after an earlier transfer.
  final DateTime _startedAt;

  /// When each transport session was first observed, by the session's own opaque
  /// token. Runtime-only, bounded by the reconnects of one app run, and never
  /// persisted or compared across a restart.
  final Map<String, DateTime> _sessionFirstSeen = {};

  /// The binding of each release channel, replaced when its machine or transport
  /// session changed. Stable and beta are kept apart.
  final Map<FirmwareReleaseChannel, _BenglePilotBinding> _bindings = {};

  /// The binding for [machine] on [channel], or null when this flow is not
  /// offered for it.
  ///
  /// [channel] is the release stream the debug view asked for: stable unless the
  /// user explicitly chose beta, which is the `nightly` stream. Null covers a
  /// machine that is not a Bengle, a simulated one, one without a guarded managed
  /// upload, one that is not connected over BLE or USB serial, and one that is not
  /// the controller's current machine. A machine whose identity has not arrived
  /// yet still gets a binding whose client reports no target yet: the entry stays
  /// available and every attempt refuses until the machine identified itself.
  FirmwareManagedInstallBinding? bind(
    De1Interface machine, [
    FirmwareReleaseChannel channel = FirmwareReleaseChannel.stable,
  ]) {
    if (!_isEligibleMachine(machine)) return null;
    if (!benglePilotTransports.contains(machine.transportType)) return null;
    if (!_evidenceReader.supportsTransport(machine)) return null;
    final connected = _controller.connectedDe1OrNull;
    if (connected != null && !identical(connected, machine)) return null;
    final boundary =
        (machine as ManagedFirmwareUploadCapability).managedFirmwareBoundary;
    final sessionId = boundary?.sessionId;
    final cached = _bindings[channel];
    if (cached != null &&
        identical(cached.machine, machine) &&
        cached.sessionId == sessionId) {
      return cached.binding;
    }
    final binding = FirmwareManagedInstallBinding(
      machine: machine,
      client: _BenglePilotClient(
        installer: this,
        machine: machine,
        channel: channel,
        boundSessionId: sessionId,
        boundTarget: _boundTargetAtBind(machine, boundary),
      ),
    );
    _bindings[channel] = _BenglePilotBinding(
      machine: machine,
      sessionId: sessionId,
      binding: binding,
    );
    return binding;
  }

  bool _isEligibleMachine(De1Interface machine) =>
      machine is BengleInterface &&
      machine is ManagedFirmwareUploadCapability &&
      machine is! SimulatedDevice;

  /// The machine this binding is for, from what the connection itself already
  /// captured. It is not fresh evidence for an attempt: every attempt reads the
  /// machine again and compares that readback with these facts.
  FirmwareManagedInstallTarget? _boundTargetAtBind(
    De1Interface machine,
    FirmwareManagedEraseBoundary? boundary,
  ) {
    if (boundary == null) return null;
    final info = machine is UnifiedDe1
        ? machine.rawMachineInfo
        : machine.machineInfo;
    if (info.model != benglePilotModel) return null;
    final serial =
        boundary.durableMachineId ?? _reportedSerial(info.serialNumber);
    if (serial == null) return null;
    return FirmwareManagedInstallTarget(
      family: benglePilotFamily,
      model: benglePilotModel,
      sessionId: boundary.sessionId,
      serial: serial,
    );
  }

  DateTime _sessionFirstSeenAt(String sessionId) =>
      _sessionFirstSeen.putIfAbsent(sessionId, _clock);
}

final class _BenglePilotBinding {
  const _BenglePilotBinding({
    required this.machine,
    required this.sessionId,
    required this.binding,
  });

  final De1Interface machine;
  final String? sessionId;
  final FirmwareManagedInstallBinding binding;
}

/// One machine binding's client: the preview, the retained session and the
/// evidence one attempt is admitted on.
final class _BenglePilotClient
    implements
        FirmwareManagedInstallClient,
        FirmwareManagedInstallReadbackSource,
        FirmwareManagedInstallEarlyEntry {
  _BenglePilotClient({
    required BengleFirmwareInstaller installer,
    required De1Interface machine,
    required FirmwareReleaseChannel channel,
    required String? boundSessionId,
    required FirmwareManagedInstallTarget? boundTarget,
  }) : _installer = installer,
       _machine = machine,
       _channel = channel,
       _boundSessionId = boundSessionId,
       _boundModel = boundTarget?.model,
       _boundSerial = boundTarget?.serial,
       _target = boundTarget;

  final BengleFirmwareInstaller _installer;
  final De1Interface _machine;
  final FirmwareReleaseChannel _channel;
  final String? _boundSessionId;
  final String? _boundModel;
  final String? _boundSerial;

  FirmwareManagedInstallTarget? _target;
  BenglePilotEvidence? _evidence;
  FirmwareManagedEraseBoundary? _boundary;
  String? _note;
  FirmwareManagedInstallVerifiedRunning? _verified;
  FirmwareReleaseCandidate? _offered;

  String? _preparedOperationId;
  String? _preparedSessionId;
  String? _preparedModel;
  String? _preparedSerial;

  late final _BenglePilotSession _session = _BenglePilotSession(client: this);

  late final FirmwareManagedApplyService _apply = FirmwareManagedApplyService(
    activationStore: _installer._store,
    sessionReader: _session,
    packageAcquirer: _installer._packageAcquirer,
    compatibilityEvaluator: const _BenglePilotCompatibility(),
    uploader: _session,
  );

  late final FirmwareOnlinePreviewService _previews =
      FirmwareOnlinePreviewService(
        discovery: _discovery,
        delegate: _apply,
        clock: _installer._clock,
      );

  @override
  FirmwareManagedInstallTarget? get target => _target;

  @override
  FirmwareManagedInstallReadback? get readback {
    final evidence = _evidence;
    final note = _note;
    final verified = _verified;
    if (evidence == null && note == null && verified == null) return null;
    final serial = evidence?.serial;
    final bound = _boundSerial;
    return FirmwareManagedInstallReadback(
      serial: serial,
      installedBuild: evidence?.installedBuild,
      sourceCommit: evidence?.sourceCommit,
      sourceDirty: evidence?.sourceDirty,
      boundSerial: serial != null && bound != null && serial != bound
          ? bound
          : null,
      note: note,
      verified: verified,
    );
  }

  /// Reads the machine again and, when durable evidence for its serial is
  /// staged, reconciles that record against this fresh readback.
  ///
  /// It writes nothing, dispatches nothing and never prompts. A readback that
  /// cannot be placed after the staged transfer leaves the staged record as it
  /// is, so nothing is called verified.
  @override
  Future<void> observe() async {
    final refusal = await _refresh();
    if (refusal != null) return;
    _verifyRunning();
  }

  @override
  Future<FirmwareReleaseCheck> check() async {
    final refusal = await _refresh();
    if (refusal != null) {
      return FirmwareReleaseCheck(
        family: benglePilotFamily,
        channel: _channel,
        status: FirmwareReleaseCheckStatus.unavailable,
        issue: FirmwareReleaseCheckIssue.sourceUnavailable,
        detail: refusal,
      );
    }
    _verifyRunning();
    final checked = await _installer._checkRelease(
      family: benglePilotFamily,
      channel: _channel,
    );
    if (checked.family == benglePilotFamily && checked.channel == _channel) {
      _offered = checked.candidate;
    }
    return checked;
  }

  @override
  Future<FirmwareOnlinePrepareResult> prepare({
    required FirmwareOnlineCandidateIdentity candidate,
  }) async {
    _preparedOperationId = null;
    _session.release();
    final refusal = await _refresh();
    if (refusal != null) return FirmwareOnlinePrepareResult.refused(refusal);
    final evidence = _evidence!;
    final target = _target!;
    final boundary = _boundary!;
    if (candidate.family != benglePilotFamily ||
        candidate.channel != _channel) {
      return const FirmwareOnlinePrepareResult.refused(
        BenglePilotRefusal.streamUnsupported,
      );
    }
    final offered = _offered;
    final offeredBuild = offered != null && candidate.matches(offered)
        ? offered.descriptor.manifest.artifact.build
        : null;
    final early = _installabilityRefusal(offeredBuild, evidence);
    if (early != null) return FirmwareOnlinePrepareResult.refused(early);
    final pending = _pendingRefusal(target);
    if (pending != null) return FirmwareOnlinePrepareResult.refused(pending);
    try {
      _session.capture();
    } on Object {
      return const FirmwareOnlinePrepareResult.refused(
        BenglePilotRefusal.sessionUnavailable,
      );
    }
    final FirmwareOnlinePrepareResult prepared;
    try {
      prepared = await _previews.prepare(candidate: candidate);
    } on Object {
      _session.release();
      return const FirmwareOnlinePrepareResult.refused(
        FirmwareOnlinePreviewRefusal.prepareFailed,
      );
    }
    final preview = prepared.preview;
    if (!prepared.isPrepared || preview == null) {
      _session.release();
      return prepared;
    }
    final post = _installabilityRefusal(preview.expectedBuild, evidence);
    if (post != null ||
        preview.family != benglePilotFamily ||
        preview.model != target.model) {
      _previews.abandon(operationId: preview.operationId);
      _session.release();
      return FirmwareOnlinePrepareResult.refused(
        post ?? BenglePilotRefusal.targetChanged,
      );
    }
    _preparedOperationId = preview.operationId;
    _preparedSessionId = boundary.sessionId;
    _preparedModel = target.model;
    _preparedSerial = target.serial;
    return prepared;
  }

  @override
  Future<FirmwareOnlineConfirmResult> confirm({
    required FirmwareOnlineConfirmation confirmation,
    void Function(double progress)? onProgress,
  }) async {
    final operationId = confirmation.operationId;
    if (_preparedOperationId != operationId || _session.adapter == null) {
      _session.release();
      _preparedOperationId = null;
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: BenglePilotRefusal.consentStale,
      );
    }
    if (!confirmation.userConfirmed) {
      _session.release();
      _preparedOperationId = null;
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: BenglePilotRefusal.consentRequired,
      );
    }
    final refusal = await _refresh();
    if (refusal != null) {
      _session.release();
      _preparedOperationId = null;
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: refusal,
      );
    }
    final target = _target!;
    if (_boundary?.sessionId != _preparedSessionId ||
        target.model != _preparedModel ||
        target.serial != _preparedSerial) {
      _session.release();
      _preparedOperationId = null;
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: BenglePilotRefusal.targetChanged,
      );
    }
    final notQuiescent = _quiescenceRefusal(_evidence!);
    if (notQuiescent != null) {
      _session.release();
      _preparedOperationId = null;
      return FirmwareOnlineConfirmResult.refused(
        operationId: operationId,
        reason: notQuiescent,
      );
    }
    _session.progressSink = onProgress;
    try {
      return await _previews.confirm(confirmation: confirmation);
    } finally {
      _session.progressSink = null;
      _session.release();
      _preparedOperationId = null;
    }
  }

  @override
  FirmwareOnlineAbandonResult abandon({required String operationId}) {
    _session.release();
    if (_preparedOperationId == operationId) _preparedOperationId = null;
    return _previews.abandon(operationId: operationId);
  }

  /// Re-reads the machine and reports why this client may not go on, or null.
  ///
  /// Every attempt re-reads model, serial, build, source identity and operating
  /// state, and compares the fresh readback with the facts this client was bound
  /// to. A changed session, serial or model refuses here, so nothing from an
  /// earlier consent can follow a reconnect or another machine.
  Future<String?> _refresh() async {
    _verified = null;
    _evidence = null;
    if (!benglePilotTransports.contains(_machine.transportType) ||
        !_installer._evidenceReader.supportsTransport(_machine)) {
      return _refuse(BenglePilotRefusal.transportUnsupported);
    }
    final controller = _installer._controller;
    final generation = controller.connectionGeneration;
    if (!identical(controller.connectedDe1OrNull, _machine)) {
      return _refuse(
        BenglePilotRefusal.targetUnavailable,
        note: 'This screen is not connected to the machine it was opened for.',
      );
    }
    final capability = _machine is ManagedFirmwareUploadCapability
        ? _machine as ManagedFirmwareUploadCapability
        : null;
    final boundary = capability?.managedFirmwareBoundary;
    _boundary = boundary;
    if (boundary == null) {
      return _refuse(
        BenglePilotRefusal.sessionUnavailable,
        note: 'The machine has no active connection to install over.',
      );
    }
    _installer._sessionFirstSeenAt(boundary.sessionId);
    final BenglePilotEvidence evidence;
    try {
      evidence = await _installer._evidenceReader.read(_machine);
    } on Object {
      return _refuse(
        BenglePilotRefusal.evidenceUnreadable,
        note: 'The machine did not answer its own identity read.',
      );
    }
    final current = capability?.managedFirmwareBoundary;
    if (!identical(controller.connectedDe1OrNull, _machine) ||
        controller.connectionGeneration != generation ||
        current?.sessionId != boundary.sessionId ||
        current?.connectionGeneration != boundary.connectionGeneration ||
        current?.durableMachineId != boundary.durableMachineId) {
      _target = null;
      _boundary = null;
      return _refuse(
        BenglePilotRefusal.targetChanged,
        note: 'The connection changed during the machine identity check.',
      );
    }
    if (!benglePilotTransports.contains(evidence.transport)) {
      return _refuse(BenglePilotRefusal.transportUnsupported);
    }
    _evidence = evidence;
    final model = evidence.model;
    final serial = evidence.serial;
    if (model == null || model != benglePilotModel || serial == null) {
      _target = null;
      return _refuse(
        BenglePilotRefusal.targetUnavailable,
        note: model == benglePilotModel
            ? 'The machine did not report its serial number.'
            : 'The machine did not report that it is a Bengle.',
      );
    }
    final cachedSerial = boundary.durableMachineId;
    if (cachedSerial != serial) {
      return _refuse(
        BenglePilotRefusal.serialMismatch,
        note:
            'This connection reported serial ${cachedSerial ?? 'none'} when it '
            'connected but serial $serial now. Nothing was written.',
      );
    }
    if (_boundSessionId != null && boundary.sessionId != _boundSessionId) {
      return _refuse(
        BenglePilotRefusal.targetChanged,
        note:
            'The connection was replaced since this screen was opened. Nothing '
            'was written.',
      );
    }
    if ((_boundModel != null && _boundModel != model) ||
        (_boundSerial != null && _boundSerial != serial)) {
      return _refuse(
        BenglePilotRefusal.targetChanged,
        note:
            'This screen was opened for serial ${_boundSerial ?? 'unknown'} '
            '(${_boundModel ?? 'unknown model'}), but the machine reports '
            'serial $serial ($model). Nothing was written.',
      );
    }
    _target = FirmwareManagedInstallTarget(
      family: benglePilotFamily,
      model: model,
      sessionId: boundary.sessionId,
      serial: serial,
    );
    _note = null;
    return null;
  }

  String? _installabilityRefusal(
    int? candidateBuild,
    BenglePilotEvidence evidence,
  ) {
    final installed = evidence.installedBuild;
    if (installed == null) {
      return _refuse(
        BenglePilotRefusal.installedBuildUnknown,
        note:
            'The machine did not report which firmware build it runs, so a '
            'newer one cannot be established. Nothing was written.',
      );
    }
    if (candidateBuild != null && candidateBuild <= installed) {
      return _refuse(
        BenglePilotRefusal.releaseNotNewer,
        note:
            'The published build $candidateBuild is not newer than the '
            'installed build $installed. Nothing was written to the machine.',
      );
    }
    final notQuiescent = _quiescenceRefusal(evidence);
    if (notQuiescent != null) return notQuiescent;
    return null;
  }

  String? _quiescenceRefusal(BenglePilotEvidence evidence) {
    final state = evidence.operatingState;
    if (state == null) {
      return _refuse(
        BenglePilotRefusal.machineNotQuiescent,
        note:
            'The machine did not report what it is doing, so it is not known to '
            'be idle. Nothing was written.',
      );
    }
    if (!benglePilotQuiescentStates.contains(state)) {
      return _refuse(
        BenglePilotRefusal.machineNotQuiescent,
        note:
            'The machine reports ${state.name}, so it is not idle. Let it settle '
            'and try again; nothing was written.',
      );
    }
    return null;
  }

  String? _pendingRefusal(FirmwareManagedInstallTarget target) {
    final serial = target.serial;
    if (serial == null) return BenglePilotRefusal.targetUnavailable;
    final FirmwareActivationLookup lookup;
    try {
      lookup = _installer._store.readForTarget(
        FirmwareActivationTarget(
          family: benglePilotFamily,
          model: target.model,
          durableMachineId: serial,
        ),
      );
    } on Object {
      return _refuse(
        BenglePilotRefusal.storeUnreadable,
        note: 'What this app recorded for this machine could not be read.',
      );
    }
    switch (lookup) {
      case FirmwareActivationMissing():
        return null;
      case FirmwareActivationUnreadable():
        return _refuse(
          BenglePilotRefusal.storeUnreadable,
          note: 'What this app recorded for this machine could not be read.',
        );
      case FirmwareActivationFound(:final record):
        if (record.state == FirmwareActivationState.verifiedActive) return null;
        _verified = null;
        return _refuse(
          BenglePilotRefusal.pendingOperation,
          note:
              'An earlier install on serial $serial is recorded as '
              '${record.state.wireName}. Restart the machine and open this '
              'again before starting another install.',
        );
    }
  }

  /// Reconciles durable staged evidence for this serial against the readback of
  /// this observation, and reports a verified running identity only when a fresh
  /// post-restart readback matched the pinned build and clean source prefix.
  void _verifyRunning() {
    _verified = null;
    final target = _target;
    final evidence = _evidence;
    final boundary = _boundary;
    final serial = target?.serial;
    final sourceCommit = evidence?.sourceCommit;
    if (target == null ||
        evidence == null ||
        boundary == null ||
        serial == null) {
      return;
    }
    final FirmwareActivationLookup lookup;
    try {
      lookup = _installer._store.readForTarget(
        FirmwareActivationTarget(
          family: benglePilotFamily,
          model: target.model,
          durableMachineId: serial,
        ),
      );
    } on Object {
      return;
    }
    if (lookup is! FirmwareActivationFound) return;
    final record = lookup.record;
    if (record.state == FirmwareActivationState.transferIntent) return;
    final pinnedSource = record.pin.sourceCommit;
    if (pinnedSource == null || pinnedSource.length < 7) return;
    if (record.state == FirmwareActivationState.verifiedActive) {
      if (evidence.installedBuild != record.pin.expectedBuild ||
          evidence.sourceDirty != false ||
          sourceCommit != pinnedSource.substring(0, 7)) {
        return;
      }
      _verified = FirmwareManagedInstallVerifiedRunning(
        releaseTag: record.pin.releaseTag,
        build: record.pin.expectedBuild,
        sourceCommit: sourceCommit!,
        sourceClean: true,
        afterRestart: null,
      );
      return;
    }
    final FirmwareActivationReconciliation outcome;
    try {
      outcome = FirmwareActivationReconciler(store: _installer._store)
          .reconcile(
            operationId: record.operationId,
            expectation: FirmwareActivationExpectation(
              pin: record.pin,
              source: FirmwareActivationSupportedSourceExpectation(
                revision: pinnedSource.substring(0, 7),
                dirty: false,
              ),
            ),
            readback: FirmwareActivationReadback(
              family: benglePilotFamily,
              model: target.model,
              durableMachineId: serial,
              installedBuild: evidence.installedBuild,
              installedSourceCommit: evidence.sourceCommit,
              installedSourceDirty: evidence.sourceDirty,
              observation: FirmwareActivationObservation(
                sessionId: boundary.sessionId,
                connectionGeneration: boundary.connectionGeneration,
                processStartedAt: _installer._startedAt,
                sessionConnectedAt: _installer._sessionFirstSeenAt(
                  boundary.sessionId,
                ),
                observedAt: _installer._clock(),
              ),
            ),
            admitted: record,
          );
    } on Object {
      return;
    }
    if (outcome is! FirmwareActivationReconciliationVerified) return;
    _verified = FirmwareManagedInstallVerifiedRunning(
      releaseTag: outcome.record.pin.releaseTag,
      build: outcome.record.pin.expectedBuild,
      sourceCommit: evidence.sourceCommit ?? '',
      sourceClean: evidence.sourceDirty == false,
      afterRestart:
          outcome.freshness == FirmwareActivationEvidenceFreshness.afterRestart,
    );
  }

  String? _refuse(String code, {String? note}) {
    _note = note;
    return code;
  }

  Future<FirmwareReleaseCheck> _discovery({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    if (family != benglePilotFamily || channel != _channel) {
      return Future<FirmwareReleaseCheck>.value(
        FirmwareReleaseCheck(
          family: family,
          channel: channel,
          status: FirmwareReleaseCheckStatus.failed,
          issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
          detail: BenglePilotRefusal.streamUnsupported,
        ),
      );
    }
    return _installer._checkRelease(family: family, channel: channel);
  }
}

/// The one captured session of one attempt, as both managed apply seams.
///
/// It retains exactly the adapter [capture] made. Nothing here re-captures on a
/// transfer or a confirmation: a session that lost its capture is refused by the
/// adapter itself, and a released session serves neither seam.
final class _BenglePilotSession
    implements FirmwareManagedSessionReader, FirmwareManagedUploader {
  _BenglePilotSession({required this.client});

  final _BenglePilotClient client;

  FirmwareManagedSessionAdapter? adapter;
  void Function(double)? progressSink;

  void capture() {
    final machine = client._machine;
    final capability = machine is ManagedFirmwareUploadCapability
        ? machine as ManagedFirmwareUploadCapability
        : null;
    if (capability == null) {
      throw StateError('the bound machine has no guarded managed upload');
    }
    final controller = client._installer._controller;
    adapter = FirmwareManagedSessionAdapter.capture(
      device: capability,
      controllerGeneration: controller.connectionGeneration,
      connectedDevice: () {
        final connected = controller.connectedDe1OrNull;
        return connected is ManagedFirmwareUploadCapability
            ? connected as ManagedFirmwareUploadCapability
            : null;
      },
      currentGeneration: () => controller.connectionGeneration,
      identityReader: _BenglePilotIdentityReader(
        reader: client._installer._evidenceReader,
        machine: machine,
      ),
      dispatch: _dispatch,
      onProgress: _reportProgress,
    );
  }

  void release() => adapter = null;

  void _reportProgress(double value) => progressSink?.call(value);

  FirmwareManagedUploadAdmission _dispatch(
    Uint8List image, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  }) => client._installer._controller.updateFirmwareManaged(
    image,
    onProgress: onProgress,
    guard: guard,
  );

  @override
  Future<FirmwareManagedMachineEvidence> read() {
    final current = adapter;
    if (current == null) {
      throw StateError('no captured firmware session to read');
    }
    return current.read();
  }

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) {
    final current = adapter;
    if (current == null) {
      throw StateError('no captured firmware session to transfer');
    }
    return current.transfer(
      package: package,
      guard: guard,
      cancellation: cancellation,
    );
  }
}

/// Fresh identity of the captured machine, read from the machine itself.
final class _BenglePilotIdentityReader
    implements FirmwareManagedIdentityReader {
  const _BenglePilotIdentityReader({
    required this.reader,
    required this.machine,
  });

  final BenglePilotEvidenceReader reader;
  final De1Interface machine;

  @override
  Future<FirmwareManagedIdentityReading> read() async {
    final evidence = await reader.read(machine);
    final model = evidence.model;
    final serial = evidence.serial;
    if (model == null || serial == null) {
      throw const BenglePilotEvidenceUnavailable('machine_not_identified');
    }
    if (!benglePilotTransports.contains(evidence.transport) ||
        !benglePilotQuiescentStates.contains(evidence.operatingState)) {
      throw const BenglePilotEvidenceUnavailable('machine_not_ready');
    }
    return FirmwareManagedIdentityReading(
      family: model == benglePilotModel ? benglePilotFamily : null,
      model: model,
      durableMachineId: serial,
      installedBuild: evidence.installedBuild,
      installedSourceCommit: evidence.sourceCommit,
      installedSourceDirty: evidence.sourceDirty,
    );
  }
}

/// The one compatibility rule this flow adds: only a Bengle artifact for a
/// Bengle is a candidate at all. Which published build and baseline that is, is
/// the injected release check's and package acquirer's evidence.
final class _BenglePilotCompatibility
    implements FirmwareManagedCompatibilityEvaluator {
  const _BenglePilotCompatibility();

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) {
    if (artifact.machineFamily != benglePilotFamily) {
      return const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.unsupportedTarget,
        reasonCodes: ['unsupported_machine_family'],
      );
    }
    if (machine.knownModel != benglePilotModel) {
      return const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.unsupportedTarget,
        reasonCodes: ['unsupported_model'],
      );
    }
    return const FirmwareManagedCompatibilityAssessment(
      outcome: FirmwareManagedCompatibility.compatible,
    );
  }
}

String? _reportedSerial(String? reported) {
  if (reported == null) return null;
  final value = reported.trim();
  if (value.isEmpty || value == '0') return null;
  return value;
}
