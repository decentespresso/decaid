import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';

import 'release_fixtures.dart';

const String de1MachineId = 'DE1-0042-OPAQUE';
const String otherMachineId = 'DE1-0043-OPAQUE';
const String stagedOperationId = 'op-1';
const String otherOperationId = 'op-2';
const String sessionAlpha = 'session-alpha';
const String sessionBeta = 'session-beta';

final DateTime fixedNow = DateTime.utc(2026, 11, 30, 9, 30, 15, 250);

const String otherSourceCommit = '0123456789abcdef0123456789abcdef01234567';

FirmwareActivationPin pinFor({
  int expectedBuild = 1358,
  String? sourceCommit = fixtureSourceCommit,
}) => FirmwareActivationPin.fromJson(<String, Object?>{
  'releaseTag': 'de1-stable-v1.2.3',
  'releaseId': 4242,
  'descriptorAssetId': 4243,
  'archiveAssetId': 4244,
  'expectedBuild': expectedBuild,
  'descriptorByteLength': 4096,
  'descriptorSha256': fixtureArchiveSha256,
  'archiveSha256': fixtureArchiveSha256,
  'imageSha256': fixtureImageSha256,
  'sourceCommit': sourceCommit,
});

FirmwareActivationTarget targetFor({
  String model = 'DE1Pro',
  String? durableMachineId = de1MachineId,
}) => FirmwareActivationTarget(
  family: FirmwareReleaseFamily.de1,
  model: model,
  durableMachineId: durableMachineId,
);

FirmwareActivationObservation afterRestartObservation() =>
    FirmwareActivationObservation(
      sessionId: sessionBeta,
      connectionGeneration: 2,
      processStartedAt: fixedNow.add(const Duration(hours: 2)),
      sessionConnectedAt: fixedNow.add(const Duration(hours: 2, seconds: 1)),
      observedAt: fixedNow.add(const Duration(hours: 2, seconds: 2)),
    );

FirmwareActivationObservation afterReconnectObservation() =>
    FirmwareActivationObservation(
      sessionId: sessionAlpha,
      connectionGeneration: 9,
      processStartedAt: fixedNow.subtract(const Duration(minutes: 10)),
      sessionConnectedAt: fixedNow.add(const Duration(minutes: 1)),
      observedAt: fixedNow.add(const Duration(minutes: 2)),
    );

FirmwareActivationObservation staleObservation() =>
    FirmwareActivationObservation(
      sessionId: sessionAlpha,
      connectionGeneration: 1,
      processStartedAt: fixedNow.subtract(const Duration(hours: 2)),
      sessionConnectedAt: fixedNow.subtract(const Duration(hours: 1)),
      observedAt: fixedNow.subtract(const Duration(minutes: 1)),
    );

FirmwareActivationReadback matchingReadback({
  FirmwareReleaseFamily? family = FirmwareReleaseFamily.de1,
  String? model = 'DE1Pro',
  String? durableMachineId = de1MachineId,
  int? installedBuild = 1358,
  String? installedSourceCommit = fixtureSourceCommit,
  bool? installedSourceDirty = false,
  FirmwareActivationObservation? observation,
}) => FirmwareActivationReadback(
  family: family,
  model: model,
  durableMachineId: durableMachineId,
  installedBuild: installedBuild,
  installedSourceCommit: installedSourceCommit,
  installedSourceDirty: installedSourceDirty,
  observation: observation ?? afterRestartObservation(),
);

FirmwareActivationExpectation supportedExpectation({
  int expectedBuild = 1358,
  String revision = fixtureSourceCommit,
  bool dirty = false,
  FirmwareActivationPin? pin,
}) => FirmwareActivationExpectation(
  pin: pin ?? pinFor(expectedBuild: expectedBuild),
  source: FirmwareActivationSupportedSourceExpectation(
    revision: revision,
    dirty: dirty,
  ),
);

/// Injected operations that fail at one syscall boundary and otherwise behave
/// like the real file system.
final class FaultyOperations implements FirmwareActivationFileOperations {
  FaultyOperations({
    this.failStagingWrite = false,
    this.loseSnapshotOnRename = false,
  });

  static const IoFirmwareActivationFileOperations _inner =
      IoFirmwareActivationFileOperations();

  final bool failStagingWrite;
  final bool loseSnapshotOnRename;

  @override
  void createDirectorySync(String path) => _inner.createDirectorySync(path);

  @override
  FileSystemEntityType typeSync(String path) => _inner.typeSync(path);

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) =>
      _inner.readBytesBoundedSync(path, maxBytes: maxBytes);

  @override
  void writeStagedSync(String path, List<int> bytes) {
    if (failStagingWrite) {
      throw const FileSystemException('injected staging write failure');
    }
    _inner.writeStagedSync(path, bytes);
  }

  @override
  void renameSync(String from, String to) {
    if (loseSnapshotOnRename) {
      try {
        _inner.deleteSync(to);
      } on FileSystemException {
        // The replacement is lost either way; the injected failure follows.
      }
      throw const FileSystemException('injected rename failure');
    }
    _inner.renameSync(from, to);
  }

  @override
  void deleteSync(String path) => _inner.deleteSync(path);
}

void main() {
  late Directory supportRoot;
  late FirmwareActivationStore store;

  File stateFile() => File(
    p.join(
      supportRoot.path,
      firmwareActivationDirectoryName,
      firmwareActivationFileName,
    ),
  );

  FirmwareActivationStore openStore({
    FirmwareActivationFileOperations operations =
        const IoFirmwareActivationFileOperations(),
    DateTime Function()? now,
  }) => FirmwareActivationStore(
    supportRoot: supportRoot.path,
    operations: operations,
    now: now ?? () => fixedNow,
  );

  FirmwareActivationReconciler reconcilerOn(FirmwareActivationStore target) =>
      FirmwareActivationReconciler(store: target);

  FirmwareActivationRecord expectedRecord(FirmwareActivationLookup lookup) {
    expect(
      lookup,
      isA<FirmwareActivationFound>(),
      reason: 'expected recorded activation evidence',
    );
    return (lookup as FirmwareActivationFound).record;
  }

  FirmwareActivationState recordedState() =>
      expectedRecord(openStore().readForOperation(stagedOperationId)).state;

  FirmwareActivationUnavailableReason unavailableReason(
    FirmwareActivationReconciliation result,
  ) {
    expect(
      result,
      isA<FirmwareActivationReconciliationUnavailable>(),
      reason: 'expected an explicit unavailable reconciliation',
    );
    return (result as FirmwareActivationReconciliationUnavailable).reason;
  }

  FirmwareActivationMismatchReason mismatchReason(
    FirmwareActivationReconciliation result,
  ) {
    expect(
      result,
      isA<FirmwareActivationReconciliationMismatch>(),
      reason: 'expected an explicit mismatch reconciliation',
    );
    return (result as FirmwareActivationReconciliationMismatch).reason;
  }

  void stageOperation({
    String operationId = stagedOperationId,
    FirmwareActivationTarget? target,
    FirmwareActivationPin? pin,
    FirmwareActivationStore? on,
  }) {
    final destination = on ?? store;
    destination.recordTransferIntent(
      operationId: operationId,
      target: target ?? targetFor(),
      pin: pin ?? pinFor(),
    );
    destination.recordStaged(
      operationId: operationId,
      target: target ?? targetFor(),
      pin: pin ?? pinFor(),
    );
  }

  setUp(() async {
    supportRoot = await Directory.systemTemp.createTemp('firmware-reconciler-');
    store = openStore();
  });

  tearDown(() async {
    if (supportRoot.existsSync()) {
      await supportRoot.delete(recursive: true);
    }
  });

  group('positive reconciliation', () {
    test('verifies a staged operation from a post-restart readback', () {
      stageOperation();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      final verified = result as FirmwareActivationReconciliationVerified;
      expect(
        verified.freshness,
        FirmwareActivationEvidenceFreshness.afterRestart,
      );
      expect(verified.record.operationId, stagedOperationId);
      expect(verified.record.state, FirmwareActivationState.verifiedActive);
      expect(verified.record.pin.toJson(), pinFor().toJson());
      expect(verified.record.recordedAt, fixedNow);

      final reloaded = expectedRecord(
        openStore().readForOperation(stagedOperationId),
      );
      expect(reloaded.state, FirmwareActivationState.verifiedActive);
      expect(
        expectedRecord(openStore().readForTarget(targetFor())).operationId,
        stagedOperationId,
      );
      expect(stateFile().readAsStringSync(), isNot(before));
    });

    test('verifies a staged operation from a post-transfer reconnect', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(observation: afterReconnectObservation()),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      expect(
        (result as FirmwareActivationReconciliationVerified).freshness,
        FirmwareActivationEvidenceFreshness.afterReconnect,
      );
      expect(recordedState(), FirmwareActivationState.verifiedActive);
    });

    test(
      'accepts a revision the profile itself only evidences as a prefix',
      () {
        stageOperation();

        final result = reconcilerOn(store).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(
            revision: fixtureSourceCommit.substring(0, 7),
          ),
          readback: matchingReadback(
            installedSourceCommit: fixtureSourceCommit.substring(0, 7),
          ),
        );

        expect(result, isA<FirmwareActivationReconciliationVerified>());
      },
    );

    test('rejects a revision shorter than the profile evidences', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          installedSourceCommit: fixtureSourceCommit.substring(0, 7),
        ),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.insufficientSourceEvidence,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('rejects a longer revision that only shares the expected prefix', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(
          revision: fixtureSourceCommit.substring(0, 7),
        ),
        readback: matchingReadback(
          installedSourceCommit:
              '${fixtureSourceCommit.substring(0, 7)}${"1" * 33}',
        ),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.sourceMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test(
      'verifies a reconnect that happened after the transfer was reported',
      () {
        var clock = fixedNow;
        final staged = openStore(now: () => clock);
        staged.recordTransferIntent(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );
        clock = fixedNow.add(const Duration(minutes: 5));
        staged.recordStaged(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );

        final result = reconcilerOn(staged).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(),
          readback: matchingReadback(
            observation: FirmwareActivationObservation(
              sessionId: sessionBeta,
              connectionGeneration: 3,
              processStartedAt: fixedNow.subtract(const Duration(minutes: 10)),
              sessionConnectedAt: fixedNow.add(const Duration(minutes: 6)),
              observedAt: fixedNow.add(const Duration(minutes: 7)),
            ),
          ),
        );

        expect(result, isA<FirmwareActivationReconciliationVerified>());
        expect(
          (result as FirmwareActivationReconciliationVerified).freshness,
          FirmwareActivationEvidenceFreshness.afterReconnect,
        );
        expect(recordedState(), FirmwareActivationState.verifiedActive);
      },
    );

    test(
      'verifies a restart that happened after the transfer was reported',
      () {
        var clock = fixedNow;
        final staged = openStore(now: () => clock);
        staged.recordTransferIntent(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );
        clock = fixedNow.add(const Duration(minutes: 5));
        staged.recordStaged(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );

        final result = reconcilerOn(staged).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(),
          readback: matchingReadback(
            observation: FirmwareActivationObservation(
              sessionId: sessionBeta,
              connectionGeneration: 1,
              processStartedAt: fixedNow.add(const Duration(minutes: 6)),
              sessionConnectedAt: fixedNow.add(const Duration(minutes: 6)),
              observedAt: fixedNow.add(const Duration(minutes: 7)),
            ),
          ),
        );

        expect(result, isA<FirmwareActivationReconciliationVerified>());
        expect(
          (result as FirmwareActivationReconciliationVerified).freshness,
          FirmwareActivationEvidenceFreshness.afterRestart,
        );
      },
    );

    test('keeps a verified operation resolvable without re-verifying it', () {
      stageOperation();
      reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );
      final terminal = stateFile().readAsStringSync();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationResolved>());
      final resolved = result as FirmwareActivationReconciliationResolved;
      expect(resolved.record.state, FirmwareActivationState.verifiedActive);
      expect(stateFile().readAsStringSync(), terminal);
    });

    test('leaves another machine staged operation untouched', () {
      stageOperation();
      stageOperation(
        operationId: otherOperationId,
        target: targetFor(durableMachineId: otherMachineId),
        pin: pinFor(expectedBuild: 1360),
      );

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      final other = expectedRecord(
        openStore().readForOperation(otherOperationId),
      );
      expect(other.state, FirmwareActivationState.staged);
      expect(other.pin.expectedBuild, 1360);
      expect(other.target.durableMachineId, otherMachineId);
    });
  });

  group('operation binding negatives', () {
    test('an unknown operation has no evidence to reconcile', () {
      final result = reconcilerOn(store).reconcile(
        operationId: 'op-missing',
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationUnknownOperation>());
      expect(
        store.readForOperation('op-missing'),
        isA<FirmwareActivationMissing>(),
      );
    });

    test('an invalid operation id is reported instead of read', () {
      final result = reconcilerOn(store).reconcile(
        operationId: '',
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationUnknownOperation>());
    });

    test('a transfer intent is never promoted by a matching readback', () {
      store.recordTransferIntent(
        operationId: stagedOperationId,
        target: targetFor(),
        pin: pinFor(),
      );
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationNotStaged>());
      expect(
        (result as FirmwareActivationReconciliationNotStaged).record.state,
        FirmwareActivationState.transferIntent,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.transferIntent);
    });

    test('an unreadable snapshot is not treated as absent', () {
      stageOperation();
      Directory(p.join(supportRoot.path, firmwareActivationDirectoryName))
          .createSync(recursive: true);
      stateFile().writeAsStringSync('{"schemaVersion": 1, "rec');
      final corrupted = stateFile().readAsStringSync();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationUnreadable>());
      expect(
        (result as FirmwareActivationReconciliationUnreadable).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
      expect(stateFile().readAsStringSync(), corrupted);
    });

    test('a target without a durable identity cannot be verified', () {
      stageOperation(target: targetFor(durableMachineId: null));

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(durableMachineId: null),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.unboundTarget,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });
  });

  group('freshness negatives', () {
    test('a readback on an old connection is stale, not verified', () {
      stageOperation();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(observation: staleObservation()),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.staleReadback,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test(
      'a reconnect between intent and reported transfer is stale evidence',
      () {
        var clock = fixedNow;
        final staged = openStore(now: () => clock);
        staged.recordTransferIntent(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );
        clock = fixedNow.add(const Duration(minutes: 5));
        staged.recordStaged(
          operationId: stagedOperationId,
          target: targetFor(),
          pin: pinFor(),
        );
        final before = stateFile().readAsStringSync();

        final result = reconcilerOn(staged).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(),
          readback: matchingReadback(
            observation: FirmwareActivationObservation(
              sessionId: sessionBeta,
              connectionGeneration: 3,
              processStartedAt: fixedNow.subtract(const Duration(minutes: 10)),
              sessionConnectedAt: fixedNow.add(const Duration(minutes: 1)),
              observedAt: fixedNow.add(const Duration(minutes: 6)),
            ),
          ),
        );

        expect(
          unavailableReason(result),
          FirmwareActivationUnavailableReason.staleReadback,
        );
        expect(stateFile().readAsStringSync(), before);
        expect(recordedState(), FirmwareActivationState.staged);
      },
    );

    test('a matching readback is stale when only the process predates it', () {
      stageOperation();

      final observation = FirmwareActivationObservation(
        sessionId: sessionAlpha,
        connectionGeneration: 4,
        processStartedAt: fixedNow.subtract(const Duration(minutes: 30)),
        sessionConnectedAt: fixedNow.subtract(const Duration(minutes: 20)),
        observedAt: fixedNow.add(const Duration(minutes: 20)),
      );

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(observation: observation),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.staleReadback,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });
  });

  group('stage time resolution', () {
    /// Stages an operation at [fixedNow] plus 900 microseconds and reopens the
    /// store, so the reconciled record is the one read back from disk and its
    /// stage time is stored as whole milliseconds.
    DateTime stageWithinMillisecondAndReload() {
      final staged = openStore(
        now: () => fixedNow.add(const Duration(microseconds: 900)),
      );
      staged.recordTransferIntent(
        operationId: stagedOperationId,
        target: targetFor(),
        pin: pinFor(),
      );
      staged.recordStaged(
        operationId: stagedOperationId,
        target: targetFor(),
        pin: pinFor(),
      );
      final storedStage = expectedRecord(
        openStore().readForOperation(stagedOperationId),
      ).stagedAt;
      expect(
        storedStage,
        fixedNow,
        reason: 'the stage time is stored as whole milliseconds',
      );
      return storedStage!;
    }

    test('a reconnect earlier in the stored stage millisecond is stale', () {
      final storedStage = stageWithinMillisecondAndReload();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          observation: FirmwareActivationObservation(
            sessionId: sessionBeta,
            connectionGeneration: 3,
            processStartedAt: storedStage.subtract(const Duration(minutes: 10)),
            sessionConnectedAt: storedStage.add(
              const Duration(microseconds: 500),
            ),
            observedAt: storedStage.add(const Duration(minutes: 1)),
          ),
        ),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.staleReadback,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a reconnect at the stored stage millisecond is stale', () {
      final storedStage = stageWithinMillisecondAndReload();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          observation: FirmwareActivationObservation(
            sessionId: sessionBeta,
            connectionGeneration: 3,
            processStartedAt: storedStage.subtract(const Duration(minutes: 10)),
            sessionConnectedAt: storedStage,
            observedAt: storedStage.add(const Duration(minutes: 1)),
          ),
        ),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.staleReadback,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a reconnect in the next stored millisecond verifies', () {
      final storedStage = stageWithinMillisecondAndReload();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          observation: FirmwareActivationObservation(
            sessionId: sessionBeta,
            connectionGeneration: 3,
            processStartedAt: storedStage.subtract(const Duration(minutes: 10)),
            sessionConnectedAt: storedStage.add(
              const Duration(milliseconds: 1),
            ),
            observedAt: storedStage.add(const Duration(minutes: 1)),
          ),
        ),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      expect(
        (result as FirmwareActivationReconciliationVerified).freshness,
        FirmwareActivationEvidenceFreshness.afterReconnect,
      );
      expect(recordedState(), FirmwareActivationState.verifiedActive);
    });

    test('a process that started in the stored stage millisecond is stale', () {
      final storedStage = stageWithinMillisecondAndReload();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          observation: FirmwareActivationObservation(
            sessionId: sessionBeta,
            connectionGeneration: 3,
            processStartedAt: storedStage.add(
              const Duration(microseconds: 500),
            ),
            sessionConnectedAt: storedStage.add(
              const Duration(microseconds: 500),
            ),
            observedAt: storedStage.add(const Duration(minutes: 1)),
          ),
        ),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.staleReadback,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a process that started in the next stored millisecond verifies', () {
      final storedStage = stageWithinMillisecondAndReload();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(
          observation: FirmwareActivationObservation(
            sessionId: sessionBeta,
            connectionGeneration: 3,
            processStartedAt: storedStage.add(const Duration(milliseconds: 1)),
            sessionConnectedAt: storedStage.add(
              const Duration(milliseconds: 2),
            ),
            observedAt: storedStage.add(const Duration(minutes: 1)),
          ),
        ),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      expect(
        (result as FirmwareActivationReconciliationVerified).freshness,
        FirmwareActivationEvidenceFreshness.afterRestart,
      );
      expect(recordedState(), FirmwareActivationState.verifiedActive);
    });
  });

  group('anonymous identity negatives', () {
    test('a readback without a durable identity is unavailable', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(durableMachineId: null),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.anonymousMachine,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('the unknown-serial sentinel is not an identity', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(durableMachineId: '0'),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.anonymousMachine,
      );
    });

    test('an edge-whitespace identity variant is not the same machine', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(durableMachineId: ' $de1MachineId'),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.durableIdMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a padded identity is preserved and matches only its exact form', () {
      const padded = ' $de1MachineId';
      stageOperation(target: targetFor(durableMachineId: padded));
      expect(
        expectedRecord(store.readForOperation(stagedOperationId))
            .target
            .durableMachineId,
        padded,
      );
      expect(
        matchingReadback(durableMachineId: padded).durableMachineId,
        padded,
      );

      final exact = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(durableMachineId: padded),
      );

      expect(exact, isA<FirmwareActivationReconciliationVerified>());
    });

    test('a padded recorded identity never matches the unpadded machine', () {
      stageOperation(target: targetFor(durableMachineId: ' $de1MachineId'));

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.durableIdMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('an identity with an edge control character is not usable', () {
      expect(
        () => matchingReadback(durableMachineId: '$de1MachineId\n'),
        throwsArgumentError,
      );
      expect(
        () => matchingReadback(durableMachineId: '\t$de1MachineId'),
        throwsArgumentError,
      );
    });

    test(
      'a whitespace-only identity is missing evidence, not another machine',
      () {
        stageOperation();

        final result = reconcilerOn(store).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(),
          readback: matchingReadback(durableMachineId: '   '),
        );

        expect(
          unavailableReason(result),
          FirmwareActivationUnavailableReason.anonymousMachine,
        );
        expect(recordedState(), FirmwareActivationState.staged);
      },
    );

    test('a model with an edge space is not the same model', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(model: 'DE1Pro '),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.modelMismatch,
      );
      expect(
        matchingReadback(model: ' DE1Pro').model,
        ' DE1Pro',
        reason: 'a reported model must be preserved byte for byte',
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a readback without a family or model is unavailable', () {
      stageOperation();

      expect(
        unavailableReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(family: null),
          ),
        ),
        FirmwareActivationUnavailableReason.anonymousFamily,
      );
      expect(
        unavailableReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(model: null),
          ),
        ),
        FirmwareActivationUnavailableReason.anonymousModel,
      );
      expect(
        unavailableReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(model: 'Unknown'),
          ),
        ),
        FirmwareActivationUnavailableReason.anonymousModel,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });
  });

  group('readback content negatives', () {
    test('a missing build is unavailable, not a mismatch', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(installedBuild: null),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.missingBuild,
      );
      expect(
        unavailableReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(installedBuild: 0),
          ),
        ),
        FirmwareActivationUnavailableReason.missingBuild,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a stale build is an explicit mismatch and keeps the evidence', () {
      stageOperation();
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(installedBuild: 1300),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.buildMismatch,
      );
      expect(
        (result as FirmwareActivationReconciliationMismatch).record.state,
        FirmwareActivationState.staged,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test(
      'a matching build alone never verifies when the source is unknown',
      () {
        stageOperation();

        expect(
          unavailableReason(
            reconcilerOn(store).reconcile(
              operationId: stagedOperationId,
              expectation: supportedExpectation(),
              readback: matchingReadback(installedSourceCommit: null),
            ),
          ),
          FirmwareActivationUnavailableReason.missingSource,
        );
        expect(
          unavailableReason(
            reconcilerOn(store).reconcile(
              operationId: stagedOperationId,
              expectation: supportedExpectation(),
              readback: matchingReadback(installedSourceDirty: null),
            ),
          ),
          FirmwareActivationUnavailableReason.missingDirty,
        );
        expect(recordedState(), FirmwareActivationState.staged);
      },
    );

    test('a matching build with another source revision is a mismatch', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(installedSourceCommit: otherSourceCommit),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.sourceMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a build made from a dirty tree is an explicit mismatch', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(installedSourceDirty: true),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.dirtyMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('another known machine is an explicit mismatch', () {
      stageOperation();

      expect(
        mismatchReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(durableMachineId: otherMachineId),
          ),
        ),
        FirmwareActivationMismatchReason.durableIdMismatch,
      );
      expect(
        mismatchReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(model: 'DE1XL'),
          ),
        ),
        FirmwareActivationMismatchReason.modelMismatch,
      );
      expect(
        mismatchReason(
          reconcilerOn(store).reconcile(
            operationId: stagedOperationId,
            expectation: supportedExpectation(),
            readback: matchingReadback(family: FirmwareReleaseFamily.bengle),
          ),
        ),
        FirmwareActivationMismatchReason.familyMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });
  });

  group('candidate-bound expectation negatives', () {
    test('an unsupported source expectation is explicitly unavailable', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: FirmwareActivationExpectation(
          pin: pinFor(),
          source: FirmwareActivationUnsupportedSourceExpectation(
            'the profile declares no trusted source readback',
          ),
        ),
        readback: matchingReadback(),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.unsupportedSourceExpectation,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a candidate without a pinned source revision cannot be verified', () {
      final unpinnedSource = pinFor(sourceCommit: null);
      stageOperation(pin: unpinnedSource);

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(pin: unpinnedSource),
        readback: matchingReadback(),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.missingPinnedSource,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test(
      'an expectation for another build is a mismatch, not verification',
      () {
        stageOperation();

        final result = reconcilerOn(store).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(expectedBuild: 1400),
          readback: matchingReadback(installedBuild: 1400),
        );

        expect(
          mismatchReason(result),
          FirmwareActivationMismatchReason.expectationPinMismatch,
        );
        expect(recordedState(), FirmwareActivationState.staged);
      },
    );

    test('an expectation for another pin with the same build and source is a '
        'mismatch', () {
      stageOperation();

      final recorded = pinFor();
      final republished = FirmwareActivationPin.fromJson(<String, Object?>{
        ...recorded.toJson(),
        'releaseId': recorded.releaseId + 1,
        'archiveAssetId': recorded.archiveAssetId + 1,
      });
      expect(republished.expectedBuild, recorded.expectedBuild);
      expect(republished.sourceCommit, recorded.sourceCommit);

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(pin: republished),
        readback: matchingReadback(),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.expectationPinMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('an expectation for another source revision is a mismatch', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(revision: otherSourceCommit),
        readback: matchingReadback(installedSourceCommit: otherSourceCommit),
      );

      expect(
        mismatchReason(result),
        FirmwareActivationMismatchReason.expectationSourceMismatch,
      );
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('a dirty expectation accepts only a dirty readback', () {
      stageOperation();

      final accept = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(dirty: true),
        readback: matchingReadback(installedSourceDirty: true),
      );
      expect(accept, isA<FirmwareActivationReconciliationVerified>());
    });
  });

  group('stage-time evidence', () {
    Map<String, Object?> stagedEnvelopeWithoutStageTime({
      required String state,
    }) => <String, Object?>{
      'schemaVersion': firmwareActivationSchemaVersion,
      'records': <Object?>[
        <String, Object?>{
          'operationId': stagedOperationId,
          'recordedAtMillis': fixedNow.millisecondsSinceEpoch,
          'target': targetFor().toJson(),
          'pin': pinFor().toJson(),
          'state': state,
        },
      ],
    };

    test('a staged record without a stage time is explicitly unavailable', () {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(
        jsonEncode(stagedEnvelopeWithoutStageTime(state: 'staged')),
      );
      final before = stateFile().readAsStringSync();

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(
        unavailableReason(result),
        FirmwareActivationUnavailableReason.unknownStageTime,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(
        expectedRecord(store.readForOperation(stagedOperationId)).stagedAt,
        isNull,
        reason: 'the intent time must never be imputed as the stage time',
      );
    });

    test('a terminal record without a stage time stays resolved', () {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(
        jsonEncode(stagedEnvelopeWithoutStageTime(state: 'verified_active')),
      );

      final result = reconcilerOn(openStore()).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationResolved>());
    });
  });

  group('stale evidence cannot clear or promote', () {
    test('a verified operation stays terminal under a negative readback', () {
      stageOperation();
      reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );
      final terminal = stateFile().readAsStringSync();

      for (final readback in [
        matchingReadback(installedBuild: 1200),
        matchingReadback(installedSourceCommit: null),
        matchingReadback(observation: staleObservation()),
      ]) {
        final result = reconcilerOn(store).reconcile(
          operationId: stagedOperationId,
          expectation: supportedExpectation(),
          readback: readback,
        );
        expect(result, isA<FirmwareActivationReconciliationResolved>());
      }

      expect(stateFile().readAsStringSync(), terminal);
      expect(recordedState(), FirmwareActivationState.verifiedActive);
    });
  });

  group('persistence failures', () {
    test('a refused terminal write leaves the staged evidence in place', () {
      stageOperation();
      final before = stateFile().readAsStringSync();
      final failing = openStore(
        operations: FaultyOperations(failStagingWrite: true),
      );

      final result = reconcilerOn(failing).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationNotPersisted>());
      expect(
        (result as FirmwareActivationReconciliationNotPersisted).rejection,
        FirmwareActivationWriteRejection.writeFailed,
      );
      expect(stateFile().readAsStringSync(), before);
      expect(recordedState(), FirmwareActivationState.staged);
    });

    test('an indeterminate terminal write is never reported as verified', () {
      stageOperation();
      final failing = openStore(
        operations: FaultyOperations(loseSnapshotOnRename: true),
      );

      final result = reconcilerOn(failing).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationNotPersisted>());
      expect(
        (result as FirmwareActivationReconciliationNotPersisted).rejection,
        FirmwareActivationWriteRejection.writeIndeterminate,
      );
      expect(
        openStore().readForOperation(stagedOperationId),
        isA<FirmwareActivationMissing>(),
      );
    });

    test('a write observed as committed is verified, not refused', () {
      stageOperation();

      final result = reconcilerOn(store).reconcile(
        operationId: stagedOperationId,
        expectation: supportedExpectation(),
        readback: matchingReadback(),
      );

      expect(result, isA<FirmwareActivationReconciliationVerified>());
      expect(recordedState(), FirmwareActivationState.verifiedActive);
    });
  });

  group('evidence shapes', () {
    test('rejects an observation that is out of order', () {
      expect(
        () => FirmwareActivationObservation(
          sessionId: sessionAlpha,
          connectionGeneration: 1,
          processStartedAt: fixedNow,
          sessionConnectedAt: fixedNow.subtract(const Duration(seconds: 1)),
          observedAt: fixedNow,
        ),
        throwsArgumentError,
      );
      expect(
        () => FirmwareActivationObservation(
          sessionId: sessionAlpha,
          connectionGeneration: 1,
          processStartedAt: fixedNow,
          sessionConnectedAt: fixedNow,
          observedAt: fixedNow.subtract(const Duration(seconds: 1)),
        ),
        throwsArgumentError,
      );
    });

    test('rejects a session id or a non-hex revision', () {
      expect(
        () => FirmwareActivationObservation(
          sessionId: '',
          connectionGeneration: 1,
          processStartedAt: fixedNow,
          sessionConnectedAt: fixedNow,
          observedAt: fixedNow,
        ),
        throwsArgumentError,
      );
      expect(
        () => supportedExpectation(revision: 'not-a-commit'),
        throwsArgumentError,
      );
      expect(
        () => supportedExpectation(revision: 'abcdef'),
        throwsArgumentError,
      );
    });
  });
}
