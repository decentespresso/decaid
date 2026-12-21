import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'package_fixtures.dart';

const String sessionAlpha = 'session-alpha';
const String sessionBeta = 'session-beta';
const String de1DurableId = 'DE1-0042-OPAQUE';
const int generationAlpha = 3;
const int generationBeta = 4;

/// A marker only an injected adapter fault carries: no result may echo it.
const String uploaderFaultMarker = 'adapter-fault-token-2f9c';

FirmwareManagedMachineEvidence de1Evidence({
  FirmwareReleaseFamily? family = FirmwareReleaseFamily.de1,
  String? model = 'DE1Pro',
  String? durableMachineId = de1DurableId,
  String sessionId = sessionAlpha,
  int connectionGeneration = generationAlpha,
  int? installedBuild = 1300,
  String? installedSourceCommit = 'abc1234',
  bool? installedSourceDirty = false,
}) => FirmwareManagedMachineEvidence(
  family: family,
  model: model,
  durableMachineId: durableMachineId,
  sessionId: sessionId,
  connectionGeneration: connectionGeneration,
  installedBuild: installedBuild,
  installedSourceCommit: installedSourceCommit,
  installedSourceDirty: installedSourceDirty,
);

FirmwareManagedEraseBoundary boundaryFor({
  String sessionId = sessionAlpha,
  int connectionGeneration = generationAlpha,
  String? durableMachineId = de1DurableId,
}) => FirmwareManagedEraseBoundary(
  sessionId: sessionId,
  connectionGeneration: connectionGeneration,
  durableMachineId: durableMachineId,
);

FirmwareActivationTarget de1ActivationTarget({
  String model = 'DE1Pro',
  String? durableMachineId = de1DurableId,
}) => FirmwareActivationTarget(
  family: FirmwareReleaseFamily.de1,
  model: model,
  durableMachineId: durableMachineId,
);

FirmwareReleaseCandidate candidateWithIdentity(
  FirmwareReleaseCandidate candidate, {
  int? releaseId,
  FirmwareReleaseVersion? releaseVersion,
  bool? isPrerelease,
  int? descriptorAssetId,
  int? archiveAssetId,
  int? descriptorByteLength,
  String? descriptorSha256,
}) => FirmwareReleaseCandidate(
  repository: candidate.repository,
  releaseId: releaseId ?? candidate.releaseId,
  releaseTag: candidate.releaseTag,
  releaseVersion: releaseVersion ?? candidate.releaseVersion,
  isPrerelease: isPrerelease ?? candidate.isPrerelease,
  descriptorAssetId: descriptorAssetId ?? candidate.descriptorAssetId,
  descriptorUrl: candidate.descriptorUrl,
  descriptorByteLength: descriptorByteLength ?? candidate.descriptorByteLength,
  descriptorSha256: descriptorSha256 ?? candidate.descriptorSha256,
  archiveAssetId: archiveAssetId ?? candidate.archiveAssetId,
  archiveUrl: candidate.archiveUrl,
  archiveByteLength: candidate.archiveByteLength,
  archiveSha256: candidate.archiveSha256,
  descriptor: candidate.descriptor,
);

const FirmwareManagedCompatibilityAssessment compatibleAssessment =
    FirmwareManagedCompatibilityAssessment(
      outcome: FirmwareManagedCompatibility.compatible,
    );

final class _FakeSessionReader implements FirmwareManagedSessionReader {
  _FakeSessionReader(this.evidence);

  FirmwareManagedMachineEvidence evidence;
  int reads = 0;

  /// While set, a single [read] waits for this before answering.
  Completer<void>? gate;
  Completer<void>? entered;

  /// While set, the next [read] throws this instead of answering.
  Object? failNext;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    reads++;
    final failure = failNext;
    if (failure != null) {
      failNext = null;
      throw failure;
    }
    final current = entered;
    if (current != null && !current.isCompleted) current.complete();
    final pending = gate;
    if (pending != null && !pending.isCompleted) await pending.future;
    return evidence;
  }
}

final class _FakeEvaluator implements FirmwareManagedCompatibilityEvaluator {
  FirmwareManagedCompatibilityAssessment assessment = compatibleAssessment;
  final List<FirmwareManagedMachineEvidence> evaluations = [];

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) {
    evaluations.add(machine);
    return assessment;
  }
}

final class _VerifyingAcquirer implements FirmwareManagedPackageAcquirer {
  _VerifyingAcquirer({required this.packages, this.corrupt = false});

  final Map<String, SyntheticPackage> packages;
  final bool corrupt;

  /// While set, the next [acquire] throws this instead of answering.
  Object? failNext;
  int calls = 0;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    calls++;
    final failure = failNext;
    if (failure != null) {
      failNext = null;
      throw failure;
    }
    final package = packages[candidate.releaseTag];
    if (package == null) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.pinnedCandidateMismatch,
        'no synthetic package for "${candidate.releaseTag}"',
      );
    }
    return syntheticAcquirer().verifyArchive(
      candidate: candidate,
      archiveBytes: corrupt
          ? _damaged(package.archiveBytes)
          : package.archiveBytes,
    );
  }

  List<int> _damaged(Uint8List archiveBytes) {
    final damaged = List<int>.of(archiveBytes);
    damaged[40] = damaged[40] ^ 0xff;
    return damaged;
  }
}

/// Returns a package the acquirer verified against a candidate of its own
/// choosing, so the service has to compare the returned pin itself.
final class _SubstitutingAcquirer implements FirmwareManagedPackageAcquirer {
  _SubstitutingAcquirer({required this.package, this.asCandidate});

  final SyntheticPackage package;
  final FirmwareReleaseCandidate Function(FirmwareReleaseCandidate candidate)?
  asCandidate;
  int calls = 0;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    calls++;
    return syntheticAcquirer().verifyArchive(
      candidate: asCandidate?.call(candidate) ?? package.candidate,
      archiveBytes: package.archiveBytes,
    );
  }
}

enum _UploadScript {
  succeed,
  failBeforeErase,
  wrongSessionThenErase,
  doubleApproval,
  indeterminateAfterErase,
  captureOnly,
  awaitThenErase,
  approveThenCancel,
  approveThenFailBeforeErase,
  throwBeforeErase,
  throwAfterErase,
}

/// Fake dispatch adapter: counts transfers, guard approvals and erase calls, and
/// models an adapter that calls the guard synchronously immediately before the
/// erase without awaiting in between.
final class _CountingUploader implements FirmwareManagedUploader {
  _CountingUploader({required this.boundary});

  FirmwareManagedEraseBoundary boundary;
  _UploadScript script = _UploadScript.succeed;

  int transfers = 0;
  int approvals = 0;
  int refusals = 0;
  int erases = 0;
  FirmwareManagedPreEraseGuard? captured;
  void Function()? atDispatch;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    transfers++;
    atDispatch?.call();
    switch (script) {
      case _UploadScript.succeed:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.succeeded();
      case _UploadScript.failBeforeErase:
        return const FirmwareManagedTransferOutcome.failedBeforeErase(
          'scripted pre-erase failure',
        );
      case _UploadScript.wrongSessionThenErase:
        try {
          _approve(guard);
        } on FirmwareManagedPreEraseRejected {
          refusals++;
          return const FirmwareManagedTransferOutcome.failedBeforeErase(
            'guard refused',
          );
        }
        erases++;
        return const FirmwareManagedTransferOutcome.succeeded();
      case _UploadScript.doubleApproval:
        _approve(guard);
        erases++;
        try {
          _approve(guard);
        } on FirmwareManagedPreEraseRejected {
          refusals++;
        }
        return const FirmwareManagedTransferOutcome.succeeded();
      case _UploadScript.indeterminateAfterErase:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.indeterminate(
          'scripted lost transfer',
        );
      case _UploadScript.captureOnly:
        captured = guard;
        return const FirmwareManagedTransferOutcome.cancelled();
      case _UploadScript.awaitThenErase:
        _approve(guard);
        await Future<void>.value();
        erases++;
        return const FirmwareManagedTransferOutcome.succeeded();
      case _UploadScript.approveThenCancel:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.cancelled(
          'scripted cancellation after the erase approval',
        );
      case _UploadScript.approveThenFailBeforeErase:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.failedBeforeErase(
          'scripted pre-erase failure reported after the erase approval',
        );
      case _UploadScript.throwBeforeErase:
        throw StateError(uploaderFaultMarker);
      case _UploadScript.throwAfterErase:
        _approve(guard);
        erases++;
        throw StateError(uploaderFaultMarker);
    }
  }

  void _approve(FirmwareManagedPreEraseGuard guard) {
    guard(boundary);
    approvals++;
  }
}

final class _FaultyActivationOperations
    implements FirmwareActivationFileOperations {
  _FaultyActivationOperations({this.failOnWrite});

  static const IoFirmwareActivationFileOperations _inner =
      IoFirmwareActivationFileOperations();

  final int? failOnWrite;
  int writes = 0;

  @override
  void writeStagedSync(String path, List<int> bytes) {
    writes++;
    if (failOnWrite == writes) {
      throw FileSystemException('injected staging write failure', path);
    }
    _inner.writeStagedSync(path, bytes);
  }

  @override
  void createDirectorySync(String path) => _inner.createDirectorySync(path);

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) =>
      _inner.readBytesBoundedSync(path, maxBytes: maxBytes);

  @override
  void renameSync(String from, String to) => _inner.renameSync(from, to);

  @override
  void deleteSync(String path) => _inner.deleteSync(path);
}

void main() {
  late Directory supportRoot;
  late FirmwareActivationStore store;
  late _FakeSessionReader reader;
  late _FakeEvaluator evaluator;
  late SyntheticPackage synthetic;
  late _VerifyingAcquirer acquirer;
  late _CountingUploader uploader;
  late FirmwareManagedApplyService service;
  var operationCounter = 0;

  FirmwareManagedApplyService buildService({
    FirmwareActivationStore? activationStore,
    FirmwareManagedPackageAcquirer? packageAcquirer,
    FirmwareManagedCompatibilityEvaluator? compatibility,
  }) => FirmwareManagedApplyService(
    activationStore: activationStore ?? store,
    sessionReader: reader,
    packageAcquirer: packageAcquirer ?? acquirer,
    compatibilityEvaluator: compatibility ?? evaluator,
    uploader: uploader,
    operationIdFactory: () => 'op-${++operationCounter}',
  );

  Future<FirmwareManagedProposal> readyProposal({
    FirmwareManagedApplyService? target,
    FirmwareReleaseCandidate? candidate,
  }) async {
    final result = await (target ?? service).prepare(
      candidate: candidate ?? synthetic.candidate,
    );
    expect(
      result.status,
      FirmwareManagedProposalStatus.ready,
      reason:
          'expected a ready proposal, got ${result.rejection?.code} '
          '${result.detail ?? ''}',
    );
    return result.proposal!;
  }

  List<String> warningCodesOf(FirmwareManagedProposal proposal) =>
      proposal.warningCodes;

  FirmwareActivationRecord? recordedState(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record : null;
  }

  setUp(() async {
    operationCounter = 0;
    supportRoot = await Directory.systemTemp.createTemp('firmware-managed-');
    store = FirmwareActivationStore(supportRoot: supportRoot.path);
    reader = _FakeSessionReader(de1Evidence());
    evaluator = _FakeEvaluator();
    synthetic = SyntheticPackage();
    acquirer = _VerifyingAcquirer(
      packages: {synthetic.candidate.releaseTag: synthetic},
    );
    uploader = _CountingUploader(boundary: boundaryFor());
    service = buildService();
  });

  tearDown(() async {
    if (supportRoot.existsSync()) {
      await supportRoot.delete(recursive: true);
    }
  });

  group('proposal eligibility', () {
    test('pins the exact candidate to the observed machine session', () async {
      final proposal = await readyProposal();

      expect(proposal.candidate.releaseTag, 'de1-stable-v1.2.3');
      expect(proposal.releaseTag, 'de1-stable-v1.2.3');
      expect(proposal.family, FirmwareReleaseFamily.de1);
      expect(proposal.channel, FirmwareReleaseChannel.stable);
      expect(proposal.expectedBuild, 1358);
      expect(proposal.pin.expectedBuild, 1358);
      expect(
        proposal.pin.descriptorSha256,
        synthetic.candidate.descriptorSha256,
      );
      expect(proposal.pin.archiveSha256, synthetic.candidate.archiveSha256);
      expect(
        proposal.pin.imageSha256,
        synthetic.candidate.descriptor.manifest.artifact.sha256,
      );
      expect(proposal.sessionId, sessionAlpha);
      expect(proposal.connectionGeneration, generationAlpha);
      expect(proposal.target.model, 'DE1Pro');
      expect(proposal.target.durableMachineId, de1DurableId);
      expect(proposal.package.imageByteLength, synthetic.imageBytes.length);
      expect(warningCodesOf(proposal), isEmpty);
      expect(uploader.transfers, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('rejects an unidentified machine before downloading', () async {
      reader.evidence = de1Evidence(family: null, model: null);

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(result.status, FirmwareManagedProposalStatus.rejected);
      expect(
        result.rejection,
        FirmwareManagedProposalRejection.machineNotIdentified,
      );
      expect(acquirer.calls, 0);
      expect(evaluator.evaluations, isEmpty);
    });

    test('rejects a different machine family', () async {
      reader.evidence = de1Evidence(family: FirmwareReleaseFamily.bengle);

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.wrongMachineFamily,
      );
      expect(acquirer.calls, 0);
    });

    test('rejects a model the candidate does not support', () async {
      reader.evidence = de1Evidence(model: 'DE1XXL');

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.modelNotSupported,
      );
      expect(acquirer.calls, 0);
    });

    test(
      'rejects a known incompatibility and cannot be acknowledged',
      () async {
        evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
          outcome: FirmwareManagedCompatibility.incompatible,
          reasonCodes: ['provisional_restriction'],
        );

        final result = await service.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.knownIncompatible,
        );
        expect(result.proposal, isNull);
        expect(acquirer.calls, 0);
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
      },
    );

    test('rejects an unsupported target without overriding it', () async {
      evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.unsupportedTarget,
        reasonCodes: ['variant_not_published'],
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.unsupportedTarget,
      );
      expect(uploader.erases, 0);
    });

    test('rejects malformed evaluator output instead of using it', () async {
      evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
        unknownCodes: ['Not A Code'],
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.invalidCompatibilityAssessment,
      );
      expect(acquirer.calls, 0);
    });

    test('rejects a corrupt package before any dispatch', () async {
      final corruptService = buildService(
        packageAcquirer: _VerifyingAcquirer(
          packages: {synthetic.candidate.releaseTag: synthetic},
          corrupt: true,
        ),
      );

      final result = await corruptService.prepare(
        candidate: synthetic.candidate,
      );

      expect(result.status, FirmwareManagedProposalStatus.rejected);
      expect(
        result.rejection,
        FirmwareManagedProposalRejection.packageNotVerified,
      );
      expect(
        result.detail,
        contains(FirmwarePackageRejection.archiveDigestMismatch.code),
      );
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState('op-1'), isNull);
    });

    test('warns about missing installed build and readback evidence', () async {
      reader.evidence = de1Evidence(
        installedBuild: null,
        installedSourceCommit: null,
        installedSourceDirty: null,
      );
      evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
        unknownCodes: ['compatibility_history'],
      );

      final proposal = await readyProposal();

      expect(warningCodesOf(proposal), [
        'compatibility_history',
        FirmwareManagedWarningCode.installedBuildUnknown,
        FirmwareManagedWarningCode.installedSourceReadbackUnknown,
      ]);
      expect(proposal.compatibilityUnknownCodes, ['compatibility_history']);
    });

    test('names a reinstall of the installed build', () async {
      reader.evidence = de1Evidence(installedBuild: 1358);

      final proposal = await readyProposal();

      expect(warningCodesOf(proposal), [
        FirmwareManagedWarningCode.reinstallSameBuild,
      ]);
    });

    test('names a downswitch to a lower build', () async {
      reader.evidence = de1Evidence(installedBuild: 1400);

      final proposal = await readyProposal();

      expect(warningCodesOf(proposal), [
        FirmwareManagedWarningCode.downswitchLowerBuild,
      ]);
    });

    test('refuses a new proposal while durable evidence is pending', () async {
      store.recordTransferIntent(
        operationId: 'previous-op',
        target: de1ActivationTarget(),
        pin: FirmwareActivationPin.fromCandidate(synthetic.candidate),
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.pendingOperationExists,
      );
      expect(acquirer.calls, 0);
    });

    test('admits one proposal at a time', () async {
      final entered = Completer<void>();
      reader.gate = Completer<void>();
      reader.entered = entered;
      final first = service.prepare(candidate: synthetic.candidate);
      await entered.future;

      final second = await service.prepare(candidate: synthetic.candidate);

      expect(
        second.rejection,
        FirmwareManagedProposalRejection.operationInProgress,
      );
      reader.gate!.complete();
      await first;
    });

    test('cancels before dispatch without durable evidence', () async {
      final cancellation = Completer<void>();
      final entered = Completer<void>();
      reader.gate = Completer<void>();
      reader.entered = entered;
      final pending = service.prepare(
        candidate: synthetic.candidate,
        cancellation: cancellation.future,
      );
      await entered.future;
      cancellation.complete();
      reader.gate!.complete();

      final result = await pending;

      expect(result.status, FirmwareManagedProposalStatus.cancelled);
      expect(result.proposal, isNull);
      expect(uploader.transfers, 0);
      expect(recordedState('op-1'), isNull);
    });
  });

  group('acknowledgement binding', () {
    test('refuses an apply without an acknowledgement', () async {
      final proposal = await readyProposal();

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: null,
      );

      expect(result.status, FirmwareManagedApplyStatus.rejected);
      expect(
        result.rejection,
        FirmwareManagedApplyRejection.acknowledgementRequired,
      );
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test(
      'refuses a previous candidate acknowledgement for a new candidate',
      () async {
        final second = SyntheticPackage(releaseVersion: '1.2.4');
        final twoPackages = _VerifyingAcquirer(
          packages: {
            synthetic.candidate.releaseTag: synthetic,
            second.candidate.releaseTag: second,
          },
        );
        service = buildService(packageAcquirer: twoPackages);

        final first = await readyProposal();
        final firstAcknowledgement = service.acknowledge(first);
        final firstApply = await service.apply(
          proposal: first,
          acknowledgement: firstAcknowledgement,
        );
        expect(firstApply.status, FirmwareManagedApplyStatus.staged);
        expect(uploader.erases, 1);

        reader.evidence = de1Evidence(durableMachineId: 'DE1-0099-OPAQUE');
        final next = await readyProposal(candidate: second.candidate);
        expect(next.operationId, isNot(first.operationId));
        final secondApply = await service.apply(
          proposal: next,
          acknowledgement: firstAcknowledgement,
        );

        expect(
          secondApply.rejection,
          FirmwareManagedApplyRejection.acknowledgementNotCurrent,
        );
        expect(uploader.transfers, 1);
        expect(uploader.erases, 1);
        expect(recordedState(next.operationId), isNull);
      },
    );

    test('refuses a superseded acknowledgement', () async {
      final proposal = await readyProposal();
      final firstAcknowledgement = service.acknowledge(proposal);
      final secondAcknowledgement = service.acknowledge(proposal);

      final stale = await service.apply(
        proposal: proposal,
        acknowledgement: firstAcknowledgement,
      );

      expect(
        stale.rejection,
        FirmwareManagedApplyRejection.acknowledgementUsed,
      );
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);

      final current = await service.apply(
        proposal: proposal,
        acknowledgement: secondAcknowledgement,
      );
      expect(current.status, FirmwareManagedApplyStatus.staged);
      expect(uploader.erases, 1);
    });

    test('refuses an acknowledgement once the session changed', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      reader.evidence = de1Evidence(sessionId: sessionBeta);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.sessionChanged);
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test(
      'refuses an acknowledgement once the connection generation changed',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);
        reader.evidence = de1Evidence(connectionGeneration: generationBeta);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(
          result.rejection,
          FirmwareManagedApplyRejection.connectionGenerationChanged,
        );
        expect(uploader.erases, 0);
      },
    );

    test(
      'refuses an acknowledgement once the machine identity changed',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);
        reader.evidence = de1Evidence(durableMachineId: 'DE1-0099-OPAQUE');

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.rejection, FirmwareManagedApplyRejection.machineChanged);
        expect(uploader.erases, 0);
        expect(recordedState(proposal.operationId), isNull);
      },
    );

    test(
      'refuses an acknowledgement once the observed warnings changed',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);
        reader.evidence = de1Evidence(installedBuild: 1400);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
        expect(uploader.erases, 0);
      },
    );

    test(
      'refuses an acknowledgement once the target became incompatible',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);
        evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
          outcome: FirmwareManagedCompatibility.incompatible,
          reasonCodes: ['provisional_restriction'],
        );

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(
          result.rejection,
          FirmwareManagedApplyRejection.knownIncompatible,
        );
        expect(uploader.erases, 0);
      },
    );

    test('admits one apply at a time', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      final entered = Completer<void>();
      reader.gate = Completer<void>();
      reader.entered = entered;
      final first = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      await entered.future;

      final second = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(second.rejection, FirmwareManagedApplyRejection.applyInFlight);
      expect(uploader.transfers, 0);
      reader.gate!.complete();
      await first;
    });
  });

  group('dispatch ordering and persistence', () {
    test('records intent, transfers once, then records staged', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      FirmwareActivationState? stateAtDispatch;
      uploader.atDispatch = () {
        stateAtDispatch = recordedState(proposal.operationId)?.state;
      };

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(stateAtDispatch, FirmwareActivationState.transferIntent);
      expect(uploader.transfers, 1);
      expect(uploader.approvals, 1);
      expect(uploader.erases, 1);
      expect(result.status, FirmwareManagedApplyStatus.staged);
      expect(result.activation?.state, FirmwareActivationState.staged);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.staged,
      );
      expect(result.activation?.pin.imageSha256, proposal.pin.imageSha256);
    });

    test(
      'reports a pre-erase failure as not started and never staged',
      () async {
        uploader.script = _UploadScript.failBeforeErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(uploader.erases, 0);
        expect(recordedState(proposal.operationId), isNull);
      },
    );

    test(
      'refuses erase when the session changed at the erase boundary',
      () async {
        uploader.boundary = boundaryFor(sessionId: sessionBeta);
        uploader.script = _UploadScript.wrongSessionThenErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(uploader.refusals, 1);
        expect(uploader.erases, 0);
        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(recordedState(proposal.operationId), isNull);
      },
    );

    test('approves exactly one erase per operation', () async {
      uploader.script = _UploadScript.doubleApproval;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(uploader.approvals, 1);
      expect(uploader.refusals, 1);
      expect(uploader.erases, 1);
      expect(result.status, FirmwareManagedApplyStatus.staged);
    });

    test('refuses the guard once the operation finished', () async {
      uploader.script = _UploadScript.captureOnly;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      expect(result.status, FirmwareManagedApplyStatus.notStarted);
      expect(uploader.erases, 0);

      expect(
        () => uploader.captured!(boundaryFor()),
        throwsA(
          isA<FirmwareManagedPreEraseRejected>().having(
            (rejection) => rejection.reason,
            'reason',
            FirmwareManagedPreEraseRejection.notArmed,
          ),
        ),
      );
    });

    test('never stages an indeterminate transfer nor retries it', () async {
      uploader.script = _UploadScript.indeterminateAfterErase;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.status, FirmwareManagedApplyStatus.indeterminate);
      expect(uploader.erases, 1);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );

      final retry = await service.prepare(candidate: synthetic.candidate);
      expect(
        retry.rejection,
        FirmwareManagedProposalRejection.pendingOperationExists,
      );
      expect(uploader.transfers, 1);
    });

    test(
      'does not resume a pending intent on a new service instance',
      () async {
        store.recordTransferIntent(
          operationId: 'crashed-op',
          target: de1ActivationTarget(),
          pin: FirmwareActivationPin.fromCandidate(synthetic.candidate),
        );
        final restarted = buildService();

        final result = await restarted.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.pendingOperationExists,
        );
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
        expect(
          recordedState('crashed-op')?.state,
          FirmwareActivationState.transferIntent,
        );
      },
    );

    test('reports a refused intent write without dispatching', () async {
      final faulty = FirmwareActivationStore(
        supportRoot: supportRoot.path,
        operations: _FaultyActivationOperations(failOnWrite: 1),
      );
      service = buildService(activationStore: faulty);
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(
        result.rejection,
        FirmwareManagedApplyRejection.intentWriteRejected,
      );
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('never claims staged when the staged write is refused', () async {
      final faulty = FirmwareActivationStore(
        supportRoot: supportRoot.path,
        operations: _FaultyActivationOperations(failOnWrite: 2),
      );
      service = buildService(activationStore: faulty);
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.status, FirmwareManagedApplyStatus.stagedWriteRejected);
      expect(result.isStaged, isFalse);
      expect(result.activation?.state, FirmwareActivationState.transferIntent);
      expect(uploader.erases, 1);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('cancels after the intent check and before dispatch', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      final cancellation = Completer<void>();
      final entered = Completer<void>();
      reader.gate = Completer<void>();
      reader.entered = entered;
      final pending = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
        cancellation: cancellation.future,
      );
      await entered.future;
      cancellation.complete();
      reader.gate!.complete();

      final result = await pending;

      expect(result.status, FirmwareManagedApplyStatus.rejected);
      expect(result.rejection, FirmwareManagedApplyRejection.cancelled);
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test(
      'cannot stop an adapter that awaits between approval and erase',
      () async {
        uploader.script = _UploadScript.awaitThenErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(uploader.erases, 1);
        expect(result.status, FirmwareManagedApplyStatus.staged);
      },
    );
  });

  group('candidate fidelity', () {
    test('refuses a verified package pinned to another candidate', () async {
      final other = SyntheticPackage(releaseVersion: '1.2.4');
      service = buildService(
        packageAcquirer: _SubstitutingAcquirer(package: other),
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.packageCandidateMismatch,
      );
      expect(result.proposal, isNull);
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState('op-1'), isNull);
    });

    test('refuses a package with another release or asset identity', () async {
      service = buildService(
        packageAcquirer: _SubstitutingAcquirer(
          package: synthetic,
          asCandidate: (candidate) => candidateWithIdentity(
            candidate,
            releaseId: 9999,
            archiveAssetId: 9998,
          ),
        ),
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.packageCandidateMismatch,
      );
      expect(result.proposal, isNull);
      expect(uploader.transfers, 0);
      expect(recordedState('op-1'), isNull);
    });

    test('refuses a package with another descriptor content pin', () async {
      service = buildService(
        packageAcquirer: _SubstitutingAcquirer(
          package: synthetic,
          asCandidate: (candidate) =>
              candidateWithIdentity(candidate, descriptorSha256: '0' * 64),
        ),
      );

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.packageCandidateMismatch,
      );
      expect(uploader.transfers, 0);
    });

    test(
      'refuses a package whose candidate differs only in release version',
      () async {
        service = buildService(
          packageAcquirer: _SubstitutingAcquirer(
            package: synthetic,
            asCandidate: (candidate) => candidateWithIdentity(
              candidate,
              releaseVersion: FirmwareReleaseVersion.parse('1.2.3+build.9'),
            ),
          ),
        );

        final result = await service.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.packageCandidateMismatch,
        );
        expect(result.proposal, isNull);
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
      },
    );

    test(
      'refuses a package whose candidate differs only in prerelease flag',
      () async {
        service = buildService(
          packageAcquirer: _SubstitutingAcquirer(
            package: synthetic,
            asCandidate: (candidate) =>
                candidateWithIdentity(candidate, isPrerelease: true),
          ),
        );

        final result = await service.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.packageCandidateMismatch,
        );
        expect(result.proposal, isNull);
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
      },
    );

    test('refuses a requested candidate whose release version disagrees with '
        'its descriptor', () async {
      final requested = candidateWithIdentity(
        synthetic.candidate,
        releaseVersion: FirmwareReleaseVersion.parse('1.2.4'),
      );

      final result = await service.prepare(candidate: requested);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.candidateNotPinned,
      );
      expect(result.proposal, isNull);
      expect(reader.reads, 0);
      expect(acquirer.calls, 0);
      expect(uploader.transfers, 0);
    });

    test('refuses a requested candidate whose prerelease flag disagrees with '
        'its channel', () async {
      final requested = candidateWithIdentity(
        synthetic.candidate,
        isPrerelease: true,
      );

      final result = await service.prepare(candidate: requested);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.candidateNotPinned,
      );
      expect(result.proposal, isNull);
      expect(reader.reads, 0);
      expect(acquirer.calls, 0);
      expect(uploader.transfers, 0);
    });

    test('exposes the installed readback behind a reinstall', () async {
      reader.evidence = de1Evidence(
        installedBuild: 1358,
        installedSourceCommit: '  abc1234  ',
        installedSourceDirty: true,
      );

      final proposal = await readyProposal();

      expect(proposal.installedBuild, 1358);
      expect(proposal.installedSourceCommit, 'abc1234');
      expect(proposal.installedSourceDirty, isTrue);
      expect(warningCodesOf(proposal), [
        FirmwareManagedWarningCode.reinstallSameBuild,
      ]);
    });

    test('refuses an apply once the installed build changed within the '
        'downswitch category', () async {
      reader.evidence = de1Evidence(installedBuild: 1400);
      final proposal = await readyProposal();
      expect(warningCodesOf(proposal), [
        FirmwareManagedWarningCode.downswitchLowerBuild,
      ]);
      final acknowledgement = service.acknowledge(proposal);
      reader.evidence = de1Evidence(installedBuild: 1450);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('refuses an apply once the installed source commit changed', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      reader.evidence = de1Evidence(installedSourceCommit: 'def5678');

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('refuses an apply once the source readback became dirty', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      reader.evidence = de1Evidence(installedSourceDirty: true);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
      expect(uploader.erases, 0);
    });

    test('refuses an apply once the compatibility facts changed', () async {
      final proposal = await readyProposal();
      expect(proposal.compatibilityReasonCodes, isEmpty);
      final acknowledgement = service.acknowledge(proposal);
      evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
        reasonCodes: ['provisional_restriction'],
      );

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('refuses an apply once the evaluator adds an unknown code the '
        'warnings already cover', () async {
      reader.evidence = de1Evidence(installedBuild: null);
      final proposal = await readyProposal();
      expect(proposal.warningCodes, [
        FirmwareManagedWarningCode.installedBuildUnknown,
      ]);
      expect(proposal.compatibilityUnknownCodes, isEmpty);
      final acknowledgement = service.acknowledge(proposal);
      evaluator.assessment = const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
        unknownCodes: [FirmwareManagedWarningCode.installedBuildUnknown],
      );

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.rejection, FirmwareManagedApplyRejection.warningsChanged);
      expect(uploader.transfers, 0);
      expect(uploader.erases, 0);
      expect(recordedState(proposal.operationId), isNull);
    });

    test(
      'warns about an absent durable identity while staying session-bound',
      () async {
        reader.evidence = de1Evidence(durableMachineId: null);

        final proposal = await readyProposal();

        expect(warningCodesOf(proposal), [
          FirmwareManagedWarningCode.durableIdentityUnknown,
        ]);
        expect(proposal.target.durableMachineId, isNull);
        expect(proposal.target.hasDurableIdentity, isFalse);
        expect(proposal.sessionId, sessionAlpha);
        expect(proposal.connectionGeneration, generationAlpha);

        final acknowledgement = service.acknowledge(proposal);
        reader.evidence = de1Evidence(
          durableMachineId: null,
          sessionId: sessionBeta,
        );
        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.rejection, FirmwareManagedApplyRejection.sessionChanged);
        expect(uploader.erases, 0);
      },
    );
  });

  group('terminal truth', () {
    test(
      'reports a cancellation after the approval as indeterminate',
      () async {
        uploader.script = _UploadScript.approveThenCancel;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(uploader.approvals, 1);
        expect(uploader.erases, 1);
        expect(result.status, FirmwareManagedApplyStatus.indeterminate);
        expect(result.isStaged, isFalse);
        expect(
          recordedState(proposal.operationId)?.state,
          FirmwareActivationState.transferIntent,
        );
      },
    );

    test('reports a pre-erase failure reported after the approval as '
        'indeterminate', () async {
      uploader.script = _UploadScript.approveThenFailBeforeErase;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(uploader.erases, 1);
      expect(result.status, FirmwareManagedApplyStatus.indeterminate);
      expect(result.isStaged, isFalse);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('reports a cancellation before the approval as no start', () async {
      uploader.script = _UploadScript.captureOnly;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(uploader.approvals, 0);
      expect(uploader.erases, 0);
      expect(result.status, FirmwareManagedApplyStatus.notStarted);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
      expect(recordedState(proposal.operationId), isNull);
    });

    test('reports an adapter fault before the approval as no start', () async {
      uploader.script = _UploadScript.throwBeforeErase;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(uploader.erases, 0);
      expect(result.status, FirmwareManagedApplyStatus.notStarted);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
      expect(result.detail, contains('uploader_failed'));
      expect(result.detail, isNot(contains(uploaderFaultMarker)));
      expect(recordedState(proposal.operationId), isNull);
    });

    test(
      'reports an adapter fault after the approval as indeterminate',
      () async {
        uploader.script = _UploadScript.throwAfterErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(uploader.erases, 1);
        expect(result.status, FirmwareManagedApplyStatus.indeterminate);
        expect(result.isStaged, isFalse);
        expect(result.detail, contains('uploader_failed'));
        expect(result.detail, isNot(contains(uploaderFaultMarker)));
        expect(
          recordedState(proposal.operationId)?.state,
          FirmwareActivationState.transferIntent,
        );
      },
    );
  });

  group('no-start cleanup and terminal replacement', () {
    void recordPreviousStaged(String operationId, FirmwareActivationPin pin) {
      store.recordTransferIntent(
        operationId: operationId,
        target: de1ActivationTarget(),
        pin: pin,
      );
      store.recordStaged(
        operationId: operationId,
        target: de1ActivationTarget(),
        pin: pin,
      );
    }

    test(
      'releases the exact intent when the transfer could not erase',
      () async {
        uploader.script = _UploadScript.failBeforeErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
        expect(result.cleanupRejection, isNull);
        expect(uploader.erases, 0);
        expect(recordedState(proposal.operationId), isNull);

        final next = await readyProposal();
        expect(next.operationId, isNot(proposal.operationId));
        expect(uploader.transfers, 1);
      },
    );

    test(
      'reports a refused intent release instead of claiming cleanup',
      () async {
        service = buildService(
          activationStore: FirmwareActivationStore(
            supportRoot: supportRoot.path,
            operations: _FaultyActivationOperations(failOnWrite: 2),
          ),
        );
        uploader.script = _UploadScript.failBeforeErase;
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(result.status, FirmwareManagedApplyStatus.notStarted);
        expect(
          result.intentCleanup,
          FirmwareManagedIntentCleanup.releaseFailed,
        );
        expect(
          result.cleanupRejection,
          FirmwareActivationWriteRejection.writeFailed,
        );
        expect(
          recordedState(proposal.operationId)?.state,
          FirmwareActivationState.transferIntent,
        );

        final retry = await service.prepare(candidate: synthetic.candidate);
        expect(
          retry.rejection,
          FirmwareManagedProposalRejection.pendingOperationExists,
        );
      },
    );

    test('keeps the intent when the erase may already have happened', () async {
      uploader.script = _UploadScript.approveThenCancel;
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);

      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.status, FirmwareManagedApplyStatus.indeterminate);
      expect(result.intentCleanup, FirmwareManagedIntentCleanup.retained);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('allows a new proposal after a verified terminal activation and '
        'supersedes that record on intent', () async {
      final pin = FirmwareActivationPin.fromCandidate(synthetic.candidate);
      recordPreviousStaged('previous-op', pin);
      store.recordVerifiedActive(
        operationId: 'previous-op',
        target: de1ActivationTarget(),
        pin: pin,
      );

      final proposal = await readyProposal();

      expect(proposal.priorTerminalActivation?.operationId, 'previous-op');
      expect(
        proposal.priorTerminalActivation?.state,
        FirmwareActivationState.verifiedActive,
      );

      final acknowledgement = service.acknowledge(proposal);
      final result = await service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );

      expect(result.status, FirmwareManagedApplyStatus.staged);
      expect(recordedState('previous-op'), isNull);
      expect(
        recordedState(proposal.operationId)?.state,
        FirmwareActivationState.staged,
      );
    });

    test(
      'keeps staged evidence blocking a new proposal across a restart',
      () async {
        final pin = FirmwareActivationPin.fromCandidate(synthetic.candidate);
        recordPreviousStaged('previous-op', pin);
        final restarted = buildService();

        final result = await restarted.prepare(candidate: synthetic.candidate);

        expect(
          result.rejection,
          FirmwareManagedProposalRejection.pendingOperationExists,
        );
        expect(
          recordedState('previous-op')?.state,
          FirmwareActivationState.staged,
        );
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
      },
    );
  });

  group('injected faults', () {
    test('reports a throwing session reader as a typed rejection', () async {
      reader.failNext = StateError(uploaderFaultMarker);

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.sessionReadFailed,
      );
      expect(result.detail, contains('machine_evidence_read_failed'));
      expect(result.detail, isNot(contains(uploaderFaultMarker)));
      expect(acquirer.calls, 0);
      expect(uploader.transfers, 0);
    });

    test('reports a throwing acquirer as a typed rejection', () async {
      acquirer.failNext = StateError(uploaderFaultMarker);

      final result = await service.prepare(candidate: synthetic.candidate);

      expect(
        result.rejection,
        FirmwareManagedProposalRejection.packageAcquisitionFailed,
      );
      expect(result.detail, contains('package_acquisition_failed'));
      expect(result.detail, isNot(contains(uploaderFaultMarker)));
      expect(uploader.transfers, 0);
      expect(recordedState('op-1'), isNull);
    });

    test(
      'reports a throwing session reader during apply before any write',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);
        reader.failNext = StateError(uploaderFaultMarker);

        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(
          result.rejection,
          FirmwareManagedApplyRejection.sessionReadFailed,
        );
        expect(result.detail, contains('machine_evidence_read_failed'));
        expect(result.detail, isNot(contains(uploaderFaultMarker)));
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
        expect(recordedState(proposal.operationId), isNull);
      },
    );
  });

  group('ephemeral lifecycle', () {
    test('reports how it holds a proposal without changing it', () async {
      final proposal = await readyProposal();

      expect(
        service.proposalState(proposal),
        FirmwareManagedProposalState.current,
      );

      service.discard(proposal);

      expect(
        service.proposalState(proposal),
        FirmwareManagedProposalState.absent,
      );
    });

    test('reports a proposal another service holds as absent', () async {
      final proposal = await readyProposal();
      final other = await readyProposal(target: buildService());

      expect(service.proposalState(other), FirmwareManagedProposalState.absent);
      expect(
        service.proposalState(proposal),
        FirmwareManagedProposalState.current,
      );
    });

    test('refuses a superseding acknowledgement or discard while a confirmed '
        'apply is in flight', () async {
      final proposal = await readyProposal();
      final acknowledgement = service.acknowledge(proposal);
      final entered = Completer<void>();
      reader.gate = Completer<void>();
      reader.entered = entered;
      final pending = service.apply(
        proposal: proposal,
        acknowledgement: acknowledgement,
      );
      await entered.future;

      expect(() => service.acknowledge(proposal), throwsStateError);
      expect(() => service.discard(proposal), throwsStateError);
      expect(
        service.proposalState(proposal),
        FirmwareManagedProposalState.applying,
      );

      reader.gate!.complete();
      final result = await pending;

      expect(result.status, FirmwareManagedApplyStatus.staged);
      expect(uploader.transfers, 1);
      expect(uploader.erases, 1);
      expect(
        service.proposalState(proposal),
        FirmwareManagedProposalState.absent,
      );
    });

    test(
      'discards an abandoned proposal without writing or dispatching',
      () async {
        final proposal = await readyProposal();
        final acknowledgement = service.acknowledge(proposal);

        service.discard(proposal);

        expect(() => service.acknowledge(proposal), throwsStateError);
        expect(() => service.discard(proposal), throwsStateError);
        final result = await service.apply(
          proposal: proposal,
          acknowledgement: acknowledgement,
        );

        expect(
          result.rejection,
          FirmwareManagedApplyRejection.proposalNotCurrent,
        );
        expect(uploader.transfers, 0);
        expect(uploader.erases, 0);
        expect(recordedState(proposal.operationId), isNull);

        final next = await readyProposal();
        expect(next.operationId, isNot(proposal.operationId));
        expect(uploader.transfers, 0);
        expect(recordedState(next.operationId), isNull);
      },
    );
  });
}
