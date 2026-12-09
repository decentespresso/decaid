import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/firmware/firmware_release_admission_ledger.dart';
import 'package:reaprime/src/services/firmware/firmware_release_check_cadence.dart';
import 'package:reaprime/src/services/firmware/firmware_release_discovery_service.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import 'published_de1_fixture.dart';

const FirmwareReleaseFamily de1 = FirmwareReleaseFamily.de1;
const FirmwareReleaseChannel stable = FirmwareReleaseChannel.stable;
const String downloadBase =
    'https://github.com/decentespresso/decent-firmware/releases/download';

final DateTime _start = DateTime.utc(2031, 7, 8, 9, 10, 11);

final List<int> _descriptorBytes = utf8.encode(
  publishedDe1Stable1358DescriptorJson,
);

void main() {
  group('startup and resume', () {
    test('a startup trigger checks the published DE1 stable stream', () async {
      await _withHarness((harness) async {
        final outcome = await harness.service.checkAutomatically();

        expect(outcome, isA<FirmwareAutomaticCheckObserved>());
        final check = (outcome as FirmwareAutomaticCheckObserved).check;
        expect(check.family, de1);
        expect(check.channel, stable);
        expect(
          check.status,
          FirmwareReleaseCheckStatus.available,
          reason: '${check.issue} ${check.detail}',
        );
        expect(check.candidate!.releaseTag, publishedDe1Stable1358Tag);
        expect(
          check.candidate!.descriptor.manifest.artifact.build,
          publishedDe1Stable1358Build,
        );
        expect(harness.github.pageRequests, 1);
        expect(harness.github.descriptorRequests, 1);
        expect(
          harness.github.archiveRequests,
          0,
          reason: 'a metadata check fetches no archive bytes',
        );
      });
    });

    test('automatic triggers never leave the DE1 stable stream', () async {
      await _withHarness(
        (harness) async {
          final outcome = await harness.service.checkAutomatically();

          expect(
            (outcome as FirmwareAutomaticCheckObserved).check.channel,
            stable,
          );
          expect(harness.github.descriptorTags, [
            publishedDe1Stable1358Tag,
          ], reason: 'no other stream is prepared for evaluation');
        },
        extraReleases: const [
          'bengle-nightly-v1.0.0-1',
          'de1-nightly-v9.0.0-1',
        ],
      );
    });

    test('a resume trigger inside the window issues no request', () async {
      await _withHarness((harness) async {
        expect(
          await harness.service.checkAutomatically(),
          isA<FirmwareAutomaticCheckObserved>(),
        );
        final resumed = await harness.service.checkAutomatically();

        expect(resumed, isA<FirmwareAutomaticCheckSkipped>());
        expect(
          (resumed as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.notDue,
        );
        expect(harness.github.pageRequests, 1);
      });
    });

    test('two overlapping triggers issue one check', () async {
      await _withHarness((harness) async {
        harness.github.holdDescriptor = Completer<void>();
        final first = harness.service.checkAutomatically();
        await harness.github.descriptorEntered.future;

        final second = harness.service.checkAutomatically();
        await pumpEventQueue();
        expect(
          harness.github.pageRequests,
          1,
          reason: 'the second trigger is claimed or coalesced',
        );

        harness.github.holdDescriptor!.complete();
        final outcomes = await Future.wait([first, second]);

        expect(outcomes.first, isA<FirmwareAutomaticCheckObserved>());
        expect(
          harness.github.pageRequests,
          1,
          reason: 'both triggers are answered by the one started scan',
        );
        expect(harness.github.descriptorRequests, 1);
        expect(harness.github.archiveRequests, 0);
      });
    });
  });

  group('opt-out', () {
    test('automatic off issues no request and keeps manual usable', () async {
      await _withHarness((harness) async {
        final automatic = await harness.service.checkAutomatically();

        expect(
          (automatic as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.preferenceOff,
        );
        expect(harness.github.pageRequests, 0);
        expect(harness.gate.reads, 1);

        final manual = await harness.service.check(
          family: de1,
          channel: stable,
        );

        expect(manual.status, FirmwareReleaseCheckStatus.available);
        expect(harness.github.pageRequests, 1);
      }, automatic: false);
    });

    test('turning automatic off after a check stops later triggers', () async {
      await _withHarness((harness) async {
        expect(
          await harness.service.checkAutomatically(),
          isA<FirmwareAutomaticCheckObserved>(),
        );

        harness.gate.enabled = false;
        harness.clock.now = _start.add(const Duration(days: 2));
        final refused = await harness.service.checkAutomatically();

        expect(
          (refused as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.preferenceOff,
        );
        expect(harness.github.pageRequests, 1);
      });
    });
  });

  group('manual checks', () {
    test(
      'a manual check observes the published release without a machine',
      () async {
        await _withHarness((harness) async {
          final manual = await harness.service.check(
            family: de1,
            channel: stable,
          );

          expect(manual.status, FirmwareReleaseCheckStatus.available);
          expect(manual.checkedAt, _start);
          expect(manual.candidate!.repository, firmwareReleaseRepository);
          expect(manual.candidate!.identity.descriptorSha256, hasLength(64));
          expect(harness.github.descriptorRequests, 1);
          expect(harness.github.archiveRequests, 0);
        });
      },
    );

    test('a manual check consumes no automatic window', () async {
      await _withHarness((harness) async {
        expect(
          (await harness.service.check(family: de1, channel: stable)).status,
          FirmwareReleaseCheckStatus.available,
        );
        expect(harness.github.pageRequests, 1);

        final automatic = await harness.service.checkAutomatically();

        expect(automatic, isA<FirmwareAutomaticCheckObserved>());
        expect(
          harness.github.pageRequests,
          2,
          reason: 'the manual check reserved nothing',
        );
      });
    });

    test(
      'a trigger joins an in-flight manual check of the same stream',
      () async {
        await _withHarness((harness) async {
          harness.github.holdDescriptor = Completer<void>();
          final manual = harness.service.check(family: de1, channel: stable);
          await harness.github.descriptorEntered.future;

          final automatic = harness.service.checkAutomatically();
          harness.github.holdDescriptor!.complete();

          final observed = await manual;
          final joined = await automatic;

          expect(joined, isA<FirmwareAutomaticCheckObserved>());
          expect(
            identical(
              (joined as FirmwareAutomaticCheckObserved).check,
              observed,
            ),
            isTrue,
            reason: 'one scan answers both callers',
          );
          expect(harness.github.pageRequests, 1);
          expect(harness.github.descriptorRequests, 1);
          expect(harness.github.archiveRequests, 0);
        });
      },
    );
  });

  group('restart', () {
    test('a restart keeps the durable bound and the evidence', () async {
      final root = await Directory.systemTemp.createTemp('firmware-discovery-');
      var now = _start;
      final gate = _Gate();
      final github = _FirmwareGitHub();
      try {
        await withClock(Clock(() => now), () async {
          final first = _service(github, root, gate, () => now);
          expect(
            await first.checkAutomatically(),
            isA<FirmwareAutomaticCheckObserved>(),
          );
          await first.dispose();
          expect(github.pageRequests, 1);

          now = _start.add(const Duration(hours: 1));
          github.pageStatus = 500;
          final second = _service(github, root, gate, () => now);

          final restarted = await second.checkAutomatically();
          expect(
            (restarted as FirmwareAutomaticCheckSkipped).refusal,
            FirmwareAutomaticCheckRefusal.notDue,
          );
          expect(
            github.pageRequests,
            1,
            reason: 'the persisted 24-hour bound survives the restart',
          );

          final manual = await second.check(family: de1, channel: stable);
          expect(manual.status, FirmwareReleaseCheckStatus.unavailable);
          expect(manual.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
          expect(
            manual.lastKnown?.identity?.releaseTag,
            publishedDe1Stable1358Tag,
            reason: 'the durable evidence store is wired to the one provider',
          );
          expect(manual.lastKnown!.age, const Duration(hours: 1));
          expect(
            github.pageRequests,
            2,
            reason: 'the manual check itself is never gated',
          );
          await second.dispose();

          now = _start.add(const Duration(hours: 24, seconds: 1));
          github.pageStatus = null;
          final third = _service(github, root, gate, () => now);
          expect(
            await third.checkAutomatically(),
            isA<FirmwareAutomaticCheckObserved>(),
          );
          expect(github.pageRequests, 3);
          await third.dispose();
        });
      } finally {
        await root.delete(recursive: true);
      }
    });
  });

  group('failure', () {
    test('a source failure is reported, not thrown', () async {
      await _withHarness((harness) async {
        harness.github.pageStatus = 500;

        final outcome = await harness.service.checkAutomatically();

        expect(outcome, isA<FirmwareAutomaticCheckObserved>());
        final check = (outcome as FirmwareAutomaticCheckObserved).check;
        expect(check.status, FirmwareReleaseCheckStatus.unavailable);
        expect(check.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
        expect(check.candidate, isNull);
      });
    });

    test('a failing trigger never reaches the caller', () async {
      await _withHarness((harness) async {
        harness.github.pageStatus = 404;

        harness.service.triggerAutomaticCheck();
        await _pump(() => harness.github.pageRequests == 1);

        expect(harness.github.pageRequests, 1);
      });
    });

    test('an unwritable state directory keeps manual checks usable', () async {
      final root = await Directory.systemTemp.createTemp('firmware-discovery-');
      final blocker = File(p.join(root.path, 'blocked'));
      await blocker.writeAsString('not a directory');
      final github = _FirmwareGitHub();
      final now = _start;
      final service = FirmwareReleaseDiscoveryService(
        client: github.newClient(),
        stateDirectory: Directory(p.join(blocker.path, 'state')),
        automaticChecksEnabled: _Gate().read,
        now: () => now,
      );
      try {
        await withClock(Clock(() => now), () async {
          final automatic = await service.checkAutomatically();

          expect(automatic, isA<FirmwareAutomaticCheckSkipped>());
          expect(
            const {
              FirmwareAutomaticCheckRefusal.admissionRefused,
              FirmwareAutomaticCheckRefusal.ledgerUnreadable,
            },
            contains((automatic as FirmwareAutomaticCheckSkipped).refusal),
            reason: 'an unusable ledger defers automatic checks',
          );
          expect(github.pageRequests, 0);

          final manual = await service.check(family: de1, channel: stable);

          expect(manual.status, FirmwareReleaseCheckStatus.available);
          expect(github.pageRequests, 1);
        });
      } finally {
        await service.dispose();
        await root.delete(recursive: true);
      }
    });
  });

  group('shutdown', () {
    test('disposal closes the client and stops every entry point', () async {
      await _withHarness((harness) async {
        final first = harness.service.dispose();
        await first;

        expect(harness.client.closes, 1);
        expect(
          identical(first, harness.service.dispose()),
          isTrue,
          reason: 'a repeated dispose joins the same teardown',
        );

        final manual = await harness.service.check(
          family: de1,
          channel: stable,
        );
        expect(manual.status, FirmwareReleaseCheckStatus.unavailable);

        final automatic = await harness.service.checkAutomatically();
        expect(automatic, isA<FirmwareAutomaticCheckSkipped>());
        expect(
          (automatic as FirmwareAutomaticCheckSkipped).refusal,
          FirmwareAutomaticCheckRefusal.shuttingDown,
        );

        harness.service.triggerAutomaticCheck();
        await pumpEventQueue();

        expect(harness.github.pageRequests, 0);
        expect(harness.github.descriptorRequests, 0);

        await harness.service.dispose();
        expect(harness.client.closes, 1);
      });
    });
  });

  group('shutdown during pending work', () {
    test(
      'disposal waits for a held preference read and admits nothing',
      () async {
        await _withHarness((harness) async {
          final hold = Completer<void>();
          harness.gate
            ..hold = hold
            ..entered = Completer<void>();
          final pending = harness.service.checkAutomatically();
          await harness.gate.entered!.future;

          final teardown = harness.service.dispose();
          expect(
            identical(teardown, harness.service.dispose()),
            isTrue,
            reason: 'the second dispose joins the first teardown',
          );
          var drained = false;
          unawaited(teardown.then((_) => drained = true));
          await pumpEventQueue();
          expect(
            drained,
            isFalse,
            reason: 'disposal waits for the owned check it interrupted',
          );
          expect(harness.github.pageRequests, 0);

          hold.complete();
          await teardown;

          final outcome = await pending;
          expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
          expect(
            (outcome as FirmwareAutomaticCheckSkipped).refusal,
            FirmwareAutomaticCheckRefusal.shuttingDown,
          );
          expect(
            harness.github.pageRequests,
            0,
            reason: 'the released preference read starts no later request',
          );
          expect(
            await _ledgerFile(harness).exists(),
            isFalse,
            reason: 'no admission window is reserved after shutdown',
          );
        });
      },
    );

    test(
      'the same held preference admits one check without shutdown',
      () async {
        await _withHarness((harness) async {
          final hold = Completer<void>();
          harness.gate
            ..hold = hold
            ..entered = Completer<void>();
          final pending = harness.service.checkAutomatically();
          await harness.gate.entered!.future;

          hold.complete();
          final outcome = await pending;

          expect(outcome, isA<FirmwareAutomaticCheckObserved>());
          expect(harness.github.pageRequests, 1);
          expect(await _ledgerFile(harness).exists(), isTrue);
        });
      },
    );

    test(
      'disposal during a held ledger read reserves and requests nothing',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'firmware-discovery-',
        );
        final github = _FirmwareGitHub();
        final gate = _Gate();
        final ledger = _HeldLedger();
        final now = _start;
        final service = FirmwareReleaseDiscoveryService(
          client: github.newClient(),
          stateDirectory: Directory(
            p.join(root.path, firmwareReleaseDiscoveryDirectoryName),
          ),
          automaticChecksEnabled: gate.read,
          admissionLedger: ledger,
          now: () => now,
        );
        try {
          await withClock(Clock(() => now), () async {
            final pending = service.checkAutomatically();
            await ledger.readEntered.future;

            final teardown = service.dispose();
            var drained = false;
            unawaited(teardown.then((_) => drained = true));
            await pumpEventQueue();
            expect(
              drained,
              isFalse,
              reason: 'disposal waits for the owned admission',
            );

            ledger.readHold.complete(const FirmwareReleaseAdmissionMissing());
            await teardown;

            final outcome = await pending;
            expect(outcome, isA<FirmwareAutomaticCheckSkipped>());
            expect(
              (outcome as FirmwareAutomaticCheckSkipped).refusal,
              FirmwareAutomaticCheckRefusal.shuttingDown,
            );
            expect(
              ledger.merges,
              0,
              reason: 'no admission window is reserved after shutdown',
            );
            expect(
              github.pageRequests,
              0,
              reason: 'no provider request starts after shutdown',
            );
          });
        } finally {
          await service.dispose();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'disposal drains an in-flight response and aborts its transport',
      () async {
        await _withHarness((harness) async {
          harness.github.holdDescriptor = Completer<void>();
          final check = harness.service.check(family: de1, channel: stable);
          await harness.github.descriptorEntered.future;

          final teardown = harness.service.dispose();
          var drained = false;
          unawaited(teardown.then((_) => drained = true));
          await pumpEventQueue();
          expect(
            drained,
            isFalse,
            reason: 'disposal waits for the owned request in flight',
          );
          expect(harness.client.closes, 1);
          expect(harness.github.pageRequests, 1);
          expect(harness.github.descriptorRequests, 1);

          harness.github.holdDescriptor!.completeError(
            http.ClientException('transport closed'),
          );
          await teardown;

          final result = await check;
          expect(result.status, isNot(FirmwareReleaseCheckStatus.available));
          expect(
            harness.github.pageRequests,
            1,
            reason: 'no later request starts after the drain',
          );
          expect(harness.github.descriptorRequests, 1);
        });
      },
    );
  });
}

final class _Gate {
  _Gate({this.enabled = true});

  bool enabled;
  int reads = 0;

  /// When set, the next read waits for it before answering.
  Completer<void>? hold;

  /// Completed when a read starts waiting on [hold].
  Completer<void>? entered;

  Future<bool> read() async {
    reads++;
    final pending = hold;
    if (pending != null) {
      hold = null;
      final gate = entered;
      if (gate != null && !gate.isCompleted) gate.complete();
      await pending.future;
    }
    return enabled;
  }
}

final class _HeldLedger implements FirmwareReleaseAdmissionLedger {
  final Completer<void> readEntered = Completer<void>();
  final Completer<FirmwareReleaseAdmissionState> readHold =
      Completer<FirmwareReleaseAdmissionState>();
  int merges = 0;

  @override
  Future<FirmwareReleaseAdmissionState> read() async {
    if (!readEntered.isCompleted) readEntered.complete();
    return readHold.future;
  }

  @override
  Future<bool> merge(FirmwareReleaseCheckPolicy update) async {
    merges++;
    return true;
  }
}

final class _Harness {
  _Harness({
    required this.service,
    required this.github,
    required this.client,
    required this.gate,
    required this.clock,
    required this.stateDirectory,
  });

  final FirmwareReleaseDiscoveryService service;
  final _FirmwareGitHub github;
  final _TrackingClient client;
  final _Gate gate;
  final _TestClock clock;
  final Directory stateDirectory;
}

final class _TestClock {
  _TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

FirmwareReleaseDiscoveryService _service(
  _FirmwareGitHub github,
  Directory root,
  _Gate gate,
  DateTime Function() now,
) => FirmwareReleaseDiscoveryService(
  client: github.newClient(),
  stateDirectory: Directory(
    p.join(root.path, firmwareReleaseDiscoveryDirectoryName),
  ),
  automaticChecksEnabled: gate.read,
  now: now,
);

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  bool automatic = true,
  List<String> extraReleases = const [],
}) async {
  final root = await Directory.systemTemp.createTemp('firmware-discovery-');
  final github = _FirmwareGitHub(extraReleases: extraReleases);
  final gate = _Gate(enabled: automatic);
  final clock = _TestClock(_start);
  final client = github.newClient();
  final stateDirectory = Directory(
    p.join(root.path, firmwareReleaseDiscoveryDirectoryName),
  );
  final harness = _Harness(
    service: FirmwareReleaseDiscoveryService(
      client: client,
      stateDirectory: stateDirectory,
      automaticChecksEnabled: gate.read,
      now: clock.call,
    ),
    github: github,
    client: client,
    gate: gate,
    clock: clock,
    stateDirectory: stateDirectory,
  );
  try {
    await withClock(Clock(clock.call), () => body(harness));
  } finally {
    await harness.service.dispose();
    await root.delete(recursive: true);
  }
}

File _ledgerFile(_Harness harness) => File(
  p.join(harness.stateDirectory.path, firmwareReleaseAdmissionLedgerFileName),
);

Future<void> _pump(bool Function() done) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('the expected state was not reached');
}

final class _FirmwareGitHub {
  _FirmwareGitHub({this.extraReleases = const []});

  final List<String> extraReleases;

  int pageRequests = 0;
  int descriptorRequests = 0;
  int archiveRequests = 0;
  int? pageStatus;
  final List<String> descriptorTags = [];

  Completer<void>? holdDescriptor;
  final Completer<void> descriptorEntered = Completer<void>();

  late final _TrackingClient client = _TrackingClient(_handle);

  _TrackingClient newClient() => _TrackingClient(_handle);

  Map<String, Object?> _release(String tag) => {
    'id': 4242,
    'tag_name': tag,
    'draft': false,
    'prerelease': FirmwareReleaseTag.parse(tag).isPrerelease,
    'assets': [
      {
        'id': 101,
        'name': 'firmware-$tag.json',
        'size': _descriptorBytes.length,
        'browser_download_url': '$downloadBase/$tag/firmware-$tag.json',
      },
      {
        'id': 102,
        'name': 'firmware-$tag.zip',
        'size': 464606,
        'browser_download_url': '$downloadBase/$tag/firmware-$tag.zip',
      },
    ],
  };

  Future<http.StreamedResponse> _handle(http.BaseRequest request) async {
    final url = request.url;
    if (url.host == 'api.github.com' && url.path.endsWith('/releases')) {
      pageRequests++;
      final status = pageStatus;
      if (status != null) {
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"message":"unavailable"}')),
          status,
        );
      }
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode([
              _release(publishedDe1Stable1358Tag),
              for (final tag in extraReleases) _release(tag),
            ]),
          ),
        ),
        200,
      );
    }
    if (url.host == 'github.com' && url.path.contains('/releases/download/')) {
      final name = url.pathSegments.last;
      final tag = url.pathSegments[url.pathSegments.length - 2];
      if (name.endsWith('.json')) {
        descriptorRequests++;
        descriptorTags.add(tag);
        if (!descriptorEntered.isCompleted) descriptorEntered.complete();
        final hold = holdDescriptor;
        if (hold != null) await hold.future;
        return http.StreamedResponse(Stream.value(_descriptorBytes), 200);
      }
      archiveRequests++;
      return http.StreamedResponse(Stream.value(const <int>[]), 200);
    }
    return http.StreamedResponse(Stream.value(const <int>[]), 404);
  }
}

final class _TrackingClient extends http.BaseClient {
  _TrackingClient(this._handle);

  final Future<http.StreamedResponse> Function(http.BaseRequest) _handle;
  int closes = 0;

  bool get isClosed => closes > 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (isClosed) {
      return Future.error(
        http.ClientException('client is closed', request.url),
      );
    }
    return _handle(request);
  }

  @override
  void close() {
    closes++;
  }
}
