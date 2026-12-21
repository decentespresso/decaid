import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_release_evidence_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'release_fixtures.dart';

const FirmwareReleaseFamily de1 = FirmwareReleaseFamily.de1;
const FirmwareReleaseFamily bengle = FirmwareReleaseFamily.bengle;
const FirmwareReleaseChannel stable = FirmwareReleaseChannel.stable;
const FirmwareReleaseChannel nightly = FirmwareReleaseChannel.nightly;

const List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> _streams = [
  (de1, stable),
  (de1, nightly),
  (bengle, stable),
  (bengle, nightly),
];

void main() {
  late Directory root;
  late File evidenceFile;
  late DateTime now;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('firmware-release-evidence');
    evidenceFile = File('${root.path}/$firmwareReleaseEvidenceFileName');
    now = DateTime.utc(2030, 1, 1, 12);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  FirmwareReleaseEvidenceFileStore store({
    File? file,
    String repository = firmwareReleaseRepository,
    Duration? maxAge,
  }) => FirmwareReleaseEvidenceFileStore(
    file: file ?? evidenceFile,
    repository: repository,
    maxAge: maxAge ?? firmwareReleaseEvidenceMaxAge,
  );

  String streamKey(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  ) => '${family.wireName}/${channel.wireName}';

  Map<String, Object?> envelope() =>
      jsonDecode(evidenceFile.readAsStringSync()) as Map<String, Object?>;

  Map<String, Object?> streams() =>
      (envelope()['streams']! as Map<String, Object?>);

  Map<String, Object?> entryFor(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  ) => streams()[streamKey(family, channel)]! as Map<String, Object?>;

  Future<FirmwareReleaseEvidence?> restore(
    FirmwareReleaseEvidenceFileStore target,
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  ) => withClock(
    Clock(() => now),
    () => target.restore(family: family, channel: channel),
  );

  Future<bool> record(
    FirmwareReleaseEvidenceFileStore target,
    FirmwareReleaseEvidence evidence,
  ) => withClock(Clock(() => now), () => target.record(evidence));

  group('durable completed evidence', () {
    test('keeps four independent streams across a recreated store', () async {
      final first = store();
      final observed = <String, FirmwareReleaseEvidence>{};
      for (final (family, channel) in _streams) {
        final evidence = _evidence(
          family,
          channel,
          checkedAt: now.subtract(Duration(minutes: observed.length)),
          archiveSha256: _shaFor(channel),
        );
        expect(await record(first, evidence), isTrue);
        observed[streamKey(family, channel)] = evidence;
      }

      final recreated = store();
      for (final (family, channel) in _streams) {
        final restored = await restore(recreated, family, channel);
        final expected = observed[streamKey(family, channel)]!;

        expect(restored, isNotNull, reason: streamKey(family, channel));
        expect(restored!.family, family);
        expect(restored.channel, channel);
        expect(restored.status, FirmwareReleaseCheckStatus.available);
        expect(
          restored.checkedAt.isAtSameMomentAs(expected.checkedAt),
          isTrue,
          reason: 'the original observation time is preserved exactly',
        );
        expect(restored.identity, expected.identity);
        expect(restored.identity!.releaseTag, expected.identity!.releaseTag);
        expect(
          restored.identity!.archiveSha256,
          expected.identity!.archiveSha256,
        );
      }
    });

    test(
      'replaces one stream on digest drift and preserves the others',
      () async {
        final first = store();
        for (final (family, channel) in _streams) {
          await record(
            first,
            _evidence(
              family,
              channel,
              checkedAt: now.subtract(
                Duration(minutes: _order(family, channel)),
              ),
            ),
          );
        }
        final originalTags = {
          for (final (family, channel) in _streams)
            streamKey(family, channel): entryFor(family, channel)['checkedAt'],
        };

        now = now.add(const Duration(hours: 2));
        await record(
          first,
          _evidence(de1, stable, checkedAt: now, archiveSha256: _driftedSha),
        );

        final recreated = store();
        final drifted = await restore(recreated, de1, stable);
        expect(drifted!.identity!.archiveSha256, _driftedSha);
        expect(drifted.checkedAt.isAtSameMomentAs(now), isTrue);
        for (final (family, channel) in _streams.skip(1)) {
          final restored = await restore(recreated, family, channel);
          expect(
            restored!.checkedAt.isAtSameMomentAs(
              DateTime.parse(
                originalTags[streamKey(family, channel)]! as String,
              ),
            ),
            isTrue,
            reason: '${streamKey(family, channel)} kept its original time',
          );
        }
      },
    );

    test(
      'a completed empty stream supersedes an older available one',
      () async {
        final first = store();
        await record(first, _evidence(de1, stable, checkedAt: now));
        await record(first, _evidence(de1, nightly, checkedAt: now));

        now = now.add(const Duration(hours: 1));
        expect(
          await record(
            first,
            _evidence(
              de1,
              stable,
              status: FirmwareReleaseCheckStatus.nonePublished,
              checkedAt: now,
            ),
          ),
          isTrue,
        );

        final recreated = store();
        final empty = await restore(recreated, de1, stable);
        expect(empty!.status, FirmwareReleaseCheckStatus.nonePublished);
        expect(empty.identity, isNull);
        expect(empty.checkedAt.isAtSameMomentAs(now), isTrue);

        final nightlyEvidence = await restore(recreated, de1, nightly);
        expect(nightlyEvidence!.status, FirmwareReleaseCheckStatus.available);
        expect(nightlyEvidence.identity, isNotNull);
      },
    );

    test('keeps concurrent stream writes without losing an entry', () async {
      final first = store();
      final results = await Future.wait([
        for (final (family, channel) in _streams)
          record(first, _evidence(family, channel, checkedAt: now)),
      ]);

      expect(results, everyElement(isTrue));
      final recreated = store();
      for (final (family, channel) in _streams) {
        expect(await restore(recreated, family, channel), isNotNull);
      }
    });

    test('ages only from the original observation time', () async {
      await record(store(), _evidence(de1, stable, checkedAt: now));

      now = now.add(const Duration(hours: 5));
      final restored = await restore(store(), de1, stable);

      expect(restored!.ageAt(now), const Duration(hours: 5));
    });

    test(
      'does not offer an observation later than the reading clock',
      () async {
        final future = now.add(const Duration(hours: 6));
        expect(
          await record(store(), _evidence(de1, stable, checkedAt: future)),
          isTrue,
        );

        expect(await restore(store(), de1, stable), isNull);

        now = future.add(const Duration(hours: 1));
        final caughtUp = await restore(store(), de1, stable);
        expect(caughtUp, isNotNull);
        expect(caughtUp!.ageAt(now), const Duration(hours: 1));
      },
    );
  });

  group('bounded, credential and URL free snapshot', () {
    test('persists only the bounded safe identity', () async {
      await record(
        store(),
        _evidence(de1, stable, checkedAt: now, archiveSha256: _driftedSha),
      );

      final raw = evidenceFile.readAsStringSync();
      expect(envelope().keys.toSet(), {'schemaVersion', 'streams'});
      expect(streams().keys.toSet(), {'de1/stable'});
      expect(entryFor(de1, stable).keys.toSet(), {
        'status',
        'checkedAt',
        'release',
      });
      final release = entryFor(de1, stable)['release']! as Map<String, Object?>;
      expect(release.keys.toSet(), {
        'repository',
        'releaseId',
        'releaseTag',
        'releaseVersion',
        'isPrerelease',
        'descriptorAssetId',
        'descriptorByteLength',
        'descriptorSha256',
        'archiveAssetId',
        'archiveByteLength',
        'archiveSha256',
      });
      expect(raw, isNot(contains('http')));
      expect(raw, isNot(contains('github')));
      expect(raw, isNot(contains('token')));
      expect(raw, isNot(contains('manifest')));
      expect(raw, isNot(contains('Provisional fixture release notes')));
      expect(
        raw.length,
        lessThanOrEqualTo(firmwareReleaseEvidenceMaxFileBytes),
      );
      expect(root.listSync().map((entity) => entity.path).toSet(), {
        evidenceFile.path,
      }, reason: 'one indivisible write leaves no staging entity beside it');
    });

    test('refuses evidence for another repository', () async {
      expect(
        await record(
          store(),
          _evidence(
            de1,
            stable,
            checkedAt: now,
            repository: 'someone-else/firmware',
          ),
        ),
        isFalse,
      );
      expect(evidenceFile.existsSync(), isFalse);
    });

    test('refuses evidence whose tag does not name its stream', () async {
      expect(
        await record(store(), _evidence(bengle, stable, checkedAt: now)),
        isTrue,
      );
      final tampered = envelope();
      final streams = tampered['streams']! as Map<String, Object?>;
      final entry = streams['bengle/stable']! as Map<String, Object?>;
      (entry['release']! as Map<String, Object?>)['releaseTag'] =
          'de1-stable-v1.2.3';
      evidenceFile.writeAsStringSync(jsonEncode(tampered));

      expect(await restore(store(), bengle, stable), isNull);
    });
  });

  group('fail closed to absent evidence', () {
    test(
      'reports a missing snapshot as absent, not as an empty stream',
      () async {
        expect(await restore(store(), de1, stable), isNull);
      },
    );

    test(
      'reports malformed JSON as absent and recovers on the next write',
      () async {
        evidenceFile.writeAsStringSync('{"schemaVersion":1,"streams":');
        expect(await restore(store(), de1, stable), isNull);

        expect(
          await record(store(), _evidence(de1, stable, checkedAt: now)),
          isTrue,
        );
        expect(await restore(store(), de1, stable), isNotNull);
      },
    );

    for (final (String name, String body) in [
      ('a body that is not an object', '[]'),
      ('an unknown envelope key', '{"schemaVersion":1,"streams":{},"extra":1}'),
      ('a missing envelope key', '{"schemaVersion":1}'),
      ('a non-numeric schema', '{"schemaVersion":"1","streams":{}}'),
      ('a legacy schema', '{"schemaVersion":0,"streams":{}}'),
      (
        'an unknown stream key',
        '{"schemaVersion":1,"streams":{"de1/beta":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-01-01T12:00:00.000Z')}}}',
      ),
      (
        'an incomplete status',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'incomplete', checkedAt: '2030-01-01T12:00:00.000Z')}}}',
      ),
      (
        'a non-UTC timestamp',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-01-01T12:00:00.000')}}}',
      ),
      (
        'a timestamp that only parses after a normalized invalid date',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-02-30T12:00:00.000Z')}}}',
      ),
      (
        'a timestamp without milliseconds',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-01-01T12:00:00Z')}}}',
      ),
      (
        'a timestamp with an explicit zero offset',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-01-01T12:00:00.000+00:00')}}}',
      ),
      (
        'an available entry without a release',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'available', checkedAt: '2030-01-01T12:00:00.000Z')}}}',
      ),
      (
        'an empty entry with a release',
        '{"schemaVersion":1,"streams":{"de1/stable":'
            '${_entryJson(status: 'none_published', checkedAt: '2030-01-01T12:00:00.000Z', release: _releaseJson())}}}',
      ),
    ]) {
      test('reports $name as absent', () async {
        evidenceFile.writeAsStringSync(body);
        expect(await restore(store(), de1, stable), isNull);
      });
    }

    for (final (String name, String body) in [
      (
        'a bare newer schema',
        jsonEncode({'schemaVersion': 2, 'streams': <String, Object?>{}}),
      ),
      (
        'a newer schema with an additive field',
        jsonEncode({
          'schemaVersion': 2,
          'streams': <String, Object?>{},
          'futureMetadata': {'generation': 7},
        }),
      ),
      (
        'a newer schema that replaced the streams field',
        jsonEncode({
          'schemaVersion': 3,
          'entries': <String, Object?>{},
          'retentionDays': 400,
        }),
      ),
      (
        'a newer schema with a different entry shape',
        jsonEncode({
          'schemaVersion': 2,
          'streams': {
            'de1/stable': {
              'status': 'none_published',
              'observedAtMillis': 1893456000000,
            },
          },
        }),
      ),
      ('a newer schema without a streams field', '{"schemaVersion":2}'),
    ]) {
      test('reports $name as absent and does not overwrite it', () async {
        evidenceFile.writeAsStringSync(body);

        expect(await restore(store(), de1, stable), isNull);
        expect(
          await record(store(), _evidence(de1, stable, checkedAt: now)),
          isFalse,
        );
        expect(evidenceFile.readAsBytesSync(), utf8.encode(body));
        expect(root.listSync().map((entity) => entity.path).toSet(), {
          evidenceFile.path,
        }, reason: 'a refused write leaves no staging entity behind');
      });
    }

    test('replaces a current-version snapshot it cannot recognise', () async {
      final body = '{"schemaVersion":1,"streams":{},"extra":1}';
      evidenceFile.writeAsStringSync(body);

      expect(await restore(store(), de1, stable), isNull);
      expect(
        await record(store(), _evidence(de1, stable, checkedAt: now)),
        isTrue,
      );
      expect(evidenceFile.readAsStringSync(), isNot(body));
      expect(await restore(store(), de1, stable), isNotNull);
    });

    test('reports an oversized snapshot as absent', () async {
      final padding = List<String>.filled(4096, 'aaaaaaaa').join();
      evidenceFile.writeAsStringSync(
        jsonEncode({
          'schemaVersion': 1,
          'streams': {
            'de1/stable': {
              'status': 'none_published',
              'checkedAt': '2030-01-01T12:00:00.000Z',
              'release': null,
              'padding': padding,
            },
          },
        }),
      );

      expect(
        evidenceFile.lengthSync(),
        greaterThan(firmwareReleaseEvidenceMaxFileBytes),
      );
      expect(await restore(store(), de1, stable), isNull);
    });

    test('reports a directory at the snapshot path as absent', () async {
      final directory = Directory('${root.path}/as-directory');
      await directory.create();
      final target = store(file: File(directory.path));

      expect(await restore(target, de1, stable), isNull);
      expect(
        await record(target, _evidence(de1, stable, checkedAt: now)),
        isFalse,
      );
      expect(await directory.exists(), isTrue);
    });

    test('ignores an entry outside the retention window', () async {
      final first = store();
      await record(
        first,
        _evidence(
          de1,
          stable,
          checkedAt: now.subtract(const Duration(days: 91)),
        ),
      );
      await record(first, _evidence(de1, nightly, checkedAt: now));

      final recreated = store();
      expect(await restore(recreated, de1, stable), isNull);
      expect(await restore(recreated, de1, nightly), isNotNull);
    });

    test(
      'reports a write failure without throwing or losing old evidence',
      () async {
        final first = store();
        await record(first, _evidence(de1, stable, checkedAt: now));

        final blockedParent = File('${root.path}/blocked');
        blockedParent.writeAsStringSync('not a directory');
        final blocked = store(
          file: File('${blockedParent.path}/evidence.json'),
        );

        expect(
          await record(blocked, _evidence(de1, nightly, checkedAt: now)),
          isFalse,
        );
        expect(await restore(store(), de1, stable), isNotNull);
      },
    );
  });

  group('bounded reads', () {
    test('reads a truncated snapshot at the byte bound', () async {
      expect(
        await record(store(), _evidence(de1, stable, checkedAt: now)),
        isTrue,
      );
      final whole = evidenceFile.readAsBytesSync();
      final partial = <int>[...whole.sublist(0, whole.length ~/ 2)];
      partial.addAll(
        List<int>.filled(
          firmwareReleaseEvidenceMaxFileBytes - partial.length,
          0x20,
        ),
      );
      evidenceFile.writeAsBytesSync(partial);
      expect(partial, hasLength(firmwareReleaseEvidenceMaxFileBytes));

      expect(await restore(store(), de1, stable), isNull);
      expect(
        await record(store(), _evidence(de1, nightly, checkedAt: now)),
        isTrue,
        reason: 'a snapshot at the bound is readable, so it is replaceable',
      );
      expect(await restore(store(), de1, nightly), isNotNull);
    });

    test('treats a snapshot one byte over the bound as unreadable', () async {
      final oversized = List<int>.filled(
        firmwareReleaseEvidenceMaxFileBytes + 1,
        0x61,
      );
      evidenceFile.writeAsBytesSync(oversized);

      expect(await restore(store(), de1, stable), isNull);
      expect(
        await record(store(), _evidence(de1, stable, checkedAt: now)),
        isFalse,
      );
      expect(evidenceFile.readAsBytesSync(), oversized);
    });

    test('refuses a far oversized snapshot without rewriting it', () async {
      final oversized = List<int>.filled(4 * 1024 * 1024, 0x61);
      evidenceFile.writeAsBytesSync(oversized);

      expect(await restore(store(), de1, stable), isNull);
      expect(
        await record(store(), _evidence(de1, stable, checkedAt: now)),
        isFalse,
      );
      expect(evidenceFile.lengthSync(), oversized.length);
      expect(evidenceFile.readAsBytesSync().first, 0x61);
      expect(root.listSync().map((entity) => entity.path).toSet(), {
        evidenceFile.path,
      });
    });
  });

  group('staging hygiene', () {
    test('leaves an occupied staging-shaped sibling untouched', () async {
      final occupied = File('${evidenceFile.path}.tmp');
      occupied.writeAsStringSync('someone else staged this');

      expect(
        await record(store(), _evidence(de1, stable, checkedAt: now)),
        isTrue,
      );

      expect(await restore(store(), de1, stable), isNotNull);
      expect(occupied.readAsStringSync(), 'someone else staged this');
      expect(root.listSync().map((entity) => entity.path).toSet(), {
        evidenceFile.path,
        occupied.path,
      });
    });

    test('keeps occupied and unrelated siblings on a refused write', () async {
      final occupied = File('${evidenceFile.path}.tmp');
      occupied.writeAsStringSync('someone else staged this');
      final unrelated = File('${root.path}/unrelated.json');
      unrelated.writeAsStringSync('{"other":true}');
      final directory = Directory('${root.path}/as-directory');
      await directory.create();
      final occupiedForTarget = File('${directory.path}.tmp');
      occupiedForTarget.writeAsStringSync('someone else staged this too');

      expect(
        await record(
          store(file: File(directory.path)),
          _evidence(de1, stable, checkedAt: now),
        ),
        isFalse,
      );

      expect(occupied.readAsStringSync(), 'someone else staged this');
      expect(
        occupiedForTarget.readAsStringSync(),
        'someone else staged this too',
      );
      expect(unrelated.readAsStringSync(), '{"other":true}');
      expect(await directory.exists(), isTrue);
      expect(root.listSync().map((entity) => entity.path).toSet(), {
        '${evidenceFile.path}.tmp',
        unrelated.path,
        directory.path,
        occupiedForTarget.path,
      });
    });
  });
}

const String _driftedSha =
    'aaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999';

String _shaFor(FirmwareReleaseChannel channel) =>
    channel == FirmwareReleaseChannel.stable
    ? fixtureArchiveSha256
    : 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff';

int _order(FirmwareReleaseFamily family, FirmwareReleaseChannel channel) =>
    family.index * 2 + channel.index;

FirmwareReleaseEvidence _evidence(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel, {
  FirmwareReleaseCheckStatus status = FirmwareReleaseCheckStatus.available,
  required DateTime checkedAt,
  String? archiveSha256,
  String repository = firmwareReleaseRepository,
}) {
  final tag = '${family.wireName}-${channel.wireName}-v1.2.3';
  return FirmwareReleaseEvidence(
    family: family,
    channel: channel,
    status: status,
    checkedAt: checkedAt,
    identity: status == FirmwareReleaseCheckStatus.available
        ? FirmwareReleaseEvidenceIdentity(
            repository: repository,
            releaseId: 7001,
            releaseTag: tag,
            releaseVersion: FirmwareReleaseVersion.parse('1.2.3'),
            isPrerelease: channel.isPrerelease,
            descriptorAssetId: 70011,
            descriptorByteLength: 512,
            descriptorSha256: fixtureImageSha256,
            archiveAssetId: 70012,
            archiveByteLength: fixtureArchiveByteLength,
            archiveSha256: archiveSha256 ?? fixtureArchiveSha256,
          )
        : null,
  );
}

String _entryJson({
  required String status,
  required String checkedAt,
  Map<String, Object?>? release,
}) =>
    jsonEncode({'status': status, 'checkedAt': checkedAt, 'release': release});

Map<String, Object?> _releaseJson() => {
  'repository': firmwareReleaseRepository,
  'releaseId': 7001,
  'releaseTag': 'de1-stable-v1.2.3',
  'releaseVersion': '1.2.3',
  'isPrerelease': false,
  'descriptorAssetId': 70011,
  'descriptorByteLength': 512,
  'descriptorSha256': fixtureImageSha256,
  'archiveAssetId': 70012,
  'archiveByteLength': fixtureArchiveByteLength,
  'archiveSha256': fixtureArchiveSha256,
};
