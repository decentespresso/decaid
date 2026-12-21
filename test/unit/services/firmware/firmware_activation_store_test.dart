import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'release_fixtures.dart';

const String de1MachineId = 'DE1-0042-OPAQUE';
const String de1SecondMachineId = 'DE1-0043-OPAQUE';
const String bengleMachineId = 'BENGLE-0007-OPAQUE';

final DateTime fixedNow = DateTime.utc(2026, 11, 30, 9, 30, 15, 250);

FirmwareReleaseCandidate syntheticCandidate({
  String family = 'de1',
  String channel = 'stable',
  String releaseVersion = '1.2.3',
  int build = 1358,
  String imageSha256 = fixtureImageSha256,
  String archiveSha256 = fixtureArchiveSha256,
  String? candidateArchiveSha256,
  int? candidateArchiveByteLength,
  String repository = 'decentespresso/decent-firmware',
  int releaseId = 4242,
  int descriptorAssetId = 4243,
  int archiveAssetId = 4244,
  String? releaseTag,
}) {
  final artifact = <String, Object?>{
    ...validArtifactJson(family: family, channel: channel),
    'build': build,
    'sha256': imageSha256,
  };
  final tag = '$family-$channel-v$releaseVersion';
  final listedTag = releaseTag ?? tag;
  final descriptorJson = <String, Object?>{
    'schemaVersion': 1,
    'releaseTag': tag,
    'machineFamily': family,
    'channel': channel,
    'releaseVersion': releaseVersion,
    'archive': <String, Object?>{
      'fileName': 'firmware-$tag.zip',
      'byteLength': fixtureArchiveByteLength,
      'sha256': archiveSha256,
    },
    'manifest': <String, Object?>{
      'schemaVersion': 1,
      'artifacts': [artifact],
    },
  };
  final descriptor = FirmwareReleaseDescriptor.fromJson(
    descriptorJson,
    imageFormatProfiles: provisionalImageFormatProfiles,
  );
  final descriptorBytes = utf8.encode(jsonEncode(descriptorJson));
  return FirmwareReleaseCandidate(
    repository: repository,
    releaseId: releaseId,
    releaseTag: listedTag,
    releaseVersion: descriptor.releaseVersion,
    isPrerelease: descriptor.channel.isPrerelease,
    descriptorAssetId: descriptorAssetId,
    descriptorUrl: Uri.https(
      'github.com',
      '/$repository/releases/download/$listedTag/firmware-$tag.json',
    ),
    descriptorByteLength: descriptorBytes.length,
    descriptorSha256: sha256.convert(descriptorBytes).toString(),
    archiveAssetId: archiveAssetId,
    archiveUrl: Uri.https(
      'github.com',
      '/$repository/releases/download/$listedTag/firmware-$tag.zip',
    ),
    archiveByteLength:
        candidateArchiveByteLength ?? descriptor.archive.byteLength,
    archiveSha256: candidateArchiveSha256 ?? descriptor.archive.sha256,
    descriptor: descriptor,
  );
}

FirmwareActivationTarget de1Target({
  String? durableMachineId = de1MachineId,
  String model = 'DE1Pro',
}) => FirmwareActivationTarget(
  family: FirmwareReleaseFamily.de1,
  model: model,
  durableMachineId: durableMachineId,
);

FirmwareActivationPin de1Pin({int build = 1358}) =>
    FirmwareActivationPin.fromCandidate(syntheticCandidate(build: build));

/// Injected operations that fail at one syscall boundary and otherwise behave
/// like the real file system.
final class FaultyOperations implements FirmwareActivationFileOperations {
  FaultyOperations({
    this.failStagingWrite = false,
    this.failRename = false,
    this.loseSnapshotOnRename = false,
    this.renameCompletesThenFails = false,
    this.corruptSnapshotOnRename = false,
  });

  static const IoFirmwareActivationFileOperations _inner =
      IoFirmwareActivationFileOperations();

  final bool failStagingWrite;
  final bool failRename;
  final bool loseSnapshotOnRename;
  final bool renameCompletesThenFails;
  final bool corruptSnapshotOnRename;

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
    if (corruptSnapshotOnRename) {
      _inner.renameSync(from, to);
      File(to).writeAsStringSync('{"schemaVersion": 1, "rec');
      throw const FileSystemException('injected post-rename failure');
    }
    if (renameCompletesThenFails) {
      _inner.renameSync(from, to);
      throw const FileSystemException('injected post-rename failure');
    }
    if (failRename) {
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

  File stagingFile() => File(
    p.join(
      supportRoot.path,
      firmwareActivationDirectoryName,
      firmwareActivationStagingFileName,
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

  FirmwareActivationRecord expectRecord(FirmwareActivationLookup lookup) {
    expect(
      lookup,
      isA<FirmwareActivationFound>(),
      reason: 'expected recorded activation evidence',
    );
    return (lookup as FirmwareActivationFound).record;
  }

  FirmwareActivationUnreadable expectUnreadable(
    FirmwareActivationLookup lookup,
  ) {
    expect(
      lookup,
      isA<FirmwareActivationUnreadable>(),
      reason: 'expected an explicitly unreadable snapshot',
    );
    return lookup as FirmwareActivationUnreadable;
  }

  void expectMissing(FirmwareActivationLookup lookup) => expect(
    lookup,
    isA<FirmwareActivationMissing>(),
    reason: 'expected no matching activation evidence',
  );

  setUp(() async {
    supportRoot = await Directory.systemTemp.createTemp('firmware-activation-');
    store = openStore();
  });

  tearDown(() async {
    if (supportRoot.existsSync()) {
      await supportRoot.delete(recursive: true);
    }
  });

  group('pinned candidate evidence', () {
    test(
      'keeps release version, source revision and expected build distinct',
      () {
        final candidate = syntheticCandidate();
        final pin = FirmwareActivationPin.fromCandidate(candidate);

        expect(pin.releaseTag, 'de1-stable-v1.2.3');
        expect(pin.releaseVersion.toString(), '1.2.3');
        expect(pin.family, FirmwareReleaseFamily.de1);
        expect(pin.channel, FirmwareReleaseChannel.stable);
        expect(pin.expectedBuild, 1358);
        expect(pin.sourceCommit, fixtureSourceCommit);
        expect(pin.descriptorSha256, candidate.descriptorSha256);
        expect(pin.archiveSha256, candidate.archiveSha256);
        expect(pin.imageSha256, candidate.descriptor.manifest.artifact.sha256);
      },
    );

    test('round-trips the pin through strict JSON', () {
      final pin = FirmwareActivationPin.fromCandidate(syntheticCandidate());
      final decoded = FirmwareActivationPin.fromJson(
        jsonDecode(jsonEncode(pin.toJson())),
      );

      expect(decoded.toJson(), pin.toJson());
      expect(decoded.expectedBuild, 1358);
    });

    test('pins the release id and both asset ids of the candidate', () {
      final candidate = syntheticCandidate();
      final pin = FirmwareActivationPin.fromCandidate(candidate);
      final json = pin.toJson();

      expect(json.keys.toSet(), {
        'releaseTag',
        'releaseId',
        'descriptorAssetId',
        'archiveAssetId',
        'expectedBuild',
        'descriptorByteLength',
        'descriptorSha256',
        'archiveSha256',
        'imageSha256',
        'sourceCommit',
      });
      expect(json['releaseId'], candidate.releaseId);
      expect(json['descriptorAssetId'], candidate.descriptorAssetId);
      expect(json['archiveAssetId'], candidate.archiveAssetId);
      expect(
        json['expectedBuild'],
        candidate.descriptor.manifest.artifact.build,
      );
      expect(json['descriptorSha256'], candidate.descriptorSha256);
      expect(json['archiveSha256'], candidate.archiveSha256);
      expect(
        FirmwareActivationPin.fromJson(jsonDecode(jsonEncode(json))).toJson(),
        json,
      );
    });

    test(
      'requires every pinned release identity to be present and positive',
      () {
        final json = FirmwareActivationPin.fromCandidate(syntheticCandidate())
            .toJson();

        for (final key in [
          'releaseId',
          'descriptorAssetId',
          'archiveAssetId',
        ]) {
          expect(
            () => FirmwareActivationPin.fromJson(({...json}..remove(key))),
            throwsFormatException,
            reason: 'pin was accepted without $key',
          );
          expect(
            () => FirmwareActivationPin.fromJson({...json, key: 0}),
            throwsFormatException,
            reason: 'pin accepted a non-positive $key',
          );
        }
      },
    );

    test('refuses a candidate that contradicts its own descriptor', () {
      expect(
        () => FirmwareActivationPin.fromCandidate(
          syntheticCandidate(releaseTag: 'de1-beta-v1.2.3'),
        ),
        throwsFormatException,
        reason: 'a candidate tag that disagrees with the descriptor was pinned',
      );
      expect(
        () => FirmwareActivationPin.fromCandidate(
          syntheticCandidate(candidateArchiveSha256: 'a' * 64),
        ),
        throwsFormatException,
        reason:
            'a candidate archive digest that disagrees with the descriptor '
            'was pinned',
      );
      expect(
        () => FirmwareActivationPin.fromCandidate(
          syntheticCandidate(
            candidateArchiveByteLength: fixtureArchiveByteLength + 1,
          ),
        ),
        throwsFormatException,
        reason:
            'a candidate archive size that disagrees with the descriptor was '
            'pinned',
      );
      expect(
        () => FirmwareActivationPin.fromCandidate(
          syntheticCandidate(repository: 'someone-else/decent-firmware'),
        ),
        throwsFormatException,
        reason: 'a candidate from another repository was pinned',
      );
    });

    test('rejects a non-positive build and malformed digests', () {
      final json = FirmwareActivationPin.fromCandidate(syntheticCandidate())
          .toJson();

      expect(
        () => FirmwareActivationPin.fromJson({...json, 'expectedBuild': 0}),
        throwsFormatException,
      );
      expect(
        () => FirmwareActivationPin.fromJson({
          ...json,
          'archiveSha256': 'not-a-digest',
        }),
        throwsFormatException,
      );
      expect(
        () => FirmwareActivationPin.fromJson({
          ...json,
          'releaseTag': 'de1-beta-v1.2.3',
        }),
        throwsFormatException,
      );
      expect(
        () => FirmwareActivationPin.fromJson({...json, 'extra': true}),
        throwsFormatException,
      );
    });

    test('rejects target evidence that is not a durable machine identity', () {
      for (final rejected in ['', '0', '  ', 'DE1\n0042', 'x' * 129]) {
        expect(
          () => de1Target(durableMachineId: rejected),
          throwsFormatException,
          reason: 'identity was accepted as durable',
        );
      }
      expect(() => de1Target(model: ''), throwsFormatException);
      expect(
        FirmwareActivationTarget(
          family: FirmwareReleaseFamily.de1,
          model: 'DE1Pro',
        ).hasDurableIdentity,
        isFalse,
      );
    });
  });

  group('durable evidence across restart', () {
    test('persists transfer intent and reloads it from disk', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);

      final reloaded = openStore();
      final record = expectRecord(reloaded.readForTarget(target));

      expect(record.operationId, 'op-1');
      expect(record.state, FirmwareActivationState.transferIntent);
      expect(record.recordedAt, fixedNow);
      expect(record.recordedAt.isUtc, isTrue);
      expect(record.pin.toJson(), pin.toJson());
      expect(record.target.toJson(), target.toJson());
    });

    test('persists staged completion and reloads it from disk', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      store.recordStaged(operationId: 'op-1', target: target, pin: pin);

      final record = expectRecord(openStore().readForTarget(target));

      expect(record.state, FirmwareActivationState.staged);
      expect(record.pin.expectedBuild, 1358);
      expect(record.stagedAt, fixedNow);
    });

    test(
      'stamps the reported transfer time separately from the intent time',
      () {
        var clock = fixedNow;
        final clocked = openStore(now: () => clock);
        clocked.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        );
        clock = fixedNow.add(const Duration(minutes: 5));
        clocked.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        );

        final record = expectRecord(openStore().readForOperation('op-1'));

        expect(record.recordedAt, fixedNow);
        expect(record.stagedAt, fixedNow.add(const Duration(minutes: 5)));
        expect(record.stagedAt!.isUtc, isTrue);
        expect(record.stagedAtMillis, greaterThan(record.recordedAtMillis));
      },
    );

    test('accepts a reported transfer time in the intent millisecond', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      store.recordStaged(operationId: 'op-1', target: target, pin: pin);

      final record = expectRecord(openStore().readForOperation('op-1'));

      expect(record.stagedAt, record.recordedAt);
      expect(record.state, FirmwareActivationState.staged);
    });

    test('refuses a reported transfer time before the intent without '
        'touching the record', () {
      var clock = fixedNow;
      final clocked = openStore(now: () => clock);
      clocked.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final intentBytes = stateFile().readAsBytesSync();
      clock = fixedNow.subtract(const Duration(minutes: 1));

      expect(
        () => clocked.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.stagedTimeNotAdvancing,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), intentBytes);

      final reloaded = expectRecord(openStore().readForOperation('op-1'));
      expect(reloaded.state, FirmwareActivationState.transferIntent);
      expect(reloaded.stagedAt, isNull);
    });

    test('keeps a staged record written before the field existed readable', () {
      final envelope = <String, Object?>{
        'schemaVersion': firmwareActivationSchemaVersion,
        'records': <Object?>[
          <String, Object?>{
            'operationId': 'op-1',
            'recordedAtMillis': fixedNow.millisecondsSinceEpoch,
            'target': de1Target().toJson(),
            'pin': de1Pin().toJson(),
            'state': 'staged',
          },
        ],
      };
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(jsonEncode(envelope));

      final record = expectRecord(openStore().readForOperation('op-1'));

      expect(record.state, FirmwareActivationState.staged);
      expect(record.recordedAt, fixedNow);
      expect(record.stagedAt, isNull);

      openStore().recordTransferIntent(
        operationId: 'op-2',
        target: de1Target(durableMachineId: de1SecondMachineId),
        pin: de1Pin(),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).stagedAt,
        isNull,
        reason: 'the intent time must never be imputed as a stage time',
      );
    });

    test('never infers staged evidence from a recorded intent', () {
      final target = de1Target();
      store.recordTransferIntent(
        operationId: 'op-1',
        target: target,
        pin: de1Pin(),
      );

      final record = expectRecord(openStore().readForTarget(target));

      expect(record.state, FirmwareActivationState.transferIntent);
      expect(record.state, isNot(FirmwareActivationState.staged));
    });

    test('stamps the recorded time from the injected clock in UTC', () {
      final target = de1Target();
      final local = DateTime.parse('2026-11-30T09:30:15.250+02:00');
      openStore(now: () => local).recordTransferIntent(
        operationId: 'op-1',
        target: target,
        pin: de1Pin(),
      );

      final record = expectRecord(openStore().readForTarget(target));

      expect(record.recordedAt.isUtc, isTrue);
      expect(record.recordedAt, DateTime.utc(2026, 11, 30, 7, 30, 15, 250));
    });

    test('writes a fixed envelope shape with no free-form maps', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      final envelope =
          jsonDecode(stateFile().readAsStringSync()) as Map<String, Object?>;

      expect(envelope.keys.toList(), ['schemaVersion', 'records']);
      expect(envelope['schemaVersion'], firmwareActivationSchemaVersion);
      final record = (envelope['records']! as List<Object?>).single;
      expect(record, isA<Map<String, Object?>>());
      expect((record! as Map<String, Object?>).keys.toList(), [
        'operationId',
        'recordedAtMillis',
        'stagedAtMillis',
        'target',
        'pin',
        'state',
      ]);
    });
  });

  group('machine scoping', () {
    test('keeps two machines of the same family and model apart', () {
      store.recordTransferIntent(
        operationId: 'op-a',
        target: de1Target(durableMachineId: de1MachineId),
        pin: de1Pin(),
      );
      store.recordTransferIntent(
        operationId: 'op-b',
        target: de1Target(durableMachineId: de1SecondMachineId),
        pin: de1Pin(),
      );

      expect(
        expectRecord(store.readForTarget(de1Target())).operationId,
        'op-a',
      );
      expect(
        expectRecord(
          store.readForTarget(de1Target(durableMachineId: de1SecondMachineId)),
        ).operationId,
        'op-b',
      );

      final reloaded = openStore();
      expect(
        expectRecord(
          reloaded.readForTarget(de1Target(durableMachineId: de1MachineId)),
        ).operationId,
        'op-a',
      );
      expect(
        expectRecord(
          reloaded.readForTarget(
            de1Target(durableMachineId: de1SecondMachineId),
          ),
        ).operationId,
        'op-b',
      );
    });

    test(
      'never matches a machine family or model without durable identity',
      () {
        final anonymous = de1Target(durableMachineId: null);
        store.recordTransferIntent(
          operationId: 'op-1',
          target: anonymous,
          pin: de1Pin(),
        );

        expectMissing(store.readForTarget(anonymous));
        expectMissing(store.readForTarget(de1Target()));
        expect(
          expectRecord(openStore().readForOperation('op-1'))
              .target
              .hasDurableIdentity,
          isFalse,
        );
        expectMissing(openStore().readForTarget(de1Target()));
      },
    );

    test('preserves a second anonymous machine by operation only', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(durableMachineId: null),
        pin: de1Pin(),
      );
      store.recordTransferIntent(
        operationId: 'op-2',
        target: de1Target(durableMachineId: null),
        pin: de1Pin(),
      );

      final reloaded = openStore();
      expect(
        expectRecord(reloaded.readForOperation('op-1')).operationId,
        'op-1',
      );
      expect(
        expectRecord(reloaded.readForOperation('op-2')).operationId,
        'op-2',
      );
      expectMissing(reloaded.readForTarget(de1Target()));
    });

    test('a pending record blocks another operation for the same machine', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(),
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.pendingRecordConflict,
          ),
        ),
      );
      expect(
        expectRecord(openStore().readForTarget(de1Target())).operationId,
        'op-1',
      );
    });

    test('never presents evidence recorded for a different known model', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(model: 'DE1Pro'),
        pin: de1Pin(),
      );

      expectMissing(openStore().readForTarget(de1Target(model: 'DE1XL')));
      expect(
        expectRecord(openStore().readForTarget(de1Target(model: 'DE1Pro')))
            .operationId,
        'op-1',
      );
    });

    test('keeps the durable identity reserved for another known model', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(model: 'DE1Pro'),
        pin: de1Pin(),
      );
      final recorded = stateFile().readAsBytesSync();

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(model: 'DE1XL'),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.pendingRecordConflict,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), recorded);
      expect(
        expectRecord(openStore().readForOperation('op-1')).target.model,
        'DE1Pro',
      );
    });
  });

  group('exact operation binding', () {
    test('staged completion requires the intent of that exact operation', () {
      expect(
        () => store.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.unknownOperation,
          ),
        ),
      );
      expect(stateFile().existsSync(), isFalse);
    });

    test('staged completion requires the pinned candidate of the intent', () {
      final target = de1Target();
      store.recordTransferIntent(
        operationId: 'op-1',
        target: target,
        pin: de1Pin(),
      );

      expect(
        () => store.recordStaged(
          operationId: 'op-1',
          target: target,
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.pinnedCandidateMismatch,
          ),
        ),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('staged completion requires the exact recorded target', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      for (final other in [
        de1Target(durableMachineId: de1SecondMachineId),
        de1Target(durableMachineId: null),
        de1Target(model: 'DE1XL'),
      ]) {
        expect(
          () => store.recordStaged(
            operationId: 'op-1',
            target: other,
            pin: de1Pin(),
          ),
          throwsA(
            isA<FirmwareActivationWriteException>().having(
              (error) => error.rejection,
              'rejection',
              FirmwareActivationWriteRejection.targetMismatch,
            ),
          ),
        );
      }
    });

    test('rejects a target family that disagrees with the pinned release', () {
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: FirmwareActivationTarget(
            family: FirmwareReleaseFamily.bengle,
            model: 'Bengle',
            durableMachineId: bengleMachineId,
          ),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.familyMismatch,
          ),
        ),
      );
      expect(stateFile().existsSync(), isFalse);
    });

    test('duplicate identical mutations are idempotent', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      final afterIntent = stateFile().readAsBytesSync();

      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      expect(stateFile().readAsBytesSync(), afterIntent);

      store.recordStaged(operationId: 'op-1', target: target, pin: pin);
      final afterStaged = stateFile().readAsBytesSync();

      store.recordStaged(operationId: 'op-1', target: target, pin: pin);
      expect(stateFile().readAsBytesSync(), afterStaged);
    });

    test('staged completion needs the exact pinned release identities', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      final recorded = stateFile().readAsBytesSync();

      final variants = <String, FirmwareReleaseCandidate>{
        'releaseId': syntheticCandidate(releaseId: 9999),
        'descriptorAssetId': syntheticCandidate(descriptorAssetId: 9998),
        'archiveAssetId': syntheticCandidate(archiveAssetId: 9997),
      };
      for (final entry in variants.entries) {
        final varied = FirmwareActivationPin.fromCandidate(entry.value);
        final base = pin.toJson();
        final other = varied.toJson();

        expect(
          ({...other}..remove(entry.key)),
          ({...base}..remove(entry.key)),
          reason: 'only ${entry.key} may differ between the two pins',
        );
        expect(
          other[entry.key],
          isNot(base[entry.key]),
          reason: 'the ${entry.key} variant must actually differ',
        );
        expect(
          () => store.recordStaged(
            operationId: 'op-1',
            target: target,
            pin: varied,
          ),
          throwsA(
            isA<FirmwareActivationWriteException>().having(
              (error) => error.rejection,
              'rejection',
              FirmwareActivationWriteRejection.pinnedCandidateMismatch,
            ),
          ),
          reason:
              'a different ${entry.key} was accepted as the pinned '
              'candidate',
        );
        expect(stateFile().readAsBytesSync(), recorded);
      }
    });

    test('rejects a stale intent for an operation already staged', () {
      final target = de1Target();
      final pin = de1Pin();
      store.recordTransferIntent(operationId: 'op-1', target: target, pin: pin);
      store.recordStaged(operationId: 'op-1', target: target, pin: pin);
      final stagedBytes = stateFile().readAsBytesSync();

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: target,
          pin: pin,
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.operationConflict,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), stagedBytes);
    });

    test('rejects an invalid operation identifier', () {
      expect(
        () => store.recordTransferIntent(
          operationId: '',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsFormatException,
      );
      expect(() => store.readForOperation(''), throwsFormatException);
      expect(stateFile().existsSync(), isFalse);
    });
  });

  group('unreadable snapshots', () {
    test('reports corruption and refuses to overwrite it', () {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync('{"schemaVersion": 1, "records": [');

      final unreadable = expectUnreadable(store.readForTarget(de1Target()));
      expect(unreadable.problem, FirmwareActivationSnapshotProblem.malformed);
      final corruptBytes = stateFile().readAsBytesSync();

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.snapshotUnreadable,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), corruptBytes);
    });

    test('reports an unsupported schema version explicitly', () {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(
        jsonEncode({'schemaVersion': 2, 'records': <Object?>[]}),
      );

      final unreadable = expectUnreadable(openStore().readForOperation('op-1'));

      expect(
        unreadable.problem,
        FirmwareActivationSnapshotProblem.unsupportedVersion,
      );
      expect(unreadable.detail, contains('2'));
    });

    test('reports a snapshot beyond the byte bound', () {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(
        'a' * (firmwareActivationSnapshotMaxBytes + 1),
      );

      final unreadable = expectUnreadable(store.readForTarget(de1Target()));

      expect(unreadable.problem, FirmwareActivationSnapshotProblem.oversized);
    });

    test('reports a snapshot whose record shape is invalid', () {
      stateFile().parent.createSync(recursive: true);
      final envelope = <String, Object?>{
        'schemaVersion': firmwareActivationSchemaVersion,
        'records': <Object?>[
          <String, Object?>{
            'operationId': 'op-1',
            'recordedAtMillis': 1,
            'target': <String, Object?>{
              'family': 'de1',
              'model': 'DE1Pro',
              'durableMachineId': de1MachineId,
            },
            'state': 'staged',
          },
        ],
      };
      stateFile().writeAsStringSync(jsonEncode(envelope));

      expect(
        expectUnreadable(store.readForTarget(de1Target())).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
    });

    test('reports an oversized record count as malformed', () {
      final records = <Object?>[
        for (var index = 0; index <= firmwareActivationMaxRecords; index++)
          <String, Object?>{
            'operationId': 'op-$index',
            'recordedAtMillis': 1,
            'target': <String, Object?>{
              'family': 'de1',
              'model': 'DE1Pro',
              'durableMachineId': null,
            },
            'pin': de1Pin().toJson(),
            'state': 'transfer_intent',
          },
      ];
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(
        jsonEncode({
          'schemaVersion': firmwareActivationSchemaVersion,
          'records': records,
        }),
      );

      expect(
        expectUnreadable(store.readForTarget(de1Target())).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
    });

    test('ignores a partial staging file left by an interrupted write', () {
      stagingFile().parent.createSync(recursive: true);
      stagingFile().writeAsStringSync('{"schemaVersion": 1, "rec');

      expectMissing(store.readForTarget(de1Target()));

      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        expectRecord(store.readForTarget(de1Target())).operationId,
        'op-1',
      );
      expect(stagingFile().existsSync(), isFalse);
    });
  });

  group('recorded time bounds', () {
    Map<String, Object?> envelopeWithRecordedAt(Object? recordedAtMillis) =>
        <String, Object?>{
          'schemaVersion': firmwareActivationSchemaVersion,
          'records': <Object?>[
            <String, Object?>{
              'operationId': 'op-extreme',
              'recordedAtMillis': recordedAtMillis,
              'target': <String, Object?>{
                'family': 'de1',
                'model': 'DE1Pro',
                'durableMachineId': de1SecondMachineId,
              },
              'pin': de1Pin().toJson(),
              'state': 'transfer_intent',
            },
          ],
        };

    void writeEnvelope(Map<String, Object?> envelope) {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(jsonEncode(envelope));
    }

    void expectMutationRefusedAndBytesKept(List<int> original) {
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.snapshotUnreadable,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), original);
    }

    test('accepts the last representable UTC millisecond unchanged', () {
      const lastMillis = 8640000000000000;
      writeEnvelope(envelopeWithRecordedAt(lastMillis));

      final record = expectRecord(store.readForOperation('op-extreme'));
      expect(record.recordedAtMillis, lastMillis);
      expect(record.recordedAt.isUtc, isTrue);

      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      final reloaded = openStore();
      expect(
        expectRecord(reloaded.readForOperation('op-extreme')).recordedAtMillis,
        lastMillis,
        reason: 'a representable recorded time changed when it was rewritten',
      );
    });

    test('rejects the first representable millisecond before the epoch', () {
      writeEnvelope(envelopeWithRecordedAt(-8640000000000000));
      final original = stateFile().readAsBytesSync();

      expect(
        expectUnreadable(store.readForOperation('op-extreme')).problem,
        FirmwareActivationSnapshotProblem.malformed,
        reason: 'a pre-epoch activation time was not reported as malformed',
      );
      expectMutationRefusedAndBytesKept(original);
    });

    test('reports an out-of-range recorded time as malformed, not a crash', () {
      for (final rejected in <int>[
        8640000000000001,
        -8640000000000001,
        9223372036854775807,
      ]) {
        writeEnvelope(envelopeWithRecordedAt(rejected));
        final original = stateFile().readAsBytesSync();

        final unreadable = expectUnreadable(
          store.readForOperation('op-extreme'),
        );
        expect(
          unreadable.problem,
          FirmwareActivationSnapshotProblem.malformed,
          reason: 'recordedAtMillis $rejected was not reported as malformed',
        );
        expect(
          unreadable.detail,
          isNot(contains('$rejected')),
          reason: 'the diagnostic carries the stored value',
        );
        expectMutationRefusedAndBytesKept(original);
      }
    });
  });

  group('stored transfer time', () {
    Map<String, Object?> envelopeWithStageTime(
      Object? stagedAtMillis, {
      String state = 'staged',
    }) => <String, Object?>{
      'schemaVersion': firmwareActivationSchemaVersion,
      'records': <Object?>[
        <String, Object?>{
          'operationId': 'op-staged',
          'recordedAtMillis': fixedNow.millisecondsSinceEpoch,
          'stagedAtMillis': stagedAtMillis,
          'target': <String, Object?>{
            'family': 'de1',
            'model': 'DE1Pro',
            'durableMachineId': de1MachineId,
          },
          'pin': de1Pin().toJson(),
          'state': state,
        },
      ],
    };

    void writeEnvelope(Map<String, Object?> envelope) {
      stateFile().parent.createSync(recursive: true);
      stateFile().writeAsStringSync(jsonEncode(envelope));
    }

    test('reports a stage time before the recorded intent as malformed', () {
      writeEnvelope(envelopeWithStageTime(fixedNow.millisecondsSinceEpoch - 1));
      final original = stateFile().readAsBytesSync();

      expect(
        expectUnreadable(store.readForOperation('op-staged')).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
      expect(stateFile().readAsBytesSync(), original);
    });

    test('reports a transfer intent carrying a stage time as malformed', () {
      writeEnvelope(
        envelopeWithStageTime(
          fixedNow.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
          state: 'transfer_intent',
        ),
      );

      expect(
        expectUnreadable(store.readForOperation('op-staged')).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
    });

    test('reports an unrepresentable stage time as malformed', () {
      writeEnvelope(envelopeWithStageTime(9223372036854775807));

      expect(
        expectUnreadable(store.readForOperation('op-staged')).problem,
        FirmwareActivationSnapshotProblem.malformed,
      );
    });

    test('round-trips a stored stage time through the versioned record', () {
      final stagedAt = fixedNow.add(const Duration(minutes: 5));
      writeEnvelope(envelopeWithStageTime(stagedAt.millisecondsSinceEpoch));

      final record = expectRecord(store.readForOperation('op-staged'));
      expect(record.recordedAt, fixedNow);
      expect(record.stagedAt, stagedAt);
    });
  });

  group('write failures', () {
    test('keeps the previous snapshot when the staging write fails', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final previous = stateFile().readAsBytesSync();
      final failing = openStore(
        operations: FaultyOperations(failStagingWrite: true),
      );

      expect(
        () => failing.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(durableMachineId: de1SecondMachineId),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.writeFailed,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), previous);
      expectMissing(
        openStore().readForTarget(
          de1Target(durableMachineId: de1SecondMachineId),
        ),
      );
      expect(
        expectRecord(openStore().readForTarget(de1Target())).operationId,
        'op-1',
      );
    });

    test('keeps the previous snapshot when the replacement rename fails', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final previous = stateFile().readAsBytesSync();
      final failing = openStore(operations: FaultyOperations(failRename: true));

      expect(
        () => failing.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(durableMachineId: de1SecondMachineId),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.writeFailed,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), previous);
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.staged,
      );
    });

    test('reports an indeterminate outcome when the snapshot is lost', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final failing = openStore(
        operations: FaultyOperations(loseSnapshotOnRename: true),
      );

      expect(
        () => failing.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(durableMachineId: de1SecondMachineId),
          pin: de1Pin(),
        ),
        throwsA(isA<FirmwareActivationIndeterminateWriteException>()),
      );
      expect(stateFile().existsSync(), isFalse);
    });

    test(
      'reports an indeterminate outcome when the observation is corrupt',
      () {
        store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        );
        final failing = openStore(
          operations: FaultyOperations(corruptSnapshotOnRename: true),
        );

        expect(
          () => failing.recordStaged(
            operationId: 'op-1',
            target: de1Target(),
            pin: de1Pin(),
          ),
          throwsA(isA<FirmwareActivationIndeterminateWriteException>()),
        );
        expect(
          expectUnreadable(openStore().readForOperation('op-1')).problem,
          FirmwareActivationSnapshotProblem.malformed,
        );
      },
    );

    test('treats a completed replacement reported as failed as committed', () {
      final failing = openStore(
        operations: FaultyOperations(renameCompletesThenFails: true),
      );

      expect(
        () => failing.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        returnsNormally,
      );

      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.transferIntent,
      );
    });
  });

  // Every linked target stays inside the per-test temp root. These are path
  // safety guards for the store's own directory, not an exploit harness.
  group('owned path safety', () {
    Directory ownedDirectory() =>
        Directory(p.join(supportRoot.path, firmwareActivationDirectoryName));

    File canaryFile() => File(p.join(supportRoot.path, 'canary.json'));

    File blockerFile() =>
        File(p.join(supportRoot.path, firmwareActivationDirectoryName));

    File stagedPathFile() =>
        File(p.join(ownedDirectory().path, firmwareActivationStagingFileName));

    test('refuses a linked activation directory instead of reading it', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final foreign = Directory(p.join(supportRoot.path, 'foreign'));
      ownedDirectory().renameSync(foreign.path);
      final foreignState = File(
        p.join(foreign.path, firmwareActivationFileName),
      );
      final foreignBytes = foreignState.readAsBytesSync();
      Link(ownedDirectory().path).createSync(foreign.path);

      expect(
        expectUnreadable(store.readForTarget(de1Target())).problem,
        FirmwareActivationSnapshotProblem.pathUnavailable,
      );
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(durableMachineId: de1SecondMachineId),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.snapshotUnreadable,
          ),
        ),
      );
      expect(foreignState.readAsBytesSync(), foreignBytes);
      expect(Link(ownedDirectory().path).targetSync(), foreign.path);
    });

    test('refuses to write into a linked activation directory', () {
      final foreign = Directory(p.join(supportRoot.path, 'foreign-empty'))
        ..createSync();
      Link(ownedDirectory().path).createSync(foreign.path);

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.snapshotUnreadable,
          ),
        ),
      );
      expect(foreign.listSync(), isEmpty);
      expect(Link(ownedDirectory().path).targetSync(), foreign.path);
    });

    test('refuses a non-directory where its own directory belongs', () {
      final blocker = blockerFile()..writeAsBytesSync([1, 2, 3]);

      expect(
        expectUnreadable(store.readForTarget(de1Target())).problem,
        FirmwareActivationSnapshotProblem.pathUnavailable,
      );
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(isA<FirmwareActivationWriteException>()),
      );
      expect(blocker.readAsBytesSync(), [1, 2, 3]);
    });

    test('refuses a linked record path without touching its target', () {
      ownedDirectory().createSync(recursive: true);
      final canary = canaryFile()..writeAsStringSync('canary-bytes');
      Link(p.join(ownedDirectory().path, firmwareActivationFileName))
          .createSync(canary.path);

      expect(
        expectUnreadable(store.readForTarget(de1Target())).problem,
        FirmwareActivationSnapshotProblem.pathUnavailable,
      );
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.snapshotUnreadable,
          ),
        ),
      );
      expect(canary.readAsStringSync(), 'canary-bytes');
    });

    test('refuses a linked staging path without truncating its target', () {
      ownedDirectory().createSync(recursive: true);
      final canary = canaryFile()..writeAsStringSync('canary-bytes');
      Link(stagedPathFile().path).createSync(canary.path);

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.writeFailed,
          ),
        ),
      );
      expect(canary.readAsStringSync(), 'canary-bytes');
      expect(stateFile().existsSync(), isFalse);
      expect(Link(stagedPathFile().path).targetSync(), canary.path);
    });

    test('discards a stale staging file instead of rewriting it in place', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      stagedPathFile().writeAsStringSync('stale-partial');

      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.staged,
      );
      expect(stagedPathFile().existsSync(), isFalse);
    });
  });

  group('bounded store and isolation', () {
    test('refuses a record beyond the bound instead of evicting evidence', () {
      for (var index = 0; index < firmwareActivationMaxRecords; index++) {
        store.recordTransferIntent(
          operationId: 'op-$index',
          target: de1Target(durableMachineId: 'machine-$index'),
          pin: de1Pin(),
        );
      }

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-overflow',
          target: de1Target(durableMachineId: 'machine-overflow'),
          pin: de1Pin(),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.recordLimitReached,
          ),
        ),
      );

      final reloaded = openStore();
      for (var index = 0; index < firmwareActivationMaxRecords; index++) {
        expect(
          expectRecord(
            reloaded.readForTarget(
              de1Target(durableMachineId: 'machine-$index'),
            ),
          ).operationId,
          'op-$index',
        );
      }
    });

    test('writes inside its own directory and changes no other app data', () {
      final database = File(
        p.join(supportRoot.path, 'streamline_bridge.sqlite'),
      )..writeAsBytesSync([9, 8, 7, 6]);
      final hiveFile = File(p.join(supportRoot.path, 'store', 'box.hive'))
        ..createSync(recursive: true)
        ..writeAsStringSync('hive-bytes');
      final databaseBytes = database.readAsBytesSync();

      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(database.readAsBytesSync(), databaseBytes);
      expect(hiveFile.readAsStringSync(), 'hive-bytes');
      final owned = Directory(
        p.join(supportRoot.path, firmwareActivationDirectoryName),
      );
      expect(
        owned.listSync().map((entity) => p.basename(entity.path)).toList(),
        [firmwareActivationFileName],
      );
      expect(
        supportRoot.listSync().map((entity) => p.basename(entity.path)).toSet(),
        {'streamline_bridge.sqlite', 'store', firmwareActivationDirectoryName},
      );
    });

    test('a second store instance sees the record the first one wrote', () {
      final first = openStore();
      final second = openStore();
      expectMissing(second.readForOperation('op-1'));

      first.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(expectRecord(second.readForOperation('op-1')).operationId, 'op-1');
    });
  });

  group('activation lifecycle transitions', () {
    Matcher writeRejected(FirmwareActivationWriteRejection rejection) =>
        isA<FirmwareActivationWriteException>().having(
          (error) => error.rejection,
          'rejection',
          rejection,
        );

    test('a transfer intent cannot be recorded as verified active', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.notStaged)),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('refuses a verified activation for an unrecorded operation', () {
      expect(
        () => store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.unknownOperation),
        ),
      );
    });

    test('records verified activation for exactly the staged evidence', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      final record = expectRecord(openStore().readForOperation('op-1'));
      expect(record.state, FirmwareActivationState.verifiedActive);
      expect(record.target.durableMachineId, de1MachineId);
      expect(record.pin.toJson(), de1Pin().toJson());
      expect(record.recordedAt, fixedNow);
    });

    test(
      'refuses a verified activation for a record staged at another time',
      () {
        store.recordTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        );
        store.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        );

        expect(
          () => store.recordVerifiedActive(
            operationId: 'op-1',
            target: de1Target(),
            pin: de1Pin(),
            expectedStagedAt: fixedNow.add(const Duration(milliseconds: 1)),
          ),
          throwsA(
            writeRejected(FirmwareActivationWriteRejection.stagedTimeMismatch),
          ),
        );
        expect(
          expectRecord(openStore().readForOperation('op-1')).state,
          FirmwareActivationState.staged,
        );

        store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
          expectedStagedAt: fixedNow,
        );

        expect(
          expectRecord(openStore().readForOperation('op-1')).state,
          FirmwareActivationState.verifiedActive,
        );
      },
    );

    test('treats an identical verified activation as a no-op', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final before = stateFile().readAsStringSync();

      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(stateFile().readAsStringSync(), before);
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.verifiedActive,
      );
    });

    test('refuses a verified activation for another target or candidate', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(model: 'DE1XL'),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.targetMismatch)),
      );
      expect(
        () => store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          writeRejected(
            FirmwareActivationWriteRejection.pinnedCandidateMismatch,
          ),
        ),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.staged,
      );
    });

    test('never moves terminal evidence back to staged', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.operationConflict),
        ),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.verifiedActive,
      );
    });

    test('a new intent supersedes only this machine terminal evidence', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final otherTarget = de1Target(durableMachineId: de1SecondMachineId);
      store.recordTransferIntent(
        operationId: 'op-2',
        target: otherTarget,
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-2',
        target: otherTarget,
        pin: de1Pin(),
      );

      final previousBytes = stateFile().readAsBytesSync();
      expect(
        () => store.recordTransferIntent(
          operationId: 'op-3',
          target: de1Target(model: 'DE1XL'),
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          isA<FirmwareActivationWriteException>().having(
            (error) => error.rejection,
            'rejection',
            FirmwareActivationWriteRejection.targetMismatch,
          ),
        ),
      );
      expect(stateFile().readAsBytesSync(), previousBytes);

      store.recordTransferIntent(
        operationId: 'op-3',
        target: de1Target(),
        pin: de1Pin(build: 1359),
      );

      final reloaded = openStore();
      expectMissing(reloaded.readForOperation('op-1'));
      final superseding = expectRecord(reloaded.readForTarget(de1Target()));
      expect(superseding.operationId, 'op-3');
      expect(superseding.state, FirmwareActivationState.transferIntent);
      expect(superseding.pin.expectedBuild, 1359);

      final other = expectRecord(reloaded.readForOperation('op-2'));
      expect(other.target.durableMachineId, de1SecondMachineId);
      expect(other.state, FirmwareActivationState.staged);
      expect(other.pin.toJson(), de1Pin().toJson());
    });

    test('a superseded operation can never complete afterwards', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordTransferIntent(
        operationId: 'op-2',
        target: de1Target(),
        pin: de1Pin(build: 1359),
      );
      final afterSupersession = stateFile().readAsBytesSync();

      expect(
        () => store.recordStaged(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.unknownOperation),
        ),
      );
      expect(
        () => store.recordVerifiedActive(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.unknownOperation),
        ),
      );
      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.unknownOperation),
        ),
      );
      expect(stateFile().readAsBytesSync(), afterSupersession);
      expect(
        expectRecord(openStore().readForOperation('op-2')).state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('staged evidence still blocks a new intent for its machine', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final stagedBytes = stateFile().readAsBytesSync();

      expect(
        () => store.recordTransferIntent(
          operationId: 'op-2',
          target: de1Target(),
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.pendingRecordConflict),
        ),
      );
      expect(stateFile().readAsBytesSync(), stagedBytes);
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.staged,
      );
    });

    test('releases only the exact pre-erase intent of one operation', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordTransferIntent(
        operationId: 'op-2',
        target: de1Target(durableMachineId: de1SecondMachineId),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-2',
        target: de1Target(durableMachineId: de1SecondMachineId),
        pin: de1Pin(),
      );

      store.releaseTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      final reloaded = openStore();
      expectMissing(reloaded.readForOperation('op-1'));
      expectMissing(reloaded.readForTarget(de1Target()));
      expect(
        expectRecord(reloaded.readForOperation('op-2')).state,
        FirmwareActivationState.staged,
      );
    });

    test('refuses to release an operation it no longer holds', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.releaseTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(
          writeRejected(FirmwareActivationWriteRejection.unknownOperation),
        ),
      );
    });

    test('never releases evidence once the transfer was reported', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.notReleasable)),
      );

      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.notReleasable)),
      );

      final record = expectRecord(openStore().readForOperation('op-1'));
      expect(record.state, FirmwareActivationState.verifiedActive);
      expect(record.pin.expectedBuild, 1358);
    });

    test('refuses a release for another target or candidate', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(model: 'DE1XL'),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.targetMismatch)),
      );
      expect(
        () => store.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(build: 1359),
        ),
        throwsA(
          writeRejected(
            FirmwareActivationWriteRejection.pinnedCandidateMismatch,
          ),
        ),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('keeps the intent durable when the release write fails', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      final failing = openStore(
        operations: FaultyOperations(failStagingWrite: true),
      );

      expect(
        () => failing.releaseTransferIntent(
          operationId: 'op-1',
          target: de1Target(),
          pin: de1Pin(),
        ),
        throwsA(writeRejected(FirmwareActivationWriteRejection.writeFailed)),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.transferIntent,
      );
    });

    test('round-trips the terminal state inside the versioned record', () {
      store.recordTransferIntent(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordStaged(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );
      store.recordVerifiedActive(
        operationId: 'op-1',
        target: de1Target(),
        pin: de1Pin(),
      );

      final decoded = jsonDecode(stateFile().readAsStringSync()) as Map;
      expect(decoded['schemaVersion'], firmwareActivationSchemaVersion);
      expect(
        (decoded['records'] as List).single,
        containsPair('state', 'verified_active'),
      );
      expect(
        expectRecord(openStore().readForOperation('op-1')).state,
        FirmwareActivationState.verifiedActive,
      );
    });
  });
}
