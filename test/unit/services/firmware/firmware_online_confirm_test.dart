import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'package_fixtures.dart';

const String _sessionId = 'session-confirm';
const String _durableMachineId = 'DE1-0042-OPAQUE';
const int _connectionGeneration = 7;
const Duration _lifetime = Duration(minutes: 2);
final DateTime _startedAt = DateTime.utc(2026, 4, 5, 6, 7, 8);

FirmwareManagedMachineEvidence _de1Evidence({
  int? installedBuild = 1300,
  String? installedSourceCommit = 'abc1234',
  bool? installedSourceDirty = false,
  String sessionId = _sessionId,
}) => FirmwareManagedMachineEvidence(
  family: FirmwareReleaseFamily.de1,
  model: 'DE1Pro',
  durableMachineId: _durableMachineId,
  sessionId: sessionId,
  connectionGeneration: _connectionGeneration,
  installedBuild: installedBuild,
  installedSourceCommit: installedSourceCommit,
  installedSourceDirty: installedSourceDirty,
);

FirmwareManagedEraseBoundary _boundary({
  String sessionId = _sessionId,
  int connectionGeneration = _connectionGeneration,
  String? durableMachineId = _durableMachineId,
}) => FirmwareManagedEraseBoundary(
  sessionId: sessionId,
  connectionGeneration: connectionGeneration,
  durableMachineId: durableMachineId,
);

/// The candidate identity a preview publishes for [candidate], parsed by the
/// same strict parser a client submits it back through.
FirmwareOnlineCandidateIdentity _identityOf(
  FirmwareReleaseCandidate candidate,
) => FirmwareOnlineCandidateIdentity.fromJson(_identityJsonOf(candidate));

Map<String, Object?> _identityJsonOf(FirmwareReleaseCandidate candidate) => {
  'repository': candidate.repository,
  'releaseId': candidate.releaseId,
  'releaseTag': candidate.releaseTag,
  'releaseVersion': candidate.releaseVersion.toString(),
  'machineFamily': candidate.family.wireName,
  'channel': candidate.channel.wireName,
  'isPrerelease': candidate.isPrerelease,
  'descriptorAssetId': candidate.descriptorAssetId,
  'descriptorByteLength': candidate.descriptorByteLength,
  'descriptorSha256': candidate.descriptorSha256,
  'archiveAssetId': candidate.archiveAssetId,
  'archiveByteLength': candidate.archiveByteLength,
  'archiveSha256': candidate.archiveSha256,
};

final class _Discovery {
  FirmwareReleaseCheck? answer;
  final List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> calls = [];

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    calls.add((family, channel));
    final current = answer;
    if (current == null) {
      return FirmwareReleaseCheck(
        family: family,
        channel: channel,
        status: FirmwareReleaseCheckStatus.nonePublished,
        checkedAt: _startedAt,
        age: Duration.zero,
      );
    }
    return current;
  }
}

final class _FakeSessionReader implements FirmwareManagedSessionReader {
  _FakeSessionReader(this.evidence);

  FirmwareManagedMachineEvidence evidence;
  int reads = 0;
  Completer<void>? gate;
  Completer<void>? entered;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    reads++;
    final pending = gate;
    if (pending != null) {
      final enteredGate = entered;
      if (enteredGate != null && !enteredGate.isCompleted) {
        enteredGate.complete();
      }
      await pending.future;
    }
    return evidence;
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

/// The real bounded verification path over a synthetic package.
final class _VerifyingAcquirer implements FirmwareManagedPackageAcquirer {
  _VerifyingAcquirer({required this.packages});

  final Map<String, SyntheticPackage> packages;
  int calls = 0;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    calls++;
    final package = packages[candidate.releaseTag];
    if (package == null) {
      return FirmwarePackageResult.rejected(
        FirmwarePackageRejection.pinnedCandidateMismatch,
        'no synthetic package for "${candidate.releaseTag}"',
      );
    }
    return syntheticAcquirer().verifyArchive(
      candidate: candidate,
      archiveBytes: package.archiveBytes,
    );
  }
}

enum _UploadScript {
  succeed,
  failBeforeErase,
  indeterminateAfterErase,
  wrongBoundaryThenErase,
}

/// Fake dispatch adapter that counts every transfer, guard call and erase and
/// calls the guard synchronously immediately before its erase.
final class _CountingUploader implements FirmwareManagedUploader {
  _CountingUploader({required this.boundary});

  FirmwareManagedEraseBoundary boundary;
  _UploadScript script = _UploadScript.succeed;

  int transfers = 0;
  int approvals = 0;
  int refusals = 0;
  int erases = 0;
  final List<String> transferTags = [];

  /// Holds this transfer before it approves its erase, so a test can let another
  /// operation's cancellation fire while this one is mid-transfer.
  Completer<void>? gate;
  Completer<void>? entered;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    transfers++;
    transferTags.add(package.candidate.releaseTag);
    final pending = gate;
    if (pending != null) {
      final enteredGate = entered;
      if (enteredGate != null && !enteredGate.isCompleted) {
        enteredGate.complete();
      }
      await pending.future;
    }
    switch (script) {
      case _UploadScript.succeed:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.succeeded();
      case _UploadScript.failBeforeErase:
        return const FirmwareManagedTransferOutcome.failedBeforeErase(
          'scripted pre-erase failure',
        );
      case _UploadScript.indeterminateAfterErase:
        _approve(guard);
        erases++;
        return const FirmwareManagedTransferOutcome.indeterminate(
          'scripted lost transfer',
        );
      case _UploadScript.wrongBoundaryThenErase:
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

/// Forwards every ownership question to the real managed service and counts the
/// calls, so a test can prove a refusal never reached the delegate while every
/// answer about ownership stays the real service's.
final class _CountingDelegate implements FirmwareManagedProposalDelegate {
  _CountingDelegate(this.service);

  final FirmwareManagedApplyService service;
  FirmwareManagedProposal? prepared;
  int prepares = 0;
  int acknowledgements = 0;
  int applies = 0;
  int discards = 0;

  /// Holds every apply here before the real managed apply is invoked, so a test
  /// can observe the window between this library's admission and the delegate's
  /// own apply.
  Completer<void>? applyGate;
  Completer<void>? applyEntered;

  /// Holds an already finished real apply here before returning its result, so
  /// a test can observe the window between the managed apply finishing and this
  /// wrapper reporting it.
  Completer<void>? applyReturnGate;
  Completer<void>? applyReturnEntered;

  /// Throws from apply instead of forwarding it, while every ownership answer
  /// still comes from the real service that holds the proposal.
  bool faultOnApply = false;

  @override
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    prepares++;
    final result = await service.prepare(
      candidate: candidate,
      cancellation: cancellation,
    );
    final proposal = result.proposal;
    if (proposal != null) prepared = proposal;
    return result;
  }

  @override
  FirmwareManagedProposalState proposalState(
    FirmwareManagedProposal proposal,
  ) => service.proposalState(proposal);

  @override
  FirmwareManagedAcknowledgement acknowledge(FirmwareManagedProposal proposal) {
    acknowledgements++;
    return service.acknowledge(proposal);
  }

  @override
  Future<FirmwareManagedApplyResult> apply({
    required FirmwareManagedProposal proposal,
    required FirmwareManagedAcknowledgement? acknowledgement,
    Future<void>? cancellation,
  }) async {
    applies++;
    final entered = applyEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final gate = applyGate;
    if (gate != null) await gate.future;
    if (faultOnApply) throw StateError('injected delegate apply fault');
    final result = await service.apply(
      proposal: proposal,
      acknowledgement: acknowledgement,
      cancellation: cancellation,
    );
    final returnEntered = applyReturnEntered;
    if (returnEntered != null && !returnEntered.isCompleted) {
      returnEntered.complete();
    }
    final returnGate = applyReturnGate;
    if (returnGate != null) await returnGate.future;
    return result;
  }

  @override
  void discard(FirmwareManagedProposal proposal) {
    discards++;
    service.discard(proposal);
  }
}

final class _Clock {
  _Clock(this.current);

  DateTime current;

  DateTime call() => current;

  void advance(Duration duration) => current = current.add(duration);
}

final class _Harness {
  _Harness({
    required this.supportRoot,
    required this.store,
    required this.discovery,
    required this.reader,
    required this.acquirer,
    required this.evaluator,
    required this.uploader,
    required this.clock,
    required this.delegate,
    required this.previews,
    required this.synthetic,
  });

  final Directory supportRoot;
  final FirmwareActivationStore store;
  final _Discovery discovery;
  final _FakeSessionReader reader;
  final _VerifyingAcquirer acquirer;
  final _FakeEvaluator evaluator;
  final _CountingUploader uploader;
  final _Clock clock;
  final _CountingDelegate delegate;
  final FirmwareOnlinePreviewService previews;
  SyntheticPackage synthetic;
  int applies = 0;

  /// The preview a caller would receive from `prepare`, with the exact candidate
  /// fields and warning codes it published.
  Future<FirmwareOnlinePreview> prepared({SyntheticPackage? package}) async {
    final target = package ?? synthetic;
    final result = await previews.prepare(
      candidate: _identityOf(target.candidate),
    );
    expect(
      result.status,
      FirmwareOnlinePreviewStatus.prepared,
      reason: 'expected a prepared preview, got ${result.reason}',
    );
    return result.preview!;
  }

  FirmwareOnlineConfirmation confirmationOf(
    FirmwareOnlinePreview preview, {
    _ConfirmationOverrides overrides = const _ConfirmationOverrides(),
  }) => FirmwareOnlineConfirmation(
    operationId: overrides.operationId ?? preview.operationId,
    candidate: overrides.candidate ?? _identityOf(preview.candidate),
    warningCodes: overrides.warningCodes ?? preview.warningCodes,
    userConfirmed: overrides.userConfirmed,
  );

  Future<FirmwareOnlineConfirmResult> confirm(
    FirmwareOnlinePreview preview, {
    _ConfirmationOverrides overrides = const _ConfirmationOverrides(),
    Future<void>? cancellation,
  }) => previews.confirm(
    confirmation: confirmationOf(preview, overrides: overrides),
    cancellation: cancellation,
  );

  FirmwareActivationRecord? recorded(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record : null;
  }

  List<String> persistedFiles() =>
      supportRoot
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path)
          .toList()
        ..sort();

  Future<void> close() async {
    if (supportRoot.existsSync()) await supportRoot.delete(recursive: true);
  }
}

final class _ConfirmationOverrides {
  const _ConfirmationOverrides({
    this.operationId,
    this.candidate,
    this.warningCodes,
    this.userConfirmed = true,
  });

  final String? operationId;
  final FirmwareOnlineCandidateIdentity? candidate;
  final List<String>? warningCodes;
  final bool userConfirmed;
}

Future<_Harness> _harness({int? stagedWriteFailOn}) async {
  final supportRoot = await Directory.systemTemp.createTemp(
    'firmware-online-confirm-',
  );
  final synthetic = SyntheticPackage();
  final discovery = _Discovery()
    ..answer = FirmwareReleaseCheck(
      family: FirmwareReleaseFamily.de1,
      channel: FirmwareReleaseChannel.stable,
      status: FirmwareReleaseCheckStatus.available,
      candidate: synthetic.candidate,
      checkedAt: _startedAt,
      age: Duration.zero,
    );
  final reader = _FakeSessionReader(_de1Evidence());
  final evaluator = _FakeEvaluator();
  final acquirer = _VerifyingAcquirer(
    packages: {synthetic.candidate.releaseTag: synthetic},
  );
  final uploader = _CountingUploader(boundary: _boundary());
  final clock = _Clock(_startedAt);
  var minted = 0;
  final applyService = FirmwareManagedApplyService(
    activationStore: FirmwareActivationStore(
      supportRoot: supportRoot.path,
      operations: stagedWriteFailOn == null
          ? const IoFirmwareActivationFileOperations()
          : _FaultyActivationOperations(failOnWrite: stagedWriteFailOn),
    ),
    sessionReader: reader,
    packageAcquirer: acquirer,
    compatibilityEvaluator: evaluator,
    uploader: uploader,
    operationIdFactory: () => 'op-${++minted}',
  );
  final delegate = _CountingDelegate(applyService);
  return _Harness(
    supportRoot: supportRoot,
    store: FirmwareActivationStore(supportRoot: supportRoot.path),
    discovery: discovery,
    reader: reader,
    acquirer: acquirer,
    evaluator: evaluator,
    uploader: uploader,
    clock: clock,
    delegate: delegate,
    previews: FirmwareOnlinePreviewService(
      discovery: discovery.check,
      delegate: delegate,
      clock: clock.call,
      lifetime: _lifetime,
    ),
    synthetic: synthetic,
  );
}

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  int? stagedWriteFailOn,
}) async {
  final harness = await _harness(stagedWriteFailOn: stagedWriteFailOn);
  try {
    await body(harness);
  } finally {
    await harness.close();
  }
}

/// Nothing was acknowledged, applied, transferred, approved or erased.
void _expectNoDelegateActivity(_Harness harness) {
  expect(harness.delegate.acknowledgements, 0, reason: 'acknowledged');
  expect(harness.delegate.applies, 0, reason: 'applied');
  expect(harness.uploader.transfers, 0, reason: 'transferred');
  expect(harness.uploader.approvals, 0, reason: 'guard approved');
  expect(harness.uploader.erases, 0, reason: 'erased');
}

void main() {
  group('confirmation admission', () {
    test('refuses a preview nobody affirmed explicitly', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();

        final result = await harness.confirm(
          preview,
          overrides: const _ConfirmationOverrides(userConfirmed: false),
        );

        expect(result.status, FirmwareOnlineConfirmStatus.refused);
        expect(
          result.reason,
          FirmwareOnlineConfirmRefusal.confirmationRequired,
        );
        expect(result.operationId, preview.operationId);
        _expectNoDelegateActivity(harness);
        expect(harness.reader.reads, 1);
        expect(harness.persistedFiles(), isEmpty);
      });
    });

    test('refuses candidate fields the preview did not return', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        final drifted = FirmwareOnlineCandidateIdentity.fromJson({
          ..._identityJsonOf(preview.candidate),
          'releaseId': 4243,
        });

        final result = await harness.confirm(
          preview,
          overrides: _ConfirmationOverrides(candidate: drifted),
        );

        expect(result.reason, FirmwareOnlineConfirmRefusal.candidateMismatch);
        _expectNoDelegateActivity(harness);
      });
    });

    test('refuses missing, extra and changed warning codes', () async {
      await _withHarness((harness) async {
        harness.reader.evidence = _de1Evidence(installedBuild: 1358);
        final preview = await harness.prepared();
        expect(preview.warningCodes, [
          FirmwareManagedWarningCode.reinstallSameBuild,
        ]);

        for (final submitted in <List<String>>[
          const [],
          const [
            FirmwareManagedWarningCode.reinstallSameBuild,
            FirmwareManagedWarningCode.durableIdentityUnknown,
          ],
          const [FirmwareManagedWarningCode.downswitchLowerBuild],
        ]) {
          final result = await harness.confirm(
            preview,
            overrides: _ConfirmationOverrides(warningCodes: submitted),
          );

          expect(
            result.reason,
            FirmwareOnlineConfirmRefusal.warningsMismatch,
            reason: 'submitted $submitted',
          );
        }
        _expectNoDelegateActivity(harness);
        expect(harness.persistedFiles(), isEmpty);
      });
    });

    test('refuses duplicate and malformed warning codes', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();

        final duplicate = await harness.confirm(
          preview,
          overrides: const _ConfirmationOverrides(
            warningCodes: [
              'installed_build_unknown',
              'installed_build_unknown',
            ],
          ),
        );
        expect(
          duplicate.reason,
          FirmwareOnlineConfirmRefusal.warningsDuplicate,
        );

        for (final code in <String>['', 'Not A Code', '1nstalled', 'a' * 65]) {
          final malformed = await harness.confirm(
            preview,
            overrides: _ConfirmationOverrides(warningCodes: [code]),
          );
          expect(
            malformed.reason,
            FirmwareOnlineConfirmRefusal.warningsMalformed,
            reason: 'code "$code"',
          );
        }
        _expectNoDelegateActivity(harness);
      });
    });

    test('accepts the previewed warning codes in any order', () async {
      await _withHarness((harness) async {
        harness.reader.evidence = _de1Evidence(
          installedBuild: null,
          installedSourceCommit: null,
          installedSourceDirty: null,
        );
        final preview = await harness.prepared();
        expect(preview.warningCodes, [
          FirmwareManagedWarningCode.installedBuildUnknown,
          FirmwareManagedWarningCode.installedSourceReadbackUnknown,
        ]);

        final result = await harness.confirm(
          preview,
          overrides: _ConfirmationOverrides(
            warningCodes: preview.warningCodes.reversed.toList(),
          ),
        );

        expect(result.status, FirmwareOnlineConfirmStatus.staged);
        expect(harness.uploader.transfers, 1);
      });
    });

    test('refuses an operation id no preview returned', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();

        for (final operationId in <String>['', 'op-999', 'x' * 129]) {
          final result = await harness.confirm(
            preview,
            overrides: _ConfirmationOverrides(operationId: operationId),
          );
          expect(
            result.reason,
            FirmwareOnlinePreviewRefusal.unknownOperation,
            reason: 'operation id "$operationId"',
          );
        }
        _expectNoDelegateActivity(harness);
        expect(harness.delegate.discards, 0);
      });
    });

    test('requires a fresh confirmation for the same release', () async {
      await _withHarness((harness) async {
        final first = await harness.prepared();
        expect(
          harness.previews.abandon(operationId: first.operationId).status,
          FirmwareOnlineAbandonStatus.abandoned,
        );
        final second = await harness.prepared();
        expect(second.operationId, isNot(first.operationId));

        final stale = await harness.confirm(first);
        expect(stale.reason, FirmwareOnlinePreviewRefusal.unknownOperation);
        _expectNoDelegateActivity(harness);

        final fresh = await harness.confirm(second);
        expect(fresh.status, FirmwareOnlineConfirmStatus.staged);
        expect(harness.uploader.transfers, 1);
      });
    });

    test('refuses an expired preview without touching the delegate', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        harness.clock.advance(_lifetime + const Duration(seconds: 1));

        final result = await harness.confirm(preview);

        expect(result.reason, FirmwareOnlinePreviewRefusal.expired);
        _expectNoDelegateActivity(harness);
        expect(harness.delegate.discards, 1);
        expect(harness.persistedFiles(), isEmpty);
      });
    });

    test('refuses a preview another owner already discarded', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        harness.delegate.service.discard(harness.delegate.prepared!);

        final result = await harness.confirm(preview);

        expect(result.reason, FirmwareOnlinePreviewRefusal.unknownOperation);
        _expectNoDelegateActivity(harness);

        final again = await harness.prepared();
        expect(again.operationId, isNot(preview.operationId));
      });
    });

    test(
      'refuses a machine state change between consent and dispatch',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.prepared();
          harness.reader.evidence = _de1Evidence(installedBuild: 1358);

          final result = await harness.confirm(preview);

          expect(result.status, FirmwareOnlineConfirmStatus.refused);
          expect(
            result.reason,
            FirmwareManagedApplyRejection.warningsChanged.code,
          );
          expect(harness.reader.reads, 2);
          expect(harness.uploader.transfers, 0);
          expect(harness.uploader.erases, 0);
          expect(harness.persistedFiles(), isEmpty);
        });
      },
    );
  });

  group('single-use claim', () {
    test(
      'acknowledges and applies exactly once for concurrent callers',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.prepared();
          final entered = Completer<void>();
          harness.reader
            ..entered = entered
            ..gate = Completer<void>();
          final first = harness.confirm(preview);
          await entered.future;

          final second = await harness.confirm(preview);

          expect(second.reason, FirmwareOnlineConfirmRefusal.confirmInProgress);
          expect(harness.delegate.acknowledgements, 1);
          expect(harness.delegate.applies, 1);

          harness.reader.gate!.complete();
          harness.reader.gate = null;
          final finished = await first;

          expect(finished.status, FirmwareOnlineConfirmStatus.staged);
          expect(harness.delegate.acknowledgements, 1);
          expect(harness.delegate.applies, 1);
          expect(harness.uploader.transfers, 1);
          expect(harness.uploader.approvals, 1);
          expect(harness.uploader.erases, 1);
        });
      },
    );

    test(
      'keeps preparation and abandonment exclusive while applying',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.prepared();
          final entered = Completer<void>();
          harness.reader
            ..entered = entered
            ..gate = Completer<void>();
          final confirming = harness.confirm(preview);
          await entered.future;

          final prepared = await harness.previews.prepare(
            candidate: _identityOf(harness.synthetic.candidate),
          );
          expect(prepared.reason, FirmwareOnlinePreviewRefusal.previewExists);

          final abandoned = harness.previews.abandon(
            operationId: preview.operationId,
          );
          expect(
            abandoned.reason,
            FirmwareOnlinePreviewRefusal.releaseInProgress,
          );
          expect(harness.delegate.discards, 0);

          harness.reader.gate!.complete();
          harness.reader.gate = null;
          expect((await confirming).status, FirmwareOnlineConfirmStatus.staged);
        });
      },
    );

    test('claims the preview before a delegate forwards the apply', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        final entered = Completer<void>();
        harness.delegate
          ..applyEntered = entered
          ..applyGate = Completer<void>();
        final first = harness.confirm(preview);
        await entered.future;

        final second = harness.confirm(preview);
        await Future<void>.delayed(Duration.zero);
        expect(
          harness.delegate.acknowledgements,
          1,
          reason: 'minted a second acknowledgement',
        );
        expect(harness.delegate.applies, 1, reason: 'submitted a second apply');
        expect(
          (await second).reason,
          FirmwareOnlineConfirmRefusal.confirmInProgress,
        );

        expect(
          harness.previews.abandon(operationId: preview.operationId).reason,
          FirmwareOnlinePreviewRefusal.releaseInProgress,
        );
        harness.clock.advance(_lifetime + const Duration(seconds: 1));
        expect(
          harness.previews.abandon(operationId: preview.operationId).reason,
          FirmwareOnlinePreviewRefusal.releaseInProgress,
        );
        final prepared = await harness.previews.prepare(
          candidate: _identityOf(harness.synthetic.candidate),
        );
        expect(prepared.reason, FirmwareOnlinePreviewRefusal.previewExists);
        expect(harness.delegate.discards, 0);
        expect(
          harness.delegate.proposalState(harness.delegate.prepared!),
          FirmwareManagedProposalState.current,
        );

        harness.delegate.applyGate!.complete();
        harness.delegate.applyGate = null;
        final finished = await first;

        expect(finished.status, FirmwareOnlineConfirmStatus.staged);
        expect(harness.delegate.acknowledgements, 1);
        expect(harness.delegate.applies, 1);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.approvals, 1);
        expect(harness.uploader.erases, 1);
      });
    });

    test(
      'keeps a finished apply claimed until the delegate returns it',
      () async {
        await _withHarness((harness) async {
          harness.uploader.script = _UploadScript.failBeforeErase;
          final preview = await harness.prepared();
          final applyReturned = Completer<void>();
          harness.delegate
            ..applyReturnEntered = applyReturned
            ..applyReturnGate = Completer<void>();
          final first = harness.confirm(preview);
          await applyReturned.future;
          expect(
            harness.delegate.proposalState(harness.delegate.prepared!),
            FirmwareManagedProposalState.absent,
            reason: 'the real managed apply had already finished',
          );

          final second = await harness.confirm(preview);
          expect(second.status, FirmwareOnlineConfirmStatus.refused);
          expect(second.reason, FirmwareOnlineConfirmRefusal.confirmInProgress);
          expect(harness.delegate.acknowledgements, 1);
          expect(harness.delegate.applies, 1);

          final prepared = await harness.previews.prepare(
            candidate: _identityOf(harness.synthetic.candidate),
          );
          expect(prepared.reason, FirmwareOnlinePreviewRefusal.previewExists);

          expect(
            harness.previews.abandon(operationId: preview.operationId).reason,
            FirmwareOnlinePreviewRefusal.releaseInProgress,
          );
          harness.clock.advance(_lifetime + const Duration(seconds: 1));
          expect(
            harness.previews.abandon(operationId: preview.operationId).reason,
            FirmwareOnlinePreviewRefusal.releaseInProgress,
          );
          expect(harness.delegate.discards, 0);

          harness.delegate.applyReturnGate!.complete();
          harness.delegate.applyReturnGate = null;
          final finished = await first;

          expect(finished.status, FirmwareOnlineConfirmStatus.notStarted);
          expect(
            finished.reason,
            FirmwareOnlineConfirmRefusal.transferNotStarted,
          );
          expect(finished.intentCleanup, FirmwareManagedIntentCleanup.released);
          expect(harness.uploader.transfers, 1);
          expect(harness.uploader.erases, 0);
          expect(harness.delegate.acknowledgements, 1);
          expect(harness.delegate.applies, 1);

          final next = await harness.prepared();
          expect(next.operationId, isNot(preview.operationId));
        });
      },
    );

    test('retains a delegated apply fault and never repeats it', () async {
      await _withHarness((harness) async {
        harness.delegate.faultOnApply = true;
        final preview = await harness.prepared();

        final result = await harness.confirm(preview);

        expect(result.status, FirmwareOnlineConfirmStatus.indeterminate);
        expect(result.reason, FirmwareOnlineConfirmRefusal.applyFailed);
        expect(result.detail, startsWith('apply_failed: '));
        expect(result.activation, isNull);
        expect(result.intentCleanup, FirmwareManagedIntentCleanup.retained);
        expect(harness.delegate.acknowledgements, 1);
        expect(harness.delegate.applies, 1);
        expect(harness.uploader.transfers, 0);
        expect(harness.uploader.approvals, 0);
        expect(harness.uploader.erases, 0);
        expect(harness.persistedFiles(), isEmpty);
        expect(
          harness.delegate.proposalState(harness.delegate.prepared!),
          FirmwareManagedProposalState.current,
        );

        final repeated = await harness.confirm(preview);
        expect(repeated.status, FirmwareOnlineConfirmStatus.refused);
        expect(
          repeated.reason,
          FirmwareOnlineConfirmRefusal.confirmAlreadySubmitted,
        );
        expect(harness.delegate.acknowledgements, 1);
        expect(harness.delegate.applies, 1);

        final prepared = await harness.previews.prepare(
          candidate: _identityOf(harness.synthetic.candidate),
        );
        expect(prepared.reason, FirmwareOnlinePreviewRefusal.previewExists);

        expect(
          harness.previews.abandon(operationId: preview.operationId).status,
          FirmwareOnlineAbandonStatus.abandoned,
        );
        expect(harness.delegate.discards, 1);
        expect(harness.uploader.transfers, 0);

        harness.delegate.faultOnApply = false;
        final next = await harness.prepared();
        expect(next.operationId, isNot(preview.operationId));
        expect(
          (await harness.confirm(next)).status,
          FirmwareOnlineConfirmStatus.staged,
        );
        expect(harness.uploader.transfers, 1);
      });
    });

    test(
      'refuses a repeated confirmation once the operation finished',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.prepared();

          final first = await harness.confirm(preview);
          final repeated = await harness.confirm(preview);

          expect(first.status, FirmwareOnlineConfirmStatus.staged);
          expect(
            repeated.reason,
            FirmwareOnlinePreviewRefusal.unknownOperation,
          );
          expect(harness.delegate.acknowledgements, 1);
          expect(harness.uploader.transfers, 1);
        });
      },
    );
  });

  group('cancellation scope', () {
    test('cancels this operation before dispatch without erasing', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        final cancellation = Completer<void>();
        final entered = Completer<void>();
        harness.reader
          ..entered = entered
          ..gate = Completer<void>();
        final pending = harness.confirm(
          preview,
          cancellation: cancellation.future,
        );
        await entered.future;
        cancellation.complete();
        harness.reader.gate!.complete();
        harness.reader.gate = null;

        final result = await pending;

        expect(result.status, FirmwareOnlineConfirmStatus.refused);
        expect(result.reason, FirmwareManagedApplyRejection.cancelled.code);
        expect(harness.uploader.transfers, 0);
        expect(harness.uploader.erases, 0);
        expect(harness.persistedFiles(), isEmpty);
      });
    });

    test('a stale cancellation cannot touch a successor operation', () async {
      await _withHarness((harness) async {
        harness.uploader.script = _UploadScript.failBeforeErase;
        final firstCancellation = Completer<void>();
        final first = await harness.prepared();
        final firstResult = await harness.confirm(
          first,
          cancellation: firstCancellation.future,
        );
        expect(firstResult.status, FirmwareOnlineConfirmStatus.notStarted);

        harness.uploader.script = _UploadScript.succeed;
        final second = await harness.prepared();
        expect(second.operationId, isNot(first.operationId));

        final secondCancellation = Completer<void>();
        final entered = Completer<void>();
        harness.uploader
          ..entered = entered
          ..gate = Completer<void>();
        final pending = harness.confirm(
          second,
          cancellation: secondCancellation.future,
        );
        await entered.future;

        firstCancellation.complete();
        await Future<void>.delayed(Duration.zero);
        harness.uploader.gate!.complete();
        harness.uploader.gate = null;
        final secondResult = await pending;

        expect(secondResult.status, FirmwareOnlineConfirmStatus.staged);
        expect(secondResult.reason, isNull);
        expect(harness.uploader.transfers, 2);
        expect(harness.uploader.approvals, 1);
        expect(harness.uploader.erases, 1);
      });
    });
  });

  group('terminal outcomes', () {
    test('reports a verified transfer as staged only, never active', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();

        final result = await harness.confirm(preview);

        expect(result.status, FirmwareOnlineConfirmStatus.staged);
        expect(result.isStaged, isTrue);
        expect(result.reason, isNull);
        expect(result.activation?.state, FirmwareActivationState.staged);
        expect(
          harness.recorded(preview.operationId)?.state,
          FirmwareActivationState.staged,
        );
        expect(
          harness.recorded(preview.operationId)?.state,
          isNot(FirmwareActivationState.verifiedActive),
        );
        expect(result.activation?.pin.imageSha256, isNotEmpty);
      });
    });

    test(
      'reports a pre-erase failure as no erase and releases the intent',
      () async {
        await _withHarness((harness) async {
          harness.uploader.script = _UploadScript.failBeforeErase;
          final preview = await harness.prepared();

          final result = await harness.confirm(preview);

          expect(result.status, FirmwareOnlineConfirmStatus.notStarted);
          expect(
            result.reason,
            FirmwareOnlineConfirmRefusal.transferNotStarted,
          );
          expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
          expect(harness.uploader.erases, 0);
          expect(harness.recorded(preview.operationId), isNull);
        });
      },
    );

    test(
      'refuses the erase when the boundary left the captured session',
      () async {
        await _withHarness((harness) async {
          harness.uploader
            ..script = _UploadScript.wrongBoundaryThenErase
            ..boundary = _boundary(sessionId: 'session-other');
          final preview = await harness.prepared();

          final result = await harness.confirm(preview);

          expect(harness.uploader.refusals, 1);
          expect(harness.uploader.erases, 0);
          expect(result.status, FirmwareOnlineConfirmStatus.notStarted);
          expect(result.intentCleanup, FirmwareManagedIntentCleanup.released);
          expect(harness.recorded(preview.operationId), isNull);
        });
      },
    );

    test('retains post-guard ambiguity and refuses a replay', () async {
      await _withHarness((harness) async {
        harness.uploader.script = _UploadScript.indeterminateAfterErase;
        final preview = await harness.prepared();

        final result = await harness.confirm(preview);

        expect(result.status, FirmwareOnlineConfirmStatus.indeterminate);
        expect(
          result.reason,
          FirmwareOnlineConfirmRefusal.transferIndeterminate,
        );
        expect(harness.uploader.erases, 1);
        expect(
          harness.recorded(preview.operationId)?.state,
          FirmwareActivationState.transferIntent,
        );

        final replay = await harness.confirm(preview);
        expect(replay.reason, FirmwareOnlinePreviewRefusal.unknownOperation);
        expect(harness.uploader.transfers, 1);

        final prepared = await harness.previews.prepare(
          candidate: _identityOf(harness.synthetic.candidate),
        );
        expect(
          prepared.reason,
          FirmwareManagedProposalRejection.pendingOperationExists.code,
        );
        expect(harness.uploader.transfers, 1);
      });
    });

    test('never reports staged when the staged record is refused', () async {
      await _withHarness(stagedWriteFailOn: 2, (harness) async {
        final preview = await harness.prepared();

        final result = await harness.confirm(preview);

        expect(result.status, FirmwareOnlineConfirmStatus.indeterminate);
        expect(
          result.reason,
          FirmwareOnlineConfirmRefusal.stagedRecordRejected,
        );
        expect(result.isStaged, isFalse);
        expect(
          result.activation?.state,
          FirmwareActivationState.transferIntent,
        );
        expect(harness.uploader.erases, 1);
      });
    });

    test('does not retarget a release published during the apply', () async {
      await _withHarness((harness) async {
        final preview = await harness.prepared();
        final entered = Completer<void>();
        harness.reader
          ..entered = entered
          ..gate = Completer<void>();
        final confirming = harness.confirm(preview);
        await entered.future;

        final published = SyntheticPackage(releaseVersion: '1.2.4');
        harness.synthetic = published;
        harness.discovery.answer = FirmwareReleaseCheck(
          family: FirmwareReleaseFamily.de1,
          channel: FirmwareReleaseChannel.stable,
          status: FirmwareReleaseCheckStatus.available,
          candidate: published.candidate,
          checkedAt: _startedAt,
          age: Duration.zero,
        );

        harness.reader.gate!.complete();
        harness.reader.gate = null;
        final result = await confirming;

        expect(result.status, FirmwareOnlineConfirmStatus.staged);
        expect(harness.uploader.transferTags, ['de1-stable-v1.2.3']);
        expect(harness.discovery.calls, hasLength(1));
        expect(result.activation?.pin.releaseTag, 'de1-stable-v1.2.3');
      });
    });
  });
}
