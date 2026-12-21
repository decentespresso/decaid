import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_release_admission_ledger.dart';
import 'package:reaprime/src/services/firmware/firmware_release_check_cadence.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

const FirmwareReleaseFamily de1 = FirmwareReleaseFamily.de1;
const FirmwareReleaseFamily bengle = FirmwareReleaseFamily.bengle;
const FirmwareReleaseChannel stable = FirmwareReleaseChannel.stable;
const FirmwareReleaseChannel nightly = FirmwareReleaseChannel.nightly;

final DateTime _start = DateTime.utc(2031, 5, 6, 7, 8, 9);

void main() {
  late Directory root;
  late File ledgerFile;
  late FirmwareReleaseAdmissionFileLedger ledger;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('firmware-release-admission');
    ledgerFile = File('${root.path}/$firmwareReleaseAdmissionLedgerFileName');
    ledger = FirmwareReleaseAdmissionFileLedger(file: ledgerFile);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  FirmwareReleaseCheckPolicy policy({
    DateTime? nextAutomaticCheckAt,
    DateTime? providerRetryAt,
  }) => FirmwareReleaseCheckPolicy(
    nextAutomaticCheckAt: nextAutomaticCheckAt,
    providerRetryAt: providerRetryAt,
  );

  Future<FirmwareReleaseCheckPolicy> recorded() async =>
      requireRecorded(await ledger.read()).policy;

  group('durable admission ledger', () {
    test('a missing ledger is the only initialization state', () async {
      expect(await ledger.read(), isA<FirmwareReleaseAdmissionMissing>());
      expect(
        await FirmwareReleaseAdmissionFileLedger(file: ledgerFile).read(),
        isA<FirmwareReleaseAdmissionMissing>(),
        reason: 'a second instance reads the same absent ledger',
      );
      expect(await ledgerFile.exists(), isFalse);
    });

    test('records one bound and deadline across instances', () async {
      final bound = _start.add(const Duration(hours: 24));
      final retryAt = _start.add(const Duration(minutes: 3));

      expect(
        await ledger.merge(
          policy(nextAutomaticCheckAt: bound, providerRetryAt: retryAt),
        ),
        isTrue,
      );

      final reopened = await FirmwareReleaseAdmissionFileLedger(
        file: ledgerFile,
      ).read();
      final stored = requireRecorded(reopened).policy;
      expect(stored.nextAutomaticCheckAt, bound);
      expect(stored.providerRetryAt, retryAt);

      final envelope =
          jsonDecode(await ledgerFile.readAsString()) as Map<String, Object?>;
      expect(envelope.keys.toSet(), {
        'schemaVersion',
        'nextAutomaticCheckAt',
        'providerRetryAt',
      });
      expect(
        envelope['schemaVersion'],
        firmwareReleaseAdmissionLedgerSchemaVersion,
      );
      expect(
        await ledgerFile.length(),
        lessThanOrEqualTo(firmwareReleaseAdmissionLedgerMaxFileBytes),
      );
    });

    test('never moves a recorded bound earlier', () async {
      final bound = _start.add(const Duration(hours: 24));
      await ledger.merge(policy(nextAutomaticCheckAt: bound));

      expect(
        await ledger.merge(policy(nextAutomaticCheckAt: _start)),
        isTrue,
        reason: 'merging an earlier bound is accepted and ignored',
      );
      expect((await recorded()).nextAutomaticCheckAt, bound);

      final later = bound.add(const Duration(hours: 1));
      await ledger.merge(policy(nextAutomaticCheckAt: later));
      expect((await recorded()).nextAutomaticCheckAt, later);
    });

    test('keeps the later provider deadline', () async {
      final first = _start.add(const Duration(minutes: 3));
      final second = _start.add(const Duration(minutes: 9));

      await ledger.merge(policy(providerRetryAt: second));
      await ledger.merge(policy(providerRetryAt: first));

      expect((await recorded()).providerRetryAt, second);
      expect(
        (await recorded()).nextAutomaticCheckAt,
        isNull,
        reason: 'a retry-only update never invents an automatic bound',
      );
    });

    test('an unrelated update preserves both fields', () async {
      final bound = _start.add(const Duration(hours: 24));
      final retryAt = _start.add(const Duration(minutes: 3));
      await ledger.merge(
        policy(nextAutomaticCheckAt: bound, providerRetryAt: retryAt),
      );

      await ledger.merge(policy(nextAutomaticCheckAt: bound));

      final stored = await recorded();
      expect(stored.nextAutomaticCheckAt, bound);
      expect(stored.providerRetryAt, retryAt);
    });
  });

  group('fail closed', () {
    Future<void> refusesEveryWrite() async {
      final before = await ledgerFile.readAsBytes();
      expect(await ledger.read(), isA<FirmwareReleaseAdmissionUnusable>());
      expect(
        await ledger.merge(policy(nextAutomaticCheckAt: _start)),
        isFalse,
        reason: 'a ledger this build cannot read is never overwritten',
      );
      expect(await ledgerFile.readAsBytes(), before);
    }

    test('malformed bytes are unusable and never overwritten', () async {
      await ledgerFile.writeAsString('{"schemaVersion": 1,');
      await refusesEveryWrite();
    });

    test('a future schema is unusable and never overwritten', () async {
      await ledgerFile.writeAsString(
        jsonEncode({
          'schemaVersion': firmwareReleaseAdmissionLedgerSchemaVersion + 1,
          'nextAutomaticCheckAt': _start.toIso8601String(),
          'providerRetryAt': null,
        }),
      );
      await refusesEveryWrite();
    });

    test('a record with nothing recorded is unusable', () async {
      await ledgerFile.writeAsString(
        jsonEncode({
          'schemaVersion': firmwareReleaseAdmissionLedgerSchemaVersion,
          'nextAutomaticCheckAt': null,
          'providerRetryAt': null,
        }),
      );
      await refusesEveryWrite();
    });

    test('a non canonical timestamp is unusable', () async {
      await ledgerFile.writeAsString(
        jsonEncode({
          'schemaVersion': firmwareReleaseAdmissionLedgerSchemaVersion,
          'nextAutomaticCheckAt': '2031-05-06T07:08:09Z',
          'providerRetryAt': null,
        }),
      );
      await refusesEveryWrite();
    });

    test('extra or missing keys are unusable', () async {
      await ledgerFile.writeAsString(
        jsonEncode({
          'schemaVersion': firmwareReleaseAdmissionLedgerSchemaVersion,
          'nextAutomaticCheckAt': _start.toUtc().toIso8601String(),
          'providerRetryAt': null,
          'note': 'operator',
        }),
      );
      await refusesEveryWrite();
    });

    test('an unsupported integer schema is unusable', () async {
      await ledgerFile.writeAsString(
        jsonEncode({
          'schemaVersion': 0,
          'nextAutomaticCheckAt': _start.toUtc().toIso8601String(),
          'providerRetryAt': null,
        }),
      );
      await refusesEveryWrite();
    });

    test('a non integer schema is unusable', () async {
      await ledgerFile.writeAsString(
        '{"schemaVersion": 1.0, '
        '"nextAutomaticCheckAt": "${_start.toUtc().toIso8601String()}", '
        '"providerRetryAt": null}',
      );
      await refusesEveryWrite();
    });

    test('a directory at the ledger path is unusable', () async {
      await Directory(ledgerFile.path).create();
      final blockedLedger = FirmwareReleaseAdmissionFileLedger(
        file: ledgerFile,
      );

      expect(
        await blockedLedger.read(),
        isA<FirmwareReleaseAdmissionUnusable>(),
      );
      expect(
        await blockedLedger.merge(policy(nextAutomaticCheckAt: _start)),
        isFalse,
      );
      expect(await Directory(ledgerFile.path).exists(), isTrue);
    });

    test('an oversized ledger is unusable', () async {
      await ledgerFile.writeAsString(
        'x' * (firmwareReleaseAdmissionLedgerMaxFileBytes + 1),
      );

      expect(await ledger.read(), isA<FirmwareReleaseAdmissionUnusable>());
      expect(await ledger.merge(policy(nextAutomaticCheckAt: _start)), isFalse);
      expect(
        await ledgerFile.length(),
        firmwareReleaseAdmissionLedgerMaxFileBytes + 1,
      );
    });

    test(
      'automation fails closed without overwriting a corrupt ledger',
      () async {
        await ledgerFile.writeAsString('not JSON');
        final before = await ledgerFile.readAsBytes();
        final streams = _Streams();
        final cadence = FirmwareReleaseCheckCadence(
          streams.check,
          () async => true,
          () => _start,
          admissionLedger: ledger,
        );

        final outcome = await cadence.checkAutomatically(
          family: de1,
          channel: stable,
        );

        expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
        expect(
          (outcome as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.ledgerUnreadable,
        );
        expect(streams.calls, isEmpty);
        expect(await ledgerFile.readAsBytes(), before);

        final restarted = FirmwareReleaseCheckCadence(
          streams.check,
          () async => true,
          () => _start.add(const Duration(days: 2)),
          admissionLedger: FirmwareReleaseAdmissionFileLedger(file: ledgerFile),
        );
        expect(
          await restarted.checkAutomatically(family: bengle, channel: nightly),
          isA<FirmwareAutomaticCheckSkipped>(),
          reason: 'a restart is not a reason to trust a corrupt ledger',
        );
        expect(streams.calls, isEmpty);
      },
    );
  });
}

FirmwareReleaseAdmissionRecorded requireRecorded(
  FirmwareReleaseAdmissionState state,
) {
  expect(state, isA<FirmwareReleaseAdmissionRecorded>());
  return state as FirmwareReleaseAdmissionRecorded;
}

final class _Streams {
  final List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> calls = [];

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    calls.add((family, channel));
    return Future.value(
      FirmwareReleaseCheck(
        family: family,
        channel: channel,
        status: FirmwareReleaseCheckStatus.nonePublished,
        checkedAt: _start,
        age: Duration.zero,
      ),
    );
  }
}
