import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_session.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import '../../../helpers/mock_device_discovery_service.dart';
import '../../../helpers/test_de1.dart';
import 'package_fixtures.dart';

const String capturedSession = 'captured-session-token';
const String machineIdentity = 'DE1-0042-OPAQUE';
const int installedBuild = 1300;

FirmwareManagedIdentityReading de1Identity({
  FirmwareReleaseFamily? family = FirmwareReleaseFamily.de1,
  String? model = 'DE1Pro',
  String? durableMachineId = machineIdentity,
  int? build = installedBuild,
  String? sourceCommit = 'abc1234',
  bool? sourceDirty = false,
}) => FirmwareManagedIdentityReading(
  family: family,
  model: model,
  durableMachineId: durableMachineId,
  installedBuild: build,
  installedSourceCommit: sourceCommit,
  installedSourceDirty: sourceDirty,
);

final class _SessionTestDe1 extends TestDe1
    implements ManagedFirmwareUploadCapability {
  _SessionTestDe1() : super(serialNumber: '1');

  bool hasSession = true;
  String sessionId = capturedSession;
  int transportGeneration = 1;
  String? durableMachineId = machineIdentity;

  int managedUploads = 0;
  int guardApprovals = 0;
  int cancelCalls = 0;
  int legacyUploads = 0;
  bool cancelled = false;
  final List<double> progress = [];
  final List<Uint8List> images = [];
  Completer<void>? managedStarted;
  Completer<void>? managedRelease;
  Completer<void>? afterGuard;
  Completer<void>? legacyStarted;
  Completer<void>? legacyRelease;

  /// Runs immediately before the guard would be called.
  void Function()? beforeGuard;

  @override
  Future<void> updateFirmware(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
  }) async {
    legacyUploads++;
    final started = legacyStarted;
    if (started != null && !started.isCompleted) started.complete();
    final release = legacyRelease;
    if (release != null && !release.isCompleted) await release.future;
    if (cancelled) throw const FirmwareUpdateCancelledException();
  }

  @override
  FirmwareManagedEraseBoundary? get managedFirmwareBoundary => hasSession
      ? FirmwareManagedEraseBoundary(
          sessionId: sessionId,
          connectionGeneration: transportGeneration,
          durableMachineId: durableMachineId,
        )
      : null;

  @override
  Future<void> updateFirmwareManaged(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  }) async {
    managedUploads++;
    images.add(fwImage);
    onProgress(0.5);
    progress.add(0.5);
    managedStarted?.complete();
    final release = managedRelease;
    if (release != null && !release.isCompleted) await release.future;
    if (cancelled) throw const FirmwareUpdateCancelledException();
    beforeGuard?.call();
    guard(managedFirmwareBoundary!);
    guardApprovals++;
    final approved = afterGuard;
    if (approved != null && !approved.isCompleted) await approved.future;
    if (cancelled) throw const FirmwareUpdateCancelledException();
  }

  @override
  Future<void> cancelFirmwareUpload() async {
    cancelCalls++;
    cancelled = true;
    for (final gate in [managedRelease, afterGuard, legacyRelease]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
  }
}

final class _FakeIdentityReader implements FirmwareManagedIdentityReader {
  FirmwareManagedIdentityReading reading = de1Identity();
  int reads = 0;
  Completer<void>? gate;
  Completer<void>? entered;

  /// Runs inside the read, after the gate and before answering.
  void Function()? duringRead;

  @override
  Future<FirmwareManagedIdentityReading> read() async {
    reads++;
    final current = entered;
    if (current != null && !current.isCompleted) current.complete();
    final pending = gate;
    if (pending != null && !pending.isCompleted) await pending.future;
    final during = duringRead;
    if (during != null) {
      duringRead = null;
      during();
    }
    return reading;
  }
}

final class _FakeEvaluator implements FirmwareManagedCompatibilityEvaluator {
  FirmwareManagedCompatibilityAssessment assessment =
      const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
      );

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) => assessment;
}

final class _VerifyingAcquirer implements FirmwareManagedPackageAcquirer {
  _VerifyingAcquirer(this.package);

  final SyntheticPackage package;
  int calls = 0;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    calls++;
    return syntheticAcquirer().verifyArchive(
      candidate: candidate,
      archiveBytes: package.archiveBytes,
    );
  }
}

/// A dispatch seam that only holds the armed guard, like a device that has
/// dispatched nothing yet.
///
/// [erase] mirrors the adapter contract: it writes only when the armed guard
/// returns, so a refused guard leaves [writes] untouched.
final class _ArmedDispatch {
  final Completer<void> ended = Completer<void>();
  FirmwareManagedPreEraseGuard? armed;
  int dispatches = 0;
  int cancels = 0;
  int writes = 0;

  FirmwareManagedUploadAdmission call(
    Uint8List image, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  }) {
    dispatches++;
    armed = guard;
    return FirmwareManagedUploadAdmission(
      done: ended.future,
      cancel: () => cancels++,
    );
  }

  void erase(FirmwareManagedEraseBoundary boundary) {
    armed!(boundary);
    writes++;
  }
}

Future<void> _settle() async {
  for (var turn = 0; turn < 8; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

De1ShotSettings _shotSettings() => De1ShotSettings(
  steamSetting: 0,
  targetSteamTemp: 150,
  targetSteamDuration: 30,
  targetHotWaterTemp: 75,
  targetHotWaterVolume: 50,
  targetHotWaterDuration: 30,
  targetShotVolume: 36,
  groupTemp: 94,
);

Future<void> _connect(De1Controller controller, TestDe1 machine) async {
  await controller.connectToDe1(machine);
  machine.emitShotSettings(_shotSettings());
  await controller.initSettled.firstWhere((generation) => generation != null);
}

void main() {
  late DeviceController devices;
  late De1Controller controller;
  late Directory supportRoot;
  late FirmwareActivationStore store;
  late _SessionTestDe1 machine;
  late _FakeIdentityReader identity;
  late _FakeEvaluator evaluator;
  late SyntheticPackage synthetic;
  late _VerifyingAcquirer acquirer;
  late List<double> forwardedProgress;
  var operationCounter = 0;

  ManagedFirmwareUploadCapability? connectedCapability() {
    final connected = controller.connectedDe1OrNull;
    if (connected is! ManagedFirmwareUploadCapability) return null;
    return connected as ManagedFirmwareUploadCapability;
  }

  FirmwareManagedSessionAdapter captureSession({
    ManagedFirmwareUploadCapability? device,
    int? controllerGeneration,
  }) {
    final captured = device ?? connectedCapability()!;
    return FirmwareManagedSessionAdapter.capture(
      device: captured,
      controllerGeneration:
          controllerGeneration ?? controller.connectionGeneration,
      connectedDevice: connectedCapability,
      currentGeneration: () => controller.connectionGeneration,
      identityReader: identity,
      dispatch: controller.updateFirmwareManaged,
      onProgress: forwardedProgress.add,
    );
  }

  FirmwareManagedApplyService buildServiceFor(
    FirmwareManagedSessionAdapter session,
  ) => FirmwareManagedApplyService(
    activationStore: store,
    sessionReader: session,
    packageAcquirer: acquirer,
    compatibilityEvaluator: evaluator,
    uploader: session,
    operationIdFactory: () => 'op-${++operationCounter}',
  );

  Future<FirmwareManagedProposal> readyProposal(
    FirmwareManagedApplyService service,
  ) async {
    final result = await service.prepare(candidate: synthetic.candidate);
    expect(
      result.status,
      FirmwareManagedProposalStatus.ready,
      reason:
          'expected a ready proposal, got ${result.rejection?.code} '
          '${result.detail ?? ''}',
    );
    return result.proposal!;
  }

  FirmwareActivationRecord? recordedState(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record : null;
  }

  setUp(() async {
    operationCounter = 0;
    devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    controller = De1Controller(controller: devices, maxPendingDeviceWrites: 3);
    supportRoot = await Directory.systemTemp.createTemp('firmware-session-');
    store = FirmwareActivationStore(supportRoot: supportRoot.path);
    machine = _SessionTestDe1();
    identity = _FakeIdentityReader();
    evaluator = _FakeEvaluator();
    synthetic = SyntheticPackage();
    acquirer = _VerifyingAcquirer(synthetic);
    forwardedProgress = [];

    await _connect(controller, machine);
  });

  tearDown(() async {
    await controller.dispose();
    devices.dispose();
    if (supportRoot.existsSync()) {
      await supportRoot.delete(recursive: true);
    }
  });

  group('session capture', () {
    test(
      'refuses to capture a device without an active transport session',
      () async {
        machine.hasSession = false;

        expect(
          () => FirmwareManagedSessionAdapter.capture(
            device: machine,
            controllerGeneration: controller.connectionGeneration,
            connectedDevice: connectedCapability,
            currentGeneration: () => controller.connectionGeneration,
            identityReader: identity,
            dispatch: controller.updateFirmwareManaged,
          ),
          throwsStateError,
        );
      },
    );

    test('refuses to capture a replaced machine connection', () async {
      final replaced = _SessionTestDe1();

      expect(
        () => FirmwareManagedSessionAdapter.capture(
          device: replaced,
          controllerGeneration: controller.connectionGeneration,
          connectedDevice: connectedCapability,
          currentGeneration: () => controller.connectionGeneration,
          identityReader: identity,
          dispatch: controller.updateFirmwareManaged,
        ),
        throwsStateError,
      );

      expect(
        () => FirmwareManagedSessionAdapter.capture(
          device: machine,
          controllerGeneration: controller.connectionGeneration + 1,
          connectedDevice: connectedCapability,
          currentGeneration: () => controller.connectionGeneration,
          identityReader: identity,
          dispatch: controller.updateFirmwareManaged,
        ),
        throwsStateError,
      );
      expect(identity.reads, 0);
    });
  });

  group('fresh identity read', () {
    test('binds the values the erase guard will compare', () async {
      final session = captureSession();

      final evidence = await session.read();

      expect(evidence.sessionId, capturedSession);
      expect(evidence.connectionGeneration, machine.transportGeneration);
      expect(evidence.durableMachineId, machineIdentity);
      expect(evidence.family, FirmwareReleaseFamily.de1);
      expect(evidence.knownModel, 'DE1Pro');
      expect(evidence.installedBuild, installedBuild);
      expect(evidence.installedSourceCommit, 'abc1234');
      expect(evidence.installedSourceDirty, isFalse);
      expect(session.boundary.sessionId, capturedSession);
      expect(identity.reads, 1);
    });

    test('refuses a read once the controller generation changed', () async {
      final session = captureSession();
      identity.duringRead = controller.invalidatePendingConnectionAttempt;

      expect(
        session.read(),
        throwsA(
          isA<FirmwareManagedSessionChangedException>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedSessionRejection.controllerGenerationChanged,
          ),
        ),
      );
    });

    test('refuses a read once the transport session changed', () async {
      final session = captureSession();
      identity.duringRead = () => machine.transportGeneration++;

      expect(
        session.read(),
        throwsA(
          isA<FirmwareManagedSessionChangedException>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedSessionRejection.sessionChanged,
          ),
        ),
      );
    });

    test('refuses a fresh identity that is another machine', () async {
      final session = captureSession();
      identity.reading = de1Identity(durableMachineId: 'DE1-9999-OTHER');

      expect(
        session.read(),
        throwsA(
          isA<FirmwareManagedSessionChangedException>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedSessionRejection.identityChanged,
          ),
        ),
      );
    });

    test('refuses a fresh identity the machine no longer reports', () async {
      final session = captureSession();
      identity.reading = de1Identity(durableMachineId: null);

      expect(
        session.read(),
        throwsA(
          isA<FirmwareManagedSessionChangedException>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedSessionRejection.identityChanged,
          ),
        ),
      );
    });

    test(
      'refuses a newly reported identity against an absent boundary',
      () async {
        machine.durableMachineId = null;
        final session = captureSession();
        identity.reading = de1Identity(durableMachineId: machineIdentity);

        expect(
          session.read(),
          throwsA(
            isA<FirmwareManagedSessionChangedException>().having(
              (error) => error.reason,
              'reason',
              FirmwareManagedSessionRejection.identityChanged,
            ),
          ),
        );
      },
    );

    test('refuses a padded fresh identity of the same machine', () async {
      final session = captureSession();
      identity.reading = de1Identity(durableMachineId: ' $machineIdentity');

      expect(
        session.read(),
        throwsA(
          isA<FirmwareManagedSessionChangedException>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedSessionRejection.identityChanged,
          ),
        ),
      );
    });

    test(
      'keeps a genuine absence absent instead of inheriting a cached identity',
      () async {
        machine.durableMachineId = '0';
        identity.reading = de1Identity(durableMachineId: null);
        final session = captureSession();

        final evidence = await session.read();

        expect(evidence.durableMachineId, isNull);
        expect(evidence.sessionId, capturedSession);

        final proposal = await readyProposal(buildServiceFor(session));
        expect(
          proposal.warningCodes,
          contains(FirmwareManagedWarningCode.durableIdentityUnknown),
        );
      },
    );

    test(
      'reports a replaced session during preparation as a failed read',
      () async {
        final session = captureSession();
        final service = buildServiceFor(session);
        identity.duringRead = () => machine.hasSession = false;

        final result = await service.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.sessionReadFailed,
        );
        expect(
          result.detail,
          contains('FirmwareManagedSessionChangedException'),
        );
        expect(acquirer.calls, 0);
        expect(machine.managedUploads, 0);
        expect(recordedState('op-1'), isNull);
      },
    );
  });

  group('guarded dispatch', () {
    test('dispatches through the controller queue and records staged '
        'transfer evidence only', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.status, FirmwareManagedApplyStatus.staged);
      expect(machine.managedUploads, 1);
      expect(machine.guardApprovals, 1);
      expect(machine.images.single, proposal.package.copyImageBytes());
      expect(forwardedProgress, [0.5]);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.staged,
      );
      expect(controller.pendingDeviceWriteCount, 0);
    });

    test(
      'refuses to dispatch when the connection was replaced in the queue',
      () async {
        final session = captureSession();
        final service = buildServiceFor(session);
        final proposal = await readyProposal(service);
        final acknowledgement = service.acknowledge(proposal);

        final ordinaryRelease = Completer<void>();
        final ordinaryStarted = Completer<void>();
        final ordinary = controller.runDeviceWrite((_) async {
          ordinaryStarted.complete();
          await ordinaryRelease.future;
        });
        final ordinaryFailed = expectLater(
          ordinary,
          throwsA(isA<StateError>()),
        );
        await ordinaryStarted.future;

        final pending = service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );
        await _settle();
        controller.retireConnectedDevice(machine);
        ordinaryRelease.complete();
        await ordinaryFailed;

        final result = await pending;

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(machine.managedUploads, 0);
        expect(machine.guardApprovals, 0);
        expect(recordedState(proposal.operationId), isNull);
        expect(controller.pendingDeviceWriteCount, 0);
      },
    );

    test(
      'refuses to erase when the transport session changed at the guard',
      () async {
        final session = captureSession();
        final service = buildServiceFor(session);
        final proposal = await readyProposal(service);
        final acknowledgement = service.acknowledge(proposal);
        machine.beforeGuard = () => machine.transportGeneration++;

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(machine.managedUploads, 1);
        expect(machine.guardApprovals, 0);
        expect(recordedState(proposal.operationId), isNull);
      },
    );

    test(
      'refuses its own erase approval once the captured session changed',
      () async {
        var callerGuardCalls = 0;
        var approvals = 0;
        final session = FirmwareManagedSessionAdapter.capture(
          device: machine,
          controllerGeneration: controller.connectionGeneration,
          connectedDevice: connectedCapability,
          currentGeneration: () => controller.connectionGeneration,
          identityReader: identity,
          dispatch: (image, {required onProgress, required guard}) {
            final done = () async {
              machine.transportGeneration++;
              guard(machine.managedFirmwareBoundary!);
              approvals++;
            }();
            return FirmwareManagedUploadAdmission(done: done, cancel: () {});
          },
        );
        final package = (await acquirer.acquire(candidate: synthetic.candidate))
            .package!;

        final outcome = await session.transfer(
          package: package,
          guard: (_) => callerGuardCalls++,
        );

        expect(outcome.status, FirmwareManagedTransferStatus.failedBeforeErase);
        expect(callerGuardCalls, 0);
        expect(approvals, 0);
      },
    );

    test('never stages a transfer whose transport session changed after its '
        'approval', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);
      machine.managedStarted = Completer<void>();
      machine.managedRelease = Completer<void>();
      machine.afterGuard = Completer<void>();

      final pending = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      await machine.managedStarted!.future;
      machine.managedRelease!.complete();
      await _settle();
      expect(machine.guardApprovals, 1);

      machine.transportGeneration++;
      machine.afterGuard!.complete();
      final result = await pending;

      expect(result.status, FirmwareManagedApplyStatus.indeterminate);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.retained);
      expect(machine.managedUploads, 1);
      expect(machine.guardApprovals, 1);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );
      expect(controller.pendingDeviceWriteCount, 0);
    });

    test('refuses a second transfer from the same captured session', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);
      await service.apply(proposal: proposal, acknowledgement: acknowledgement);

      final replay = await session.transfer(
        package: proposal.package,
        guard: (_) {},
      );

      expect(replay.status, FirmwareManagedTransferStatus.failedBeforeErase);
      expect(replay.detail, contains('already dispatched'));
      expect(machine.managedUploads, 1);
    });

    test(
      'refuses its own erase approval cancelled before the delay ended',
      () async {
        var callerGuardCalls = 0;
        final dispatch = _ArmedDispatch();
        final session = FirmwareManagedSessionAdapter.capture(
          device: machine,
          controllerGeneration: controller.connectionGeneration,
          connectedDevice: connectedCapability,
          currentGeneration: () => controller.connectionGeneration,
          identityReader: identity,
          dispatch: dispatch.call,
        );
        final package = (await acquirer.acquire(candidate: synthetic.candidate))
            .package!;

        final pending = session.transfer(
          package: package,
          guard: (_) => callerGuardCalls++,
        );
        expect(dispatch.dispatches, 1);

        session.cancel();
        expect(dispatch.cancels, 1);
        expect(
          () => dispatch.erase(machine.managedFirmwareBoundary!),
          throwsA(
            isA<FirmwareManagedPreEraseRejected>().having(
              (error) => error.reason,
              'reason',
              FirmwareManagedPreEraseRejection.cancelled,
            ),
          ),
        );
        expect(callerGuardCalls, 0);
        expect(dispatch.writes, 0);

        dispatch.ended.complete();
        final outcome = await pending;

        expect(outcome.status, isNot(FirmwareManagedTransferStatus.succeeded));
      },
    );

    test(
      'never reports success from a transfer without its own approval',
      () async {
        var callerGuardCalls = 0;
        final dispatch = _ArmedDispatch()..ended.complete();
        final session = FirmwareManagedSessionAdapter.capture(
          device: machine,
          controllerGeneration: controller.connectionGeneration,
          connectedDevice: connectedCapability,
          currentGeneration: () => controller.connectionGeneration,
          identityReader: identity,
          dispatch: dispatch.call,
        );
        final package = (await acquirer.acquire(candidate: synthetic.candidate))
            .package!;

        final outcome = await session.transfer(
          package: package,
          guard: (_) => callerGuardCalls++,
        );

        expect(outcome.status, FirmwareManagedTransferStatus.indeterminate);
        expect(callerGuardCalls, 0);

        expect(
          () => dispatch.erase(machine.managedFirmwareBoundary!),
          throwsA(
            isA<FirmwareManagedPreEraseRejected>().having(
              (error) => error.reason,
              'reason',
              FirmwareManagedPreEraseRejection.notArmed,
            ),
          ),
        );
        expect(callerGuardCalls, 0);
        expect(dispatch.writes, 0);
      },
    );

    test('refuses a reported boundary that is not its own', () async {
      var callerGuardCalls = 0;
      final dispatch = _ArmedDispatch();
      final session = FirmwareManagedSessionAdapter.capture(
        device: machine,
        controllerGeneration: controller.connectionGeneration,
        connectedDevice: connectedCapability,
        currentGeneration: () => controller.connectionGeneration,
        identityReader: identity,
        dispatch: dispatch.call,
      );
      final package = (await acquirer.acquire(candidate: synthetic.candidate))
          .package!;

      final pending = session.transfer(
        package: package,
        guard: (_) => callerGuardCalls++,
      );

      expect(
        () => dispatch.erase(
          FirmwareManagedEraseBoundary(
            sessionId: 'another-session',
            connectionGeneration: machine.transportGeneration,
            durableMachineId: machineIdentity,
          ),
        ),
        throwsA(
          isA<FirmwareManagedPreEraseRejected>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedPreEraseRejection.sessionMismatch,
          ),
        ),
      );
      expect(callerGuardCalls, 0);
      expect(dispatch.writes, 0);

      dispatch.ended.complete();
      final outcome = await pending;

      expect(outcome.status, isNot(FirmwareManagedTransferStatus.succeeded));
    });

    test('refuses a second erase approval inside one transfer', () async {
      var callerGuardCalls = 0;
      final dispatch = _ArmedDispatch();
      final session = FirmwareManagedSessionAdapter.capture(
        device: machine,
        controllerGeneration: controller.connectionGeneration,
        connectedDevice: connectedCapability,
        currentGeneration: () => controller.connectionGeneration,
        identityReader: identity,
        dispatch: dispatch.call,
      );
      final package = (await acquirer.acquire(candidate: synthetic.candidate))
          .package!;

      final pending = session.transfer(
        package: package,
        guard: (_) => callerGuardCalls++,
      );
      dispatch.erase(machine.managedFirmwareBoundary!);
      expect(callerGuardCalls, 1);
      expect(dispatch.writes, 1);

      expect(
        () => dispatch.erase(machine.managedFirmwareBoundary!),
        throwsA(
          isA<FirmwareManagedPreEraseRejected>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedPreEraseRejection.alreadyApproved,
          ),
        ),
      );
      expect(callerGuardCalls, 1);
      expect(dispatch.writes, 1);

      dispatch.ended.complete();
      final outcome = await pending;

      expect(outcome.status, FirmwareManagedTransferStatus.succeeded);
    });
  });

  group('operation-scoped cancellation', () {
    test('cancels only its own admitted upload', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);
      machine.managedStarted = Completer<void>();
      machine.managedRelease = Completer<void>();

      final pending = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      await machine.managedStarted!.future;
      session.cancel();
      final result = await pending;

      expect(machine.cancelCalls, 1);
      expect(machine.guardApprovals, 0);
      expect(result.status, FirmwareManagedApplyStatus.notStarted);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);

      machine.cancelled = false;
      machine.legacyStarted = Completer<void>();
      machine.legacyRelease = Completer<void>();
      final raw = controller.updateFirmware(Uint8List(16), onProgress: (_) {});
      await machine.legacyStarted!.future;
      session.cancel();
      await _settle();

      expect(machine.cancelCalls, 1);
      expect(machine.cancelled, isFalse);
      machine.legacyRelease!.complete();
      await raw;
      expect(machine.legacyUploads, 1);
    });

    test('cancels the erase after the approval as indeterminate', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);
      machine.managedStarted = Completer<void>();
      machine.managedRelease = Completer<void>();
      machine.afterGuard = Completer<void>();

      final pending = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      await machine.managedStarted!.future;
      machine.managedRelease!.complete();
      await _settle();
      expect(machine.guardApprovals, 1);

      session.cancel();
      final result = await pending;

      expect(machine.cancelCalls, 1);
      expect(result.status, FirmwareManagedApplyStatus.indeterminate);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.retained);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );
    });

    test(
      'dispatches nothing when the session was cancelled beforehand',
      () async {
        final session = captureSession();
        final service = buildServiceFor(session);
        final proposal = await readyProposal(service);
        final acknowledgement = service.acknowledge(proposal);

        session.cancel();
        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(machine.managedUploads, 0);
        expect(machine.cancelCalls, 0);
        expect(recordedState(proposal.operationId), isNull);
      },
    );

    test(
      'never lets one session cancellation reach a later raw upload',
      () async {
        final first = captureSession();
        final firstService = buildServiceFor(first);
        final proposal = await readyProposal(firstService);
        final acknowledgement = firstService.acknowledge(proposal);
        final staleCancellation = Completer<void>();
        final firstResult = await firstService.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
          cancellation: staleCancellation.future,
        );
        expect(firstResult.status, FirmwareManagedApplyStatus.staged);
        expect(machine.guardApprovals, 1);

        final second = _SessionTestDe1()..durableMachineId = 'DE1-7777-SECOND';
        identity.reading = de1Identity(durableMachineId: 'DE1-7777-SECOND');
        await _connect(controller, second);
        second.managedStarted = Completer<void>();
        second.managedRelease = Completer<void>();
        final secondSession = captureSession();
        final secondService = buildServiceFor(secondSession);
        final secondProposal = await readyProposal(secondService);
        final secondAcknowledgement = secondService.acknowledge(secondProposal);
        final pending = secondService.apply(
          proposal: secondProposal,
          acknowledgement: secondAcknowledgement,
        );
        await second.managedStarted!.future;

        staleCancellation.complete();
        first.cancel();
        await _settle();

        expect(second.cancelCalls, 0);
        expect(second.managedUploads, 1);

        second.managedRelease!.complete();
        final result = await pending;

        expect(result.status, FirmwareManagedApplyStatus.staged);
        expect(second.guardApprovals, 1);
      },
    );
  });

  group('lifecycle composition', () {
    test('binds the staged record and its readback reconciliation to the same '
        'operation', () async {
      final session = captureSession();
      final service = buildServiceFor(session);
      final proposal = await readyProposal(service);
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      expect(result.status, FirmwareManagedApplyStatus.staged);

      final record = recordedState(proposal.operationId)!;
      final stagedAt = record.stagedAt!;
      final observedAt = stagedAt.add(const Duration(seconds: 1));
      final reconciliation = FirmwareActivationReconciler(store: store)
          .reconcile(
            operationId: proposal.operationId,
            expectation: FirmwareActivationExpectation(
              pin: record.pin,
              source: FirmwareActivationSupportedSourceExpectation(
                revision: record.pin.sourceCommit!,
                dirty: false,
              ),
            ),
            readback: FirmwareActivationReadback(
              family: FirmwareReleaseFamily.de1,
              model: 'DE1Pro',
              durableMachineId: machineIdentity,
              installedBuild: record.pin.expectedBuild,
              installedSourceCommit: record.pin.sourceCommit,
              installedSourceDirty: false,
              observation: FirmwareActivationObservation(
                sessionId: 'restarted-session',
                connectionGeneration: 1,
                processStartedAt: observedAt,
                sessionConnectedAt: observedAt,
                observedAt: observedAt,
              ),
            ),
          );

      expect(reconciliation, isA<FirmwareActivationReconciliationVerified>());
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.verifiedActive,
      );
      expect(machine.managedUploads, 1);
    });
  });
}
