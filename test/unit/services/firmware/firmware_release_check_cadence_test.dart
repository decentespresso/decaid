import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/firmware_release_admission_ledger.dart';
import 'package:reaprime/src/services/firmware/firmware_release_check_cadence.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'release_fixtures.dart';

const FirmwareReleaseFamily de1 = FirmwareReleaseFamily.de1;
const FirmwareReleaseFamily bengle = FirmwareReleaseFamily.bengle;
const FirmwareReleaseChannel stable = FirmwareReleaseChannel.stable;
const FirmwareReleaseChannel nightly = FirmwareReleaseChannel.nightly;

const String _candidateRepository = 'decentespresso/decent-firmware';
const String _descriptorSha256 =
    '1111111111111111111111111111111111111111111111111111111111111111';

final DateTime _start = DateTime.utc(2031, 5, 6, 7, 8, 9);

void main() {
  group('automatic preference', () {
    test('automatic off issues no request and manual stays usable', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final gate = _Gate(enabled: false);
      final cadence = _cadence(streams, gate, () => now);

      final outcome = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = outcome as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.preferenceOff);
      expect(skipped.retryAt, isNull);
      expect(gate.reads, 1);
      expect(streams.calls, isEmpty);

      final manual = await cadence.check(family: de1, channel: stable);
      expect(manual.status, FirmwareReleaseCheckStatus.available);
      expect(manual.family, de1);
      expect(manual.channel, stable);
      expect(
        manual.checkedAt,
        _start,
        reason: 'a manual check reports its own observation time',
      );

      now = now.add(const Duration(days: 2));
      final later = await cadence.check(family: de1, channel: stable);
      expect(later.status, FirmwareReleaseCheckStatus.available);
      expect(
        later.checkedAt,
        now,
        reason:
            'a manual check keeps the original observation time rather '
            'than the cadence boundary it followed',
      );
      expect(streams.streams, ['de1/stable', 'de1/stable']);
    });

    test('an unreadable preference is automatic off', () async {
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: _start),
      );
      final gate = _Gate()..unreadable = true;
      final cadence = _cadence(streams, gate, () => _start);

      final outcome = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );

      expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
      expect(
        (outcome as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.preferenceOff,
      );
      expect(streams.calls, isEmpty);

      final manual = await cadence.check(family: bengle, channel: nightly);
      expect(manual.status, FirmwareReleaseCheckStatus.available);
      expect(streams.streams, ['bengle/nightly']);
    });

    test('reads the preference on every trigger, not once', () async {
      var now = _start;
      final streams = _Streams();
      final gate = _Gate();
      final cadence = _cadence(streams, gate, () => now);

      final running = cadence.checkAutomatically(family: de1, channel: stable);
      await _settle();
      expect(streams.calls, hasLength(1));

      gate.enabled = false;
      streams.held.single.complete(_available(de1, stable, checkedAt: now));
      expect(
        await running,
        isA<FirmwareAutomaticCheckObserved>(),
        reason: 'the trigger that was already admitted keeps its own answer',
      );

      final outcome = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );

      expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
      expect(
        (outcome as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.preferenceOff,
        reason: 'off is reported ahead of not-due',
      );
      expect(gate.reads, 2);
      expect(streams.streams, ['de1/stable']);
    });
  });

  group('bounded repository cadence', () {
    test(
      'admits one repository check per interval, not one per stream',
      () async {
        var now = _start;
        final streams = _Streams(
          answer: (family, channel) async =>
              _available(family, channel, checkedAt: now),
        );
        final cadence = _cadence(streams, _Gate(), () => now);

        expect(
          await cadence.checkAutomatically(family: de1, channel: stable),
          isA<FirmwareAutomaticCheckObserved>(),
        );

        final second = await cadence.checkAutomatically(
          family: bengle,
          channel: nightly,
        );

        expect(second, isA<FirmwareAutomaticCheckSkipped>());
        final skipped = second as FirmwareAutomaticCheckSkipped;
        expect(skipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
        expect(skipped.retryAt, _start.add(const Duration(hours: 24)));
        expect(streams.streams, [
          'de1/stable',
        ], reason: 'no fallback stream and no second scan in the same window');
      },
    );

    test('a manual check of another stream keeps its own answer', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final cadence = _cadence(streams, _Gate(), () => now);

      await cadence.checkAutomatically(family: de1, channel: stable);
      final manual = await cadence.check(family: bengle, channel: nightly);

      expect(manual.family, bengle);
      expect(manual.channel, nightly);
      expect(manual.candidate!.releaseTag, 'bengle-nightly-v1.2.3');
      expect(manual.candidate!.family, bengle);
      expect(manual.candidate!.channel, nightly);
      expect(streams.streams, ['de1/stable', 'bengle/nightly']);

      now = _start.add(const Duration(hours: 24));
      expect(
        await cadence.checkAutomatically(family: bengle, channel: nightly),
        isA<FirmwareAutomaticCheckObserved>(),
        reason: 'a manual check does not consume the automatic window',
      );
    });

    test('is eligible exactly one interval later and not sooner', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final cadence = _cadence(streams, _Gate(), () => now);

      await cadence.checkAutomatically(family: de1, channel: stable);

      now = _start.add(const Duration(hours: 23, minutes: 59, seconds: 59));
      final early = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );
      expect(
        (early as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.notDue,
      );
      expect(streams.calls, hasLength(1));

      now = _start.add(const Duration(hours: 24));
      expect(
        await cadence.checkAutomatically(family: de1, channel: stable),
        isA<FirmwareAutomaticCheckObserved>(),
      );
      expect(streams.calls, hasLength(2));
    });

    test('a clock rollback cannot cause an extra call', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final cadence = _cadence(streams, _Gate(), () => now);

      await cadence.checkAutomatically(family: de1, channel: stable);

      now = _start.subtract(const Duration(hours: 3));
      final rolledBack = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );

      expect(rolledBack, isA<FirmwareAutomaticCheckSkipped>());
      expect(
        (rolledBack as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.notDue,
      );
      expect(streams.calls, hasLength(1));
    });

    test('never answers later triggers from an earlier observation', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async => FirmwareReleaseCheck(
          family: family,
          channel: channel,
          status: FirmwareReleaseCheckStatus.nonePublished,
          checkedAt: now,
          age: Duration.zero,
        ),
      );
      final cadence = _cadence(streams, _Gate(), () => now);

      final first = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );
      expect(
        (first as FirmwareAutomaticCheckObserved).check.status,
        FirmwareReleaseCheckStatus.nonePublished,
      );

      now = _start.add(const Duration(hours: 24));
      streams.answer = (family, channel) async =>
          _available(family, channel, checkedAt: now);
      final second = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(
        (second as FirmwareAutomaticCheckObserved).check.status,
        FirmwareReleaseCheckStatus.available,
      );
      expect(second.check.checkedAt, now);
      expect(streams.calls, hasLength(2));
    });
  });

  group('shared in-flight check', () {
    test(
      'a manual check joins an automatic check of the same stream',
      () async {
        var now = _start;
        final streams = _Streams();
        final cadence = _cadence(streams, _Gate(), () => now);

        final automatic = cadence.checkAutomatically(
          family: de1,
          channel: stable,
        );
        await _settle();
        final manual = cadence.check(family: de1, channel: stable);
        await _settle();

        expect(streams.calls, hasLength(1), reason: 'one provider call');

        final answer = _available(de1, stable, checkedAt: now);
        streams.held.single.complete(answer);

        expect(
          identical(
            (await automatic as FirmwareAutomaticCheckObserved).check,
            answer,
          ),
          isTrue,
        );
        expect(identical(await manual, answer), isTrue);
        expect(streams.streams, ['de1/stable']);
      },
    );

    test(
      'a second automatic trigger joins instead of scanning again',
      () async {
        var now = _start;
        final streams = _Streams();
        final cadence = _cadence(streams, _Gate(), () => now);

        final first = cadence.checkAutomatically(family: de1, channel: stable);
        await _settle();
        final second = cadence.checkAutomatically(family: de1, channel: stable);
        await _settle();

        expect(streams.calls, hasLength(1));

        final answer = _available(de1, stable, checkedAt: now);
        streams.held.single.complete(answer);

        expect(
          identical(
            (await first as FirmwareAutomaticCheckObserved).check,
            answer,
          ),
          isTrue,
        );
        expect(
          identical(
            (await second as FirmwareAutomaticCheckObserved).check,
            answer,
          ),
          isTrue,
        );
      },
    );

    test('refuses a parallel automatic scan of another stream', () async {
      var now = _start;
      final streams = _Streams();
      final cadence = _cadence(streams, _Gate(), () => now);

      final running = cadence.checkAutomatically(family: de1, channel: stable);
      await _settle();
      final other = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );

      expect(other, isA<FirmwareAutomaticCheckSkipped>());
      expect(
        (other as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.notDue,
      );
      expect(
        other.retryAt,
        _start.add(const Duration(hours: 24)),
        reason: 'the interval is still active, so its end is a future bound',
      );
      expect(streams.streams, ['de1/stable']);

      streams.held.single.complete(_available(de1, stable, checkedAt: now));
      expect(await running, isA<FirmwareAutomaticCheckObserved>());
      expect(streams.calls, hasLength(1));
    });

    test(
      'a parallel refusal after the interval names no retry bound',
      () async {
        var now = _start;
        final streams = _Streams();
        final cadence = _cadence(streams, _Gate(), () => now);

        final running = cadence.checkAutomatically(
          family: de1,
          channel: stable,
        );
        await _settle();
        expect(streams.calls, hasLength(1));

        now = _start.add(const Duration(hours: 24));
        final atBoundary = await cadence.checkAutomatically(
          family: bengle,
          channel: nightly,
        );
        final atBoundarySkipped = atBoundary as FirmwareAutomaticCheckSkipped;
        expect(atBoundarySkipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
        expect(
          atBoundarySkipped.retryAt,
          isNull,
          reason: 'a bound equal to now is not a future minimum',
        );

        now = _start.add(const Duration(hours: 30));
        final pastBoundary = await cadence.checkAutomatically(
          family: bengle,
          channel: nightly,
        );
        final pastBoundarySkipped =
            pastBoundary as FirmwareAutomaticCheckSkipped;
        expect(
          pastBoundarySkipped.refusal,
          FirmwareAutomaticCheckRefusal.notDue,
        );
        expect(
          pastBoundarySkipped.retryAt,
          isNull,
          reason:
              'the pending check alone gates eligibility, so it is unbounded',
        );
        expect(
          streams.calls,
          hasLength(1),
          reason: 'a refusal never admits a parallel automatic call',
        );

        streams.held.single.complete(_available(de1, stable, checkedAt: now));
        expect(await running, isA<FirmwareAutomaticCheckObserved>());
        expect(streams.calls, hasLength(1));
      },
    );
  });

  group('provider cooldown and failed checks', () {
    test(
      'a rate limit defers every stream without bypassing the provider',
      () async {
        var now = _start;
        final requested = <http.Request>[];
        final provider = FirmwareReleaseProvider(
          client: MockClient((request) async {
            requested.add(request);
            return http.Response(
              '{"message": "API rate limit exceeded"}',
              403,
              headers: {'retry-after': '180'},
            );
          }),
        );
        final cadence = FirmwareReleaseCheckCadence(
          provider.check,
          () async => true,
          () => now,
          automaticInterval: const Duration(minutes: 1),
        );
        final retryAt = _start.add(const Duration(seconds: 180));

        final first = await withClock(
          Clock(() => now),
          () => cadence.checkAutomatically(family: de1, channel: stable),
        );
        final observed = (first as FirmwareAutomaticCheckObserved).check;
        expect(observed.status, FirmwareReleaseCheckStatus.unavailable);
        expect(observed.issue, FirmwareReleaseCheckIssue.rateLimited);
        expect(observed.retryAt, retryAt);
        expect(observed.checkedAt, isNull);
        expect(requested, hasLength(1));

        now = _start.add(const Duration(minutes: 1));
        final deferred = await withClock(
          Clock(() => now),
          () => cadence.checkAutomatically(family: bengle, channel: nightly),
        );
        expect(deferred, isA<FirmwareAutomaticCheckSkipped>());
        expect(
          (deferred as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.cooldown,
          reason: 'the cooldown outlasts the minimum interval',
        );
        expect(deferred.retryAt, retryAt);
        expect(requested, hasLength(1));

        final manual = await withClock(
          Clock(() => now),
          () => cadence.check(family: de1, channel: stable),
        );
        expect(manual.status, FirmwareReleaseCheckStatus.unavailable);
        expect(manual.issue, FirmwareReleaseCheckIssue.rateLimited);
        expect(
          requested,
          hasLength(1),
          reason:
              'manual is not eligibility-bound but the provider cooldown '
              'still answers it without a request',
        );

        now = retryAt;
        final admitted = await withClock(
          Clock(() => now),
          () => cadence.checkAutomatically(family: bengle, channel: nightly),
        );
        expect(admitted, isA<FirmwareAutomaticCheckObserved>());
        expect(requested, hasLength(2));
        expect(requested.every((request) => request.method == 'GET'), isTrue);
        expect(
          requested.every(
            (request) =>
                request.url.host == 'api.github.com' &&
                request.url.path == '/repos/$_candidateRepository/releases',
          ),
          isTrue,
          reason: 'a metadata check reads only the release listing',
        );
      },
    );

    test('a failed check is reported verbatim and stays bounded', () async {
      var now = _start;
      final staleCheckedAt = _start.subtract(const Duration(hours: 2));
      final streams = _Streams(
        answer: (family, channel) async => FirmwareReleaseCheck(
          family: family,
          channel: channel,
          status: FirmwareReleaseCheckStatus.incomplete,
          issue: FirmwareReleaseCheckIssue.pageMalformed,
          detail: 'release page 1 is not JSON',
          lastKnown: FirmwareReleaseLastKnown(
            status: FirmwareReleaseCheckStatus.available,
            identity: _candidate(family, channel).identity,
            checkedAt: staleCheckedAt,
            age: const Duration(hours: 2),
          ),
        ),
      );
      final cadence = _cadence(streams, _Gate(), () => now);

      final outcome = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(outcome, isA<FirmwareAutomaticCheckObserved>());
      final check = (outcome as FirmwareAutomaticCheckObserved).check;
      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.pageMalformed);
      expect(check.checkedAt, isNull);
      expect(check.candidate, isNull);
      expect(check.lastKnown!.checkedAt, staleCheckedAt);
      expect(check.lastKnown!.age, const Duration(hours: 2));

      final again = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );
      expect(
        (again as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.notDue,
        reason:
            'one attempt per interval, so a failure never retries in a loop',
      );
      expect(streams.calls, hasLength(1));
    });
  });

  group('durable automatic admission', () {
    test(
      'a restart before the recorded bound refuses another stream',
      () async {
        var now = _start;
        final streams = _Streams(
          answer: (family, channel) async =>
              _available(family, channel, checkedAt: now),
        );
        final ledger = _AdmissionLedger();
        final before = _cadence(streams, _Gate(), () => now, ledger: ledger);

        expect(
          await before.checkAutomatically(family: de1, channel: stable),
          isA<FirmwareAutomaticCheckObserved>(),
        );
        expect(streams.calls, hasLength(1));
        final bound = _start.add(const Duration(hours: 24));
        expect(
          (await ledger.recorded()).policy.nextAutomaticCheckAt,
          bound,
          reason: 'the reservation is durable before the provider call',
        );

        now = bound.subtract(const Duration(seconds: 1));
        final restarted = _cadence(streams, _Gate(), () => now, ledger: ledger);
        final outcome = await restarted.checkAutomatically(
          family: bengle,
          channel: nightly,
        );

        expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
        final skipped = outcome as FirmwareAutomaticCheckSkipped;
        expect(skipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
        expect(skipped.retryAt, bound);
        expect(
          streams.calls,
          hasLength(1),
          reason: 'a restart is not a reason to scan again',
        );

        now = bound;
        expect(
          await restarted.checkAutomatically(family: bengle, channel: nightly),
          isA<FirmwareAutomaticCheckObserved>(),
        );
        expect(streams.calls, hasLength(2), reason: 'exactly one at the bound');
        expect(
          (await ledger.recorded()).policy.nextAutomaticCheckAt,
          bound.add(const Duration(hours: 24)),
        );
      },
    );

    test('the reservation is written before the provider is called', () async {
      final now = _start;
      final streams = _Streams();
      final ledger = _AdmissionLedger();
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final running = cadence.checkAutomatically(family: de1, channel: stable);
      await _pump(() => streams.held.isNotEmpty);

      expect(ledger.writes, hasLength(1));
      expect(streams.held, hasLength(1));

      streams.held.single.complete(_available(de1, stable, checkedAt: now));
      expect(await running, isA<FirmwareAutomaticCheckObserved>());
      expect(ledger.writes, hasLength(1));
    });

    test('a rejected reservation starts no check', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final ledger = _AdmissionLedger()..writeAccepted = false;
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final outcome = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = outcome as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.admissionRefused);
      expect(skipped.retryAt, isNull);
      expect(streams.calls, isEmpty);
      expect(ledger.writes, hasLength(1));
      expect(
        await ledger.read(),
        isA<FirmwareReleaseAdmissionMissing>(),
        reason: 'a rejected reservation records nothing',
      );

      ledger.writeAccepted = true;
      now = _start.add(const Duration(minutes: 1));
      expect(
        await cadence.checkAutomatically(family: bengle, channel: nightly),
        isA<FirmwareAutomaticCheckObserved>(),
        reason: 'a rejected reservation consumed no window',
      );
      expect(streams.calls, hasLength(1));
    });

    test('unreadable durable state is not initialization', () async {
      final now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final ledger = _AdmissionLedger()
        ..state = const FirmwareReleaseAdmissionUnusable();
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final outcome = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = outcome as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.ledgerUnreadable);
      expect(skipped.retryAt, isNull);
      expect(streams.calls, isEmpty);
      expect(ledger.writes, isEmpty, reason: 'nothing overwrites a lost state');

      final manual = await cadence.check(family: de1, channel: stable);
      expect(manual.status, FirmwareReleaseCheckStatus.available);
      expect(streams.calls, hasLength(1));

      expect(
        await cadence.checkAutomatically(family: de1, channel: stable),
        isA<FirmwareAutomaticCheckSkipped>(),
        reason: 'a manual check does not make the state trustworthy',
      );
      expect(streams.calls, hasLength(1));
    });

    test('a throwing ledger fails closed for automatic only', () async {
      final now = _start;
      final streams = _Streams(
        answer: (family, channel) async =>
            _available(family, channel, checkedAt: now),
      );
      final ledger = _AdmissionLedger()..readThrows = true;
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final outcome = await cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );

      expect(
        (outcome as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.ledgerUnreadable,
      );
      expect(streams.calls, isEmpty);

      final manual = await cadence.check(family: bengle, channel: nightly);
      expect(manual.status, FirmwareReleaseCheckStatus.available);
      expect(manual.family, bengle);
      expect(streams.calls, hasLength(1));
    });

    test('a failed automatic check keeps its durable window', () async {
      var now = _start;
      final streams = _Streams(
        answer: (family, channel) async => FirmwareReleaseCheck(
          family: family,
          channel: channel,
          status: FirmwareReleaseCheckStatus.incomplete,
          issue: FirmwareReleaseCheckIssue.pageMalformed,
          detail: 'release page 1 is not JSON',
        ),
      );
      final ledger = _AdmissionLedger();
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final first = await cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );
      expect(
        (first as FirmwareAutomaticCheckObserved).check.status,
        FirmwareReleaseCheckStatus.incomplete,
      );

      now = _start.add(const Duration(minutes: 5));
      final restarted = _cadence(streams, _Gate(), () => now, ledger: ledger);
      final second = await restarted.checkAutomatically(
        family: de1,
        channel: stable,
      );

      expect(second, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = second as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
      expect(skipped.retryAt, _start.add(const Duration(hours: 24)));
      expect(
        streams.calls,
        hasLength(1),
        reason: 'a failure never resets the admission',
      );
    });

    test('a recorded provider deadline survives restart unshortened', () async {
      var now = _start;
      final providerRetryAt = _start.add(const Duration(seconds: 180));
      final streams = _Streams(
        answer: (family, channel) async =>
            _rateLimited(family, channel, retryAt: providerRetryAt),
      );
      final ledger = _AdmissionLedger();
      final cadence = _cadence(
        streams,
        _Gate(),
        () => now,
        ledger: ledger,
        interval: const Duration(minutes: 1),
      );

      expect(
        await cadence.checkAutomatically(family: de1, channel: stable),
        isA<FirmwareAutomaticCheckObserved>(),
      );
      final stored = (await ledger.recorded()).policy;
      expect(stored.providerRetryAt, providerRetryAt);
      expect(
        stored.nextAutomaticCheckAt,
        _start.add(const Duration(minutes: 1)),
      );

      now = _start.add(const Duration(seconds: 30));
      final restarted = _cadence(
        streams,
        _Gate(),
        () => now,
        ledger: ledger,
        interval: const Duration(minutes: 1),
      );
      final deferred = await restarted.checkAutomatically(
        family: bengle,
        channel: nightly,
      );
      expect(deferred, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = deferred as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.cooldown);
      expect(skipped.retryAt, providerRetryAt);
      expect(streams.calls, hasLength(1));

      final earlier = _start.add(const Duration(seconds: 60));
      streams.answer = (family, channel) async =>
          _rateLimited(family, channel, retryAt: earlier);
      final manual = await restarted.check(family: de1, channel: stable);
      expect(
        manual.retryAt,
        earlier,
        reason: 'a manual result reports the provider answer verbatim',
      );
      expect((await ledger.recorded()).policy.providerRetryAt, providerRetryAt);

      now = _start.add(const Duration(seconds: 90));
      final third = _cadence(
        streams,
        _Gate(),
        () => now,
        ledger: ledger,
        interval: const Duration(minutes: 1),
      );
      final stillDeferred = await third.checkAutomatically(
        family: de1,
        channel: stable,
      );
      expect(stillDeferred, isA<FirmwareAutomaticCheckSkipped>());
      expect(
        (stillDeferred as FirmwareAutomaticCheckSkipped).refusal,
        FirmwareAutomaticCheckRefusal.cooldown,
      );
      expect(stillDeferred.retryAt, providerRetryAt);
      expect(streams.calls, hasLength(2));
    });

    test('manual checks stay truthful and consume no window', () async {
      var now = _start;
      final providerRetryAt = _start.add(const Duration(seconds: 45));
      final answer = _rateLimited(de1, stable, retryAt: providerRetryAt);
      final streams = _Streams(answer: (_, _) async => answer);
      final ledger = _AdmissionLedger()..mergeThrows = true;
      final cadence = _cadence(
        streams,
        _Gate(),
        () => now,
        ledger: ledger,
        interval: const Duration(minutes: 1),
      );

      final manual = await cadence.check(family: de1, channel: stable);

      expect(identical(manual, answer), isTrue);
      expect(manual.retryAt, providerRetryAt);
      expect(
        await ledger.read(),
        isA<FirmwareReleaseAdmissionMissing>(),
        reason: 'a throwing write persists nothing and consumes no quota',
      );
      expect(streams.calls, hasLength(1));

      ledger.mergeThrows = false;
      now = _start.add(const Duration(seconds: 50));
      final restarted = _cadence(
        streams,
        _Gate(),
        () => now,
        ledger: ledger,
        interval: const Duration(minutes: 1),
      );
      expect(
        await restarted.checkAutomatically(family: bengle, channel: nightly),
        isA<FirmwareAutomaticCheckObserved>(),
        reason: 'the manual check consumed no automatic window',
      );
      expect(streams.calls, hasLength(2));
      expect(
        (await ledger.recorded()).policy.nextAutomaticCheckAt,
        now.add(const Duration(minutes: 1)),
      );
    });

    test(
      'a rolled back clock cannot admit before the recorded bound',
      () async {
        var now = _start;
        final streams = _Streams(
          answer: (family, channel) async =>
              _available(family, channel, checkedAt: now),
        );
        final ledger = _AdmissionLedger();
        await _cadence(
          streams,
          _Gate(),
          () => now,
          ledger: ledger,
        ).checkAutomatically(family: de1, channel: stable);
        final bound = _start.add(const Duration(hours: 24));

        now = _start.subtract(const Duration(hours: 3));
        final restarted = _cadence(streams, _Gate(), () => now, ledger: ledger);
        final outcome = await restarted.checkAutomatically(
          family: de1,
          channel: stable,
        );

        expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
        final skipped = outcome as FirmwareAutomaticCheckSkipped;
        expect(skipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
        expect(skipped.retryAt, bound);
        expect(streams.calls, hasLength(1));
        expect(
          ledger.writes,
          hasLength(1),
          reason: 'a refusal never rewrites or expires the recorded bound',
        );
        expect((await ledger.recorded()).policy.nextAutomaticCheckAt, bound);
      },
    );

    test('a parallel trigger during the ledger read starts no check', () async {
      final now = _start;
      final streams = _Streams();
      final ledger = _AdmissionLedger()..holdRead = Completer<void>();
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final first = cadence.checkAutomatically(family: de1, channel: stable);
      await _pump(() => ledger.reads == 1);
      final second = cadence.checkAutomatically(
        family: bengle,
        channel: nightly,
      );
      await _settle();
      await _settle();

      expect(
        ledger.reads,
        1,
        reason: 'the claim is held before the ledger is awaited',
      );
      expect(streams.calls, isEmpty);

      ledger.holdRead!.complete();
      final secondOutcome = await second;
      expect(secondOutcome, isA<FirmwareAutomaticCheckSkipped>());
      final skipped = secondOutcome as FirmwareAutomaticCheckSkipped;
      expect(skipped.refusal, FirmwareAutomaticCheckRefusal.notDue);
      expect(skipped.retryAt, isNull, reason: 'no bound is recorded yet');

      await _pump(() => streams.held.isNotEmpty);
      streams.held.single.complete(_available(de1, stable, checkedAt: now));
      expect(await first, isA<FirmwareAutomaticCheckObserved>());
      expect(streams.calls, hasLength(1));
    });

    test(
      'a preference turned off during the reservation starts no check',
      () async {
        var now = _start;
        final streams = _Streams(
          answer: (family, channel) async =>
              _available(family, channel, checkedAt: now),
        );
        final gate = _Gate();
        final ledger = _AdmissionLedger()..holdMerge = Completer<void>();
        final cadence = _cadence(streams, gate, () => now, ledger: ledger);

        final running = cadence.checkAutomatically(
          family: de1,
          channel: stable,
        );
        await _pump(() => ledger.writes.isNotEmpty);

        gate.enabled = false;
        ledger.holdMerge!.complete();
        final outcome = await running;

        expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
        final skipped = outcome as FirmwareAutomaticCheckSkipped;
        expect(skipped.refusal, FirmwareAutomaticCheckRefusal.preferenceOff);
        expect(skipped.retryAt, isNull);
        expect(
          gate.reads,
          2,
          reason: 'the preference is read again before the call it gates',
        );
        expect(streams.calls, isEmpty);

        final bound = _start.add(const Duration(hours: 24));
        expect(
          (await ledger.recorded()).policy.nextAutomaticCheckAt,
          bound,
          reason: 'an accepted reservation is kept, not undone',
        );

        now = _start.add(const Duration(hours: 1));
        final restarted = _cadence(streams, _Gate(), () => now, ledger: ledger);
        final restartOutcome = await restarted.checkAutomatically(
          family: bengle,
          channel: nightly,
        );
        expect(
          (restartOutcome as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.notDue,
        );
        expect(restartOutcome.retryAt, bound);
        expect(streams.calls, isEmpty);
      },
    );

    test(
      'a manual rate limit during the reservation starts no check',
      () async {
        var now = _start;
        final providerRetryAt = _start.add(const Duration(seconds: 180));
        final streams = _Streams(
          answer: (family, channel) async =>
              _available(family, channel, checkedAt: now),
        );
        final ledger = _AdmissionLedger()..holdMerge = Completer<void>();
        final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

        final running = cadence.checkAutomatically(
          family: de1,
          channel: stable,
        );
        await _pump(() => ledger.writes.isNotEmpty);

        streams.answer = (family, channel) async =>
            _rateLimited(family, channel, retryAt: providerRetryAt);
        final manual = cadence.check(family: bengle, channel: nightly);
        await _pump(() => ledger.writes.length == 2);

        ledger.holdMerge!.complete();
        final outcome = await running;

        expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
        final skipped = outcome as FirmwareAutomaticCheckSkipped;
        expect(skipped.refusal, FirmwareAutomaticCheckRefusal.cooldown);
        expect(skipped.retryAt, providerRetryAt);
        expect(streams.streams, [
          'bengle/nightly',
        ], reason: 'the cooldown the manual check learned defers the new call');
        expect(
          (await manual).retryAt,
          providerRetryAt,
          reason: 'the manual result stays verbatim',
        );

        final bound = _start.add(const Duration(hours: 24));
        final stored = (await ledger.recorded()).policy;
        expect(stored.nextAutomaticCheckAt, bound);
        expect(stored.providerRetryAt, providerRetryAt);

        now = providerRetryAt;
        final restarted = _cadence(streams, _Gate(), () => now, ledger: ledger);
        final restartOutcome = await restarted.checkAutomatically(
          family: de1,
          channel: stable,
        );
        expect(
          (restartOutcome as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.notDue,
        );
        expect(restartOutcome.retryAt, bound);
        expect(streams.streams, [
          'bengle/nightly',
        ], reason: 'the kept reservation still prevents another scan');
      },
    );

    test('a same-stream trigger joins the running check', () async {
      final now = _start;
      final streams = _Streams();
      final ledger = _AdmissionLedger();
      final cadence = _cadence(streams, _Gate(), () => now, ledger: ledger);

      final manual = cadence.check(family: de1, channel: stable);
      await _pump(() => streams.held.isNotEmpty);
      final automatic = cadence.checkAutomatically(
        family: de1,
        channel: stable,
      );

      final answer = _available(de1, stable, checkedAt: now);
      streams.held.single.complete(answer);

      expect(identical(await manual, answer), isTrue);
      expect(
        identical(
          (await automatic as FirmwareAutomaticCheckObserved).check,
          answer,
        ),
        isTrue,
      );
      expect(streams.calls, hasLength(1));
      expect(ledger.reads, 0, reason: 'a coalesced trigger reads no ledger');
      expect(ledger.writes, isEmpty);
    });
  });
}

final class _Gate {
  _Gate({this.enabled = true});

  bool enabled;
  bool unreadable = false;
  int reads = 0;

  Future<bool> read() async {
    reads++;
    if (unreadable) throw StateError('preferences unavailable');
    return enabled;
  }
}

final class _Streams {
  _Streams({this.answer});

  final List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> calls = [];
  final List<Completer<FirmwareReleaseCheck>> held = [];
  Future<FirmwareReleaseCheck> Function(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  )?
  answer;

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    calls.add((family, channel));
    final answer = this.answer;
    if (answer != null) return answer(family, channel);
    final completer = Completer<FirmwareReleaseCheck>();
    held.add(completer);
    return completer.future;
  }

  List<String> get streams => [
    for (final (family, channel) in calls)
      '${family.wireName}/${channel.wireName}',
  ];
}

FirmwareReleaseCheckCadence _cadence(
  _Streams streams,
  _Gate gate,
  DateTime Function() now, {
  FirmwareReleaseAdmissionLedger? ledger,
  Duration? interval,
}) => FirmwareReleaseCheckCadence(
  streams.check,
  gate.read,
  now,
  automaticInterval: interval ?? firmwareAutomaticCheckInterval,
  admissionLedger: ledger,
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

Future<void> _pump(bool Function() done) async {
  for (var attempt = 0; attempt < 64; attempt++) {
    if (done()) return;
    await _settle();
  }
  fail('the expected state was not reached');
}

final class _AdmissionLedger implements FirmwareReleaseAdmissionLedger {
  FirmwareReleaseAdmissionState state = const FirmwareReleaseAdmissionMissing();
  bool readThrows = false;
  bool mergeThrows = false;
  bool writeAccepted = true;
  Completer<void>? holdRead;
  Completer<void>? holdMerge;
  int reads = 0;
  final List<FirmwareReleaseCheckPolicy> writes = [];

  @override
  Future<FirmwareReleaseAdmissionState> read() async {
    reads++;
    final hold = holdRead;
    if (hold != null) await hold.future;
    if (readThrows) throw StateError('admission ledger unavailable');
    return state;
  }

  @override
  Future<bool> merge(FirmwareReleaseCheckPolicy update) async {
    writes.add(update);
    final hold = holdMerge;
    if (hold != null) await hold.future;
    if (mergeThrows) throw StateError('admission ledger unavailable');
    if (!writeAccepted) return false;
    final existing = switch (state) {
      FirmwareReleaseAdmissionRecorded(:final policy) => policy,
      FirmwareReleaseAdmissionMissing() => FirmwareReleaseCheckPolicy.none,
      FirmwareReleaseAdmissionUnusable() => null,
    };
    if (existing == null) return false;
    state = FirmwareReleaseAdmissionRecorded(existing.mergedWith(update));
    return true;
  }

  Future<FirmwareReleaseAdmissionRecorded> recorded() async {
    final current = state;
    if (current is FirmwareReleaseAdmissionRecorded) return current;
    throw StateError('no recorded policy');
  }
}

FirmwareReleaseCheck _rateLimited(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel, {
  required DateTime retryAt,
}) => FirmwareReleaseCheck(
  family: family,
  channel: channel,
  status: FirmwareReleaseCheckStatus.unavailable,
  issue: FirmwareReleaseCheckIssue.rateLimited,
  detail: 'GitHub rate limit active until ${retryAt.toIso8601String()}',
  retryAt: retryAt,
);

FirmwareReleaseCheck _available(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel, {
  required DateTime checkedAt,
}) => FirmwareReleaseCheck(
  family: family,
  channel: channel,
  status: FirmwareReleaseCheckStatus.available,
  candidate: _candidate(family, channel),
  checkedAt: checkedAt,
  age: Duration.zero,
);

FirmwareReleaseCandidate _candidate(
  FirmwareReleaseFamily family,
  FirmwareReleaseChannel channel,
) {
  final descriptor = FirmwareReleaseDescriptor.fromJson(
    validDescriptorJson(family: family.wireName, channel: channel.wireName),
    imageFormatProfiles: provisionalImageFormatProfiles,
  );
  final tag = descriptor.releaseTag;
  return FirmwareReleaseCandidate(
    repository: _candidateRepository,
    releaseId: 4242,
    releaseTag: tag,
    releaseVersion: descriptor.releaseVersion,
    isPrerelease: channel == nightly,
    descriptorAssetId: 11,
    descriptorUrl: Uri.parse(
      'https://github.com/$_candidateRepository/releases/download/'
      '$tag/$tag.json',
    ),
    descriptorByteLength: 640,
    descriptorSha256: _descriptorSha256,
    archiveAssetId: 12,
    archiveUrl: Uri.parse(
      'https://github.com/$_candidateRepository/releases/download/'
      '$tag/firmware-$tag.zip',
    ),
    archiveByteLength: fixtureArchiveByteLength,
    archiveSha256: fixtureArchiveSha256,
    descriptor: descriptor,
  );
}
