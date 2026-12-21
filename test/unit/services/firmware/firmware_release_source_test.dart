import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/services/firmware/firmware_release_evidence_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';

import 'release_fixtures.dart';

const String repository = 'decentespresso/decent-firmware';
const String downloadBase =
    'https://github.com/decentespresso/decent-firmware/releases/download';

const FirmwareReleaseFamily de1 = FirmwareReleaseFamily.de1;
const FirmwareReleaseFamily bengle = FirmwareReleaseFamily.bengle;
const FirmwareReleaseChannel stable = FirmwareReleaseChannel.stable;
const FirmwareReleaseChannel nightly = FirmwareReleaseChannel.nightly;

void main() {
  group('four stream selection', () {
    test('keeps a Bengle nightly published between DE1 releases', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(1001, 'de1-stable-v1.2.3'),
          _release(1002, 'bengle-nightly-v1.0.0-1'),
        ])
        ..page(2, [
          _release(1003, 'de1-stable-v1.3.0'),
          _release(1004, 'bengle-stable-v0.9.0'),
        ])
        ..page(3, [_release(1005, 'de1-nightly-v1.4.0-2')]);
      final source = github.source();

      final selected = <String, String?>{};
      for (final (family, channel) in _streams) {
        final check = await source.check(family: family, channel: channel);
        selected['${family.wireName}/${channel.wireName}'] =
            check.candidate?.releaseTag;
        expect(
          check.status,
          FirmwareReleaseCheckStatus.available,
          reason: '${check.status} ${check.issue} ${check.detail}',
        );
        expect(check.issue, isNull);
        expect(check.candidate!.family, family);
        expect(check.candidate!.channel, channel);
        expect(check.candidate!.isPrerelease, channel.isPrerelease);
      }

      expect(selected, {
        'de1/stable': 'de1-stable-v1.3.0',
        'de1/nightly': 'de1-nightly-v1.4.0-2',
        'bengle/stable': 'bengle-stable-v0.9.0',
        'bengle/nightly': 'bengle-nightly-v1.0.0-1',
      });
    });

    test('orders by SemVer precedence, not listing order', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(2001, 'de1-stable-v1.9.0'),
          _release(2002, 'de1-stable-v1.10.0'),
        ]);
      final check = await github.source().check(family: de1, channel: stable);

      expect(check.candidate!.releaseTag, 'de1-stable-v1.10.0');
      expect(
        github.requests.where((request) => request.url.path.contains('v1.9.0')),
        isEmpty,
      );
    });

    test('orders numeric prerelease identifiers numerically', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(2101, 'de1-nightly-v1.2.3-9'),
          _release(2102, 'de1-nightly-v1.2.3-10'),
        ]);
      final check = await github.source().check(family: de1, channel: nightly);

      expect(check.candidate!.releaseTag, 'de1-nightly-v1.2.3-10');
    });

    test('reports a complete miss instead of falling back', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(3001, 'de1-stable-v1.2.3')]);
      final source = github.source();

      final nightlyCheck = await source.check(family: de1, channel: nightly);

      expect(nightlyCheck.status, FirmwareReleaseCheckStatus.nonePublished);
      expect(nightlyCheck.candidate, isNull);
      expect(nightlyCheck.issue, isNull);
      expect(nightlyCheck.checkedAt, isNotNull);
      expect(nightlyCheck.age, Duration.zero);
      expect(nightlyCheck.lastKnown, isNull);
      expect(github.descriptorRequests, isEmpty);

      final stableCheck = await source.check(family: de1, channel: stable);
      expect(stableCheck.candidate!.releaseTag, 'de1-stable-v1.2.3');
    });

    test('ignores drafts and tags outside the stream grammar', () async {
      final github = _GitHub(pageSize: 4)
        ..page(1, [
          _release(4001, 'de1-stable-v9.0.0', draft: true),
          _release(4002, 'de1-stable-v1.2.3'),
          _release(4003, 'app-v1.0.0', prerelease: false),
          _release(4004, 'de1-factory-v1.0.0', prerelease: false),
        ]);
      final check = await github.source().check(family: de1, channel: stable);

      expect(check.candidate!.releaseTag, 'de1-stable-v1.2.3');
      expect(
        github.requests.where((request) => request.url.path.contains('v9.0.0')),
        isEmpty,
      );
    });

    test('shares one list scan across simultaneous streams', () async {
      final github = _GitHub(pageSize: 3)
        ..page(1, [
          _release(5001, 'de1-stable-v1.2.3'),
          _release(5002, 'de1-nightly-v1.3.0-1'),
        ])
        ..page(2, [
          _release(5003, 'bengle-stable-v0.9.0'),
          _release(5004, 'bengle-nightly-v1.0.0-1'),
        ]);
      final source = github.source();

      final checks = await Future.wait([
        for (final (family, channel) in _streams)
          source.check(family: family, channel: channel),
      ]);

      expect(checks.map((check) => check.candidate?.releaseTag), [
        'de1-stable-v1.2.3',
        'de1-nightly-v1.3.0-1',
        'bengle-stable-v0.9.0',
        'bengle-nightly-v1.0.0-1',
      ]);
      expect(github.pageRequests, hasLength(2));
      expect(github.descriptorRequests, hasLength(4));
    });
  });

  group('revalidation and staleness', () {
    test('keeps page continuations across 304 for a shared cache', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(6001, 'de1-stable-v1.2.3'),
          _release(6002, 'bengle-stable-v0.9.0'),
        ])
        ..page(2, [_release(6003, 'de1-stable-v1.3.0')]);
      final cache = FirmwareReleaseMetadataCache();

      final first = await github
          .source(cache: cache)
          .check(family: de1, channel: stable);
      expect(first.candidate!.releaseTag, 'de1-stable-v1.3.0');

      final second = await github
          .source(cache: cache)
          .check(family: de1, channel: stable);

      expect(second.candidate!.releaseTag, 'de1-stable-v1.3.0');
      expect(second.candidate!.releaseId, 6003);
      expect(github.pageRequests, hasLength(4));
      expect(
        github.pageRequests
            .sublist(2, 4)
            .map((request) => request.headers['If-None-Match']),
        ['"page-1"', '"page-2"'],
      );
      expect(github.pageRequests.last.url.queryParameters['page'], '2');
      expect(github.descriptorRequests, hasLength(2));
      expect(
        github.descriptorRequests.last.headers['If-None-Match'],
        '"descriptor-de1-stable-v1.3.0"',
      );
    });

    test('keeps a failed check stale with the last known age', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(7001, 'de1-stable-v1.2.3')]);
      final source = github.source(now: () => now);

      final first = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );
      expect(first.checkedAt, now);

      now = now.add(const Duration(minutes: 5));
      github.failPage(1, http.StreamedResponse(Stream.value(const []), 500));

      final failed = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );

      expect(failed.status, FirmwareReleaseCheckStatus.unavailable);
      expect(failed.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
      expect(failed.candidate, isNull);
      expect(failed.checkedAt, isNull);
      expect(failed.lastKnown!.status, FirmwareReleaseCheckStatus.available);
      expect(failed.lastKnown!.identity!.releaseTag, 'de1-stable-v1.2.3');
      expect(
        failed.lastKnown!.checkedAt,
        now.subtract(const Duration(minutes: 5)),
      );
      expect(failed.lastKnown!.age, const Duration(minutes: 5));
    });

    test(
      'does not overwrite the last known result with an incomplete scan',
      () async {
        var now = DateTime.utc(2030, 1, 1, 12);
        final github = _GitHub(pageSize: 2)
          ..page(1, [_release(7101, 'de1-stable-v1.2.3')]);
        final source = github.source(
          now: () => now,
          limits: const FirmwareReleaseSourceLimits(
            pageSize: 2,
            maxPageBytes: 4096,
          ),
        );

        await withClock(
          Clock(() => now),
          () => source.check(family: de1, channel: stable),
        );

        now = now.add(const Duration(hours: 1));
        github.pageStream(1, _chunks(count: 200, size: 64));
        final incomplete = await withClock(
          Clock(() => now),
          () => source.check(family: de1, channel: stable),
        );

        expect(incomplete.status, FirmwareReleaseCheckStatus.incomplete);
        expect(incomplete.issue, FirmwareReleaseCheckIssue.responseTooLarge);
        expect(
          incomplete.lastKnown!.checkedAt,
          now.subtract(const Duration(hours: 1)),
        );
        expect(incomplete.lastKnown!.age, const Duration(hours: 1));

        github.page(1, [_release(7101, 'de1-stable-v1.2.3')]);
        final recovered = await withClock(
          Clock(() => now),
          () => source.check(family: de1, channel: stable),
        );

        expect(recovered.status, FirmwareReleaseCheckStatus.available);
        expect(recovered.age, Duration.zero);
        expect(recovered.lastKnown, isNull);
      },
    );
  });

  group('shared cache request identity', () {
    test('does not reuse a page cached under another page size', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(13001, 'de1-stable-v1.2.3'),
          _release(13002, 'bengle-stable-v0.9.0'),
        ])
        ..page(2, [_release(13003, 'de1-stable-v1.3.0')]);
      final cache = FirmwareReleaseMetadataCache();

      final narrow = await github
          .source(cache: cache)
          .check(family: de1, channel: stable);
      expect(narrow.candidate!.releaseTag, 'de1-stable-v1.3.0');

      final wide = await github
          .source(
            cache: cache,
            limits: const FirmwareReleaseSourceLimits(pageSize: 3),
          )
          .check(family: de1, channel: stable);

      expect(wide.candidate!.releaseTag, 'de1-stable-v1.3.0');
      final widePages = github.pageRequests
          .where((request) => request.url.queryParameters['per_page'] == '3')
          .toList();
      expect(widePages, hasLength(2));
      expect(
        widePages.map((request) => request.headers['If-None-Match']),
        everyElement(isNull),
      );
      expect(cache.pageCount, 4);
    });

    test('enforces the page byte budget on a revalidated page', () async {
      final body = jsonEncode([_release(13101, 'de1-stable-v1.2.3')]);
      final size = utf8.encode(body).length;
      final github = _GitHub(pageSize: 2)..pageRaw(1, body);
      final cache = FirmwareReleaseMetadataCache();

      final loose = await github
          .source(
            cache: cache,
            limits: FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxPageBytes: size,
              maxScanBytes: size,
            ),
          )
          .check(family: de1, channel: stable);
      expect(loose.status, FirmwareReleaseCheckStatus.available);

      final tight = await github
          .source(
            cache: cache,
            limits: FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxPageBytes: size - 1,
              maxScanBytes: size - 1,
            ),
          )
          .check(family: de1, channel: stable);

      expect(github.pageRequests.last.headers['If-None-Match'], '"page-1"');
      expect(tight.status, FirmwareReleaseCheckStatus.incomplete);
      expect(tight.issue, FirmwareReleaseCheckIssue.responseTooLarge);
      expect(tight.candidate, isNull);
    });

    test('enforces the scan byte budget on revalidated pages', () async {
      final first = jsonEncode([_release(13201, 'de1-stable-v1.2.3')]);
      final second = jsonEncode([_release(13202, 'de1-stable-v1.1.0')]);
      final firstSize = utf8.encode(first).length;
      final secondSize = utf8.encode(second).length;
      final pageBytes = firstSize > secondSize ? firstSize : secondSize;
      final github = _GitHub(pageSize: 2)
        ..pageRaw(1, first)
        ..pageRaw(2, second);
      final cache = FirmwareReleaseMetadataCache();

      final loose = await github
          .source(
            cache: cache,
            limits: FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxPageBytes: pageBytes,
              maxScanBytes: firstSize + secondSize,
            ),
          )
          .check(family: de1, channel: stable);
      expect(loose.status, FirmwareReleaseCheckStatus.available);
      expect(loose.candidate!.releaseTag, 'de1-stable-v1.2.3');

      final tight = await github
          .source(
            cache: cache,
            limits: FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxPageBytes: pageBytes,
              maxScanBytes: firstSize + secondSize - 1,
            ),
          )
          .check(family: de1, channel: stable);

      expect(
        github.pageRequests
            .skip(2)
            .map((request) => request.headers['If-None-Match']),
        ['"page-1"', '"page-2"'],
      );
      expect(tight.status, FirmwareReleaseCheckStatus.incomplete);
      expect(tight.issue, FirmwareReleaseCheckIssue.responseTooLarge);
    });

    test(
      'enforces the descriptor byte budget on a revalidated descriptor',
      () async {
        final descriptor = _descriptor('de1-stable-v1.2.3');
        final size = utf8.encode(jsonEncode(descriptor)).length;
        final github = _GitHub(pageSize: 2)
          ..page(1, [_release(13301, 'de1-stable-v1.2.3')])
          ..descriptorJson('de1-stable-v1.2.3', descriptor);
        final cache = FirmwareReleaseMetadataCache();

        final loose = await github
            .source(
              cache: cache,
              limits: FirmwareReleaseSourceLimits(
                pageSize: 2,
                maxDescriptorBytes: size,
              ),
            )
            .check(family: de1, channel: stable);
        expect(loose.status, FirmwareReleaseCheckStatus.available);

        final tight = await github
            .source(
              cache: cache,
              limits: FirmwareReleaseSourceLimits(
                pageSize: 2,
                maxDescriptorBytes: size - 1,
              ),
            )
            .check(family: de1, channel: stable);

        expect(
          github.descriptorRequests.last.headers['If-None-Match'],
          '"descriptor-de1-stable-v1.2.3"',
        );
        expect(tight.status, FirmwareReleaseCheckStatus.incomplete);
        expect(tight.issue, FirmwareReleaseCheckIssue.responseTooLarge);
        expect(tight.candidate, isNull);
      },
    );

    test('enforces the JSON depth bound on a revalidated page', () async {
      final page = jsonEncode([
        {
          'id': 13601,
          'tag_name': 'de1-stable-v9.9.9',
          'draft': true,
          'pad': _nested(6),
        },
      ]);
      final github = _GitHub(pageSize: 2)..pageRaw(1, page);
      final cache = FirmwareReleaseMetadataCache();

      final loose = await github
          .source(
            cache: cache,
            limits: const FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxJsonDepth: 10,
            ),
          )
          .check(family: de1, channel: stable);
      expect(loose.status, FirmwareReleaseCheckStatus.nonePublished);

      final tight = await github
          .source(
            cache: cache,
            limits: const FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxJsonDepth: 6,
            ),
          )
          .check(family: de1, channel: stable);

      expect(github.pageRequests.last.headers['If-None-Match'], '"page-1"');
      expect(tight.status, FirmwareReleaseCheckStatus.incomplete);
      expect(tight.issue, FirmwareReleaseCheckIssue.payloadTooDeep);
    });
  });

  group('bounds and failures', () {
    test(
      'reports an incomplete scan when the page budget is exhausted',
      () async {
        final github = _GitHub(pageSize: 2)
          ..page(1, [
            _release(8001, 'de1-stable-v1.2.3'),
            _release(8002, 'bengle-stable-v0.9.0'),
          ])
          ..page(2, [_release(8003, 'de1-stable-v1.3.0')]);
        final check = await github
            .source(
              limits: const FirmwareReleaseSourceLimits(
                pageSize: 2,
                maxScanPages: 1,
              ),
            )
            .check(family: de1, channel: stable);

        expect(check.status, FirmwareReleaseCheckStatus.incomplete);
        expect(check.issue, FirmwareReleaseCheckIssue.pageBudgetExhausted);
        expect(check.candidate, isNull);
        expect(github.pageRequests, hasLength(1));
      },
    );

    test('stops reading an oversized page', () async {
      final github = _GitHub(pageSize: 2);
      final stream = _chunks(count: 200, size: 64);
      github.pageStream(1, stream);

      final check = await github
          .source(
            limits: const FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxPageBytes: 256,
            ),
          )
          .check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.responseTooLarge);
      expect(stream.emitted, lessThan(200));
    });

    test('aborts a hung read at the request timeout', () async {
      var aborted = false;
      final github = _GitHub(pageSize: 2);
      github.pageHandler(1, (request) async {
        final body = StreamController<List<int>>();
        (request as http.Abortable).abortTrigger!.then((_) {
          aborted = true;
          body.addError(http.RequestAbortedException(request.url));
          unawaited(body.close());
        });
        return http.StreamedResponse(body.stream, 200);
      });

      final check = await github
          .source(
            limits: const FirmwareReleaseSourceLimits(
              pageSize: 2,
              requestTimeout: Duration(milliseconds: 50),
            ),
          )
          .check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.timedOut);
      expect(aborted, isTrue);
      expect(github.pageRequests, hasLength(1));
      expect(check.lastKnown, isNull);
    });

    test(
      'returns when page headers never arrive and recovers next check',
      () async {
        final github = _GitHub(pageSize: 2);
        var attempts = 0;
        github.pageHandler(1, (request) {
          if (attempts++ == 0) return Completer<http.StreamedResponse>().future;
          return Future.value(
            http.StreamedResponse(
              Stream.value(
                utf8.encode(jsonEncode([_release(13401, 'de1-stable-v1.2.3')])),
              ),
              200,
            ),
          );
        });
        final source = github.source(
          limits: const FirmwareReleaseSourceLimits(
            pageSize: 2,
            requestTimeout: Duration(milliseconds: 50),
          ),
        );

        final stuck = await source
            .check(family: de1, channel: stable)
            .timeout(const Duration(seconds: 2));

        expect(stuck.status, FirmwareReleaseCheckStatus.incomplete);
        expect(stuck.issue, FirmwareReleaseCheckIssue.timedOut);
        expect(stuck.candidate, isNull);

        final recovered = await source
            .check(family: de1, channel: stable)
            .timeout(const Duration(seconds: 2));

        expect(recovered.status, FirmwareReleaseCheckStatus.available);
        expect(recovered.candidate!.releaseTag, 'de1-stable-v1.2.3');
        expect(github.pageRequests, hasLength(2));
      },
    );

    test(
      'returns when descriptor headers never arrive and recovers next check',
      () async {
        final github = _GitHub(pageSize: 2)
          ..page(1, [_release(13501, 'de1-stable-v1.2.3')]);
        var attempts = 0;
        github.descriptorHandler('de1-stable-v1.2.3', (request) {
          if (attempts++ == 0) return Completer<http.StreamedResponse>().future;
          return Future.value(
            http.StreamedResponse(
              Stream.value(
                utf8.encode(jsonEncode(_descriptor('de1-stable-v1.2.3'))),
              ),
              200,
              headers: {'etag': '"descriptor-de1-stable-v1.2.3"'},
            ),
          );
        });
        final source = github.source(
          limits: const FirmwareReleaseSourceLimits(
            pageSize: 2,
            requestTimeout: Duration(milliseconds: 50),
          ),
        );

        final stuck = await source
            .check(family: de1, channel: stable)
            .timeout(const Duration(seconds: 2));

        expect(stuck.status, FirmwareReleaseCheckStatus.incomplete);
        expect(stuck.issue, FirmwareReleaseCheckIssue.timedOut);
        expect(stuck.candidate, isNull);

        final recovered = await source
            .check(family: de1, channel: stable)
            .timeout(const Duration(seconds: 2));

        expect(recovered.status, FirmwareReleaseCheckStatus.available);
        expect(recovered.candidate!.releaseTag, 'de1-stable-v1.2.3');
        expect(github.descriptorRequests, hasLength(2));
      },
    );

    test('rejects a payload beyond the depth bound', () async {
      const defaults = FirmwareReleaseSourceLimits();
      final github = _GitHub(pageSize: 2);
      github.pageRaw(1, jsonEncode(_nested(defaults.maxJsonDepth + 2)));

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.payloadTooDeep);
    });

    test('rejects a page that is not a release list', () async {
      final github = _GitHub(pageSize: 2);
      github.pageRaw(1, jsonEncode({'message': 'Not Found'}));

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.pageMalformed);
    });

    test('rejects a page entry whose tag cannot be determined', () async {
      final github = _GitHub(pageSize: 2);
      github.pageRaw(
        1,
        jsonEncode([
          {'id': 100, 'draft': false, 'assets': <Object?>[]},
        ]),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.pageMalformed);
    });

    test('rejects a continuation that is not the next page', () async {
      final github = _GitHub(pageSize: 2);
      github.pageHandler(
        1,
        (request) async => http.StreamedResponse(
          Stream.value(
            utf8.encode(jsonEncode([_release(8501, 'de1-stable-v1.2.3')])),
          ),
          200,
          headers: {
            'link':
                '<https://api.github.com/repositories/1/releases'
                '?per_page=2&page=3>; rel="next"',
          },
        ),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.paginationInvalid);
      expect(github.pageRequests, hasLength(1));
    });

    test('surfaces the shared primary quota cooldown', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final resetAt = now.add(const Duration(minutes: 30));
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8101, 'de1-stable-v1.2.3')]);
      github.pageHandler(
        1,
        (request) async => http.StreamedResponse(
          Stream.value(utf8.encode('quota exceeded')),
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '${resetAt.millisecondsSinceEpoch ~/ 1000}',
          },
        ),
      );
      final source = github.source(
        now: () => now,
        rateLimit: GithubRateLimit(now: () => now),
      );

      final check = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );

      expect(check.status, FirmwareReleaseCheckStatus.unavailable);
      expect(check.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(check.retryAt, resetAt);

      final other = await withClock(
        Clock(() => now),
        () => source.check(family: bengle, channel: nightly),
      );
      expect(other.status, FirmwareReleaseCheckStatus.unavailable);
      expect(other.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(other.retryAt, resetAt);
      expect(github.pageRequests, hasLength(1));

      now = resetAt;
      github.page(1, [_release(8101, 'de1-stable-v1.2.3')]);
      final recovered = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );
      expect(recovered.status, FirmwareReleaseCheckStatus.available);
    });

    test('honours a secondary Retry-After cooldown', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8201, 'de1-stable-v1.2.3')]);
      github.pageHandler(
        1,
        (request) async => http.StreamedResponse(
          Stream.value(utf8.encode('secondary limit')),
          429,
          headers: {'x-ratelimit-remaining': '42', 'retry-after': '60'},
        ),
      );
      final source = github.source(now: () => now);

      final limited = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );

      expect(limited.status, FirmwareReleaseCheckStatus.unavailable);
      expect(limited.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(limited.retryAt, now.add(const Duration(seconds: 60)));

      now = now.add(const Duration(seconds: 30));
      final cooling = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );
      expect(cooling.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(github.pageRequests, hasLength(1));

      now = now.add(const Duration(seconds: 31));
      github.page(1, [_release(8201, 'de1-stable-v1.2.3')]);
      final recovered = await withClock(
        Clock(() => now),
        () => source.check(family: de1, channel: stable),
      );
      expect(recovered.status, FirmwareReleaseCheckStatus.available);
      expect(github.pageRequests, hasLength(2));
    });

    test('classifies a headerless listing 429 as rate limited', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8251, 'de1-stable-v1.2.3')]);
      github.pageHandler(
        1,
        (request) async =>
            http.StreamedResponse(Stream.value(utf8.encode('slow down')), 429),
      );
      final source = github.source();

      final limited = await source.check(family: de1, channel: stable);

      expect(limited.status, FirmwareReleaseCheckStatus.unavailable);
      expect(limited.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(limited.retryAt, isNull);
      expect(limited.candidate, isNull);

      github.page(1, [_release(8252, 'de1-stable-v1.2.3')]);
      final recovered = await source.check(family: de1, channel: stable);

      expect(github.pageRequests, hasLength(2));
      expect(recovered.status, FirmwareReleaseCheckStatus.available);
    });

    test('does not treat an ordinary listing 403 as rate limited', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8261, 'de1-stable-v1.2.3')]);
      github.pageHandler(
        1,
        (request) async =>
            http.StreamedResponse(Stream.value(utf8.encode('forbidden')), 403),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.unavailable);
      expect(check.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
      expect(check.retryAt, isNull);
    });

    test('bounds the descriptor body', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8601, 'de1-stable-v1.2.3')]);
      final chunks = _chunks(count: 200, size: 64);
      github.descriptorHandler(
        'de1-stable-v1.2.3',
        (request) async => http.StreamedResponse(chunks(), 200),
      );

      final check = await github
          .source(
            limits: const FirmwareReleaseSourceLimits(
              pageSize: 2,
              maxDescriptorBytes: 256,
            ),
          )
          .check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.incomplete);
      expect(check.issue, FirmwareReleaseCheckIssue.responseTooLarge);
      expect(check.candidate, isNull);
    });

    test('surfaces a descriptor rate limit without a candidate', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8301, 'de1-stable-v1.2.3')]);
      github.descriptorHandler(
        'de1-stable-v1.2.3',
        (request) async => http.StreamedResponse(
          Stream.value(utf8.encode('slow down')),
          429,
          headers: {'retry-after': '30'},
        ),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.unavailable);
      expect(check.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(check.candidate, isNull);
      expect(check.retryAt, isNotNull);
    });

    test('does not report an unavailable source as an empty stream', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(8401, 'de1-stable-v1.2.3')]);
      github.failPage(1, http.StreamedResponse(Stream.value(const []), 404));

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.unavailable);
      expect(check.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
      expect(check.status, isNot(FirmwareReleaseCheckStatus.nonePublished));
    });
  });

  group('bounded cache', () {
    test('keeps page and descriptor entries inside their bounds', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(8701, 'de1-stable-v1.2.3'),
          _release(8702, 'bengle-stable-v0.9.0'),
        ])
        ..page(2, [_release(8703, 'de1-nightly-v1.3.0-1')]);
      final cache = FirmwareReleaseMetadataCache(
        maxPages: 1,
        maxDescriptors: 1,
      );
      final source = github.source(cache: cache);

      for (final (family, channel) in _streams) {
        expect(
          (await source.check(family: family, channel: channel)).isComplete,
          isTrue,
        );
      }

      expect(cache.pageCount, 1);
      expect(cache.descriptorCount, 1);
    });
  });

  group('selected release validation', () {
    test(
      'rejects a malformed newest release instead of falling back',
      () async {
        final github = _GitHub(pageSize: 3)
          ..page(1, [
            _release(9001, 'de1-nightly-v1.5.0-1', prerelease: false),
            _release(9002, 'de1-nightly-v1.4.0-1'),
          ]);

        final check = await github.source().check(
          family: de1,
          channel: nightly,
        );

        expect(check.status, FirmwareReleaseCheckStatus.failed);
        expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
        expect(check.detail, contains('prerelease'));
        expect(check.candidate, isNull);
        expect(github.descriptorRequests, isEmpty);
      },
    );

    test('ignores incomplete metadata on releases it did not select', () async {
      final github = _GitHub(pageSize: 5)
        ..pageRaw(
          1,
          jsonEncode([
            {'id': 14001, 'tag_name': 'bengle-stable-v0.9.0'},
            {'id': 14002, 'tag_name': 'de1-stable-v9.0.0', 'draft': true},
            {'id': 14003, 'tag_name': 'de1-stable-v1.1.0'},
            _release(14004, 'de1-stable-v1.2.3'),
          ]),
        );

      final check = await github.source().check(family: de1, channel: stable);

      expect(
        check.status,
        FirmwareReleaseCheckStatus.available,
        reason: '${check.issue} ${check.detail}',
      );
      expect(check.candidate!.releaseTag, 'de1-stable-v1.2.3');
      expect(check.lastKnown, isNull);
    });

    test('fails the stream when the newest release omits its assets', () async {
      final github = _GitHub(pageSize: 4)
        ..pageRaw(
          1,
          jsonEncode([
            {
              'id': 14101,
              'tag_name': 'de1-stable-v1.3.0',
              'draft': false,
              'prerelease': false,
            },
            _release(14102, 'de1-stable-v1.2.3'),
          ]),
        );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
      expect(check.detail, contains('lists no assets'));
      expect(check.candidate, isNull);
      expect(github.descriptorRequests, isEmpty);
    });

    test('rejects a substituted descriptor for another tag', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(9101, 'de1-stable-v1.2.3')])
        ..descriptorJson('de1-stable-v1.2.3', _descriptor('de1-stable-v1.1.0'));

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
      expect(check.detail, contains('selected_release_mismatch'));
    });

    test('rejects an unsupported descriptor schema version', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(9201, 'de1-stable-v1.2.3')])
        ..descriptor('de1-stable-v1.2.3', {'schemaVersion': 2});

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
      expect(check.detail, contains('unsupported_descriptor_schema_version'));
    });

    test('rejects a descriptor whose manifest declares no image', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(9301, 'de1-stable-v1.2.3')]);
      final descriptor = _descriptor('de1-stable-v1.2.3');
      final manifest = descriptor['manifest']! as Map<String, Object?>;
      (manifest['artifacts']! as List<Object?>).clear();
      github.descriptorJson('de1-stable-v1.2.3', descriptor);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
      expect(check.detail, contains('manifest_artifact_count'));
    });

    test('requires exactly the two tag-named assets', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(
            9401,
            'de1-stable-v1.2.3',
            assets: _assets(9401, 'de1-stable-v1.2.3', extra: ['notes.txt']),
          ),
        ]);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.detail, contains('unexpected_asset_name'));
    });

    test('rejects an asset outside the fixed public repository path', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(
            9501,
            'de1-stable-v1.2.3',
            assets: [
              {
                'id': 95011,
                'name': 'firmware-de1-stable-v1.2.3.json',
                'size': 512,
                'browser_download_url':
                    'https://github.com/someone/other/releases/download/'
                    'de1-stable-v1.2.3/firmware-de1-stable-v1.2.3.json',
              },
              {
                'id': 95012,
                'name': 'firmware-de1-stable-v1.2.3.zip',
                'size': fixtureArchiveByteLength,
                'browser_download_url':
                    '$downloadBase/de1-stable-v1.2.3/'
                    'firmware-de1-stable-v1.2.3.zip',
              },
            ],
          ),
        ]);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.detail, contains('asset_download_url'));
    });

    test(
      'rejects an archive asset whose size contradicts the descriptor',
      () async {
        final github = _GitHub(pageSize: 2)
          ..page(1, [
            _release(
              9601,
              'de1-stable-v1.2.3',
              assets: _assets(
                9601,
                'de1-stable-v1.2.3',
                archiveSize: fixtureArchiveByteLength + 1,
              ),
            ),
          ]);

        final check = await github.source().check(family: de1, channel: stable);

        expect(check.status, FirmwareReleaseCheckStatus.failed);
        expect(check.detail, contains('archive_asset_size'));
      },
    );

    test('ignores malformed assets on releases it did not select', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(9701, 'de1-stable-v1.2.3'),
          _release(
            9702,
            'de1-stable-v1.1.0',
            assets: [
              {'id': 97021, 'name': 7},
            ],
          ),
        ]);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.available);
      expect(check.candidate!.releaseTag, 'de1-stable-v1.2.3');
    });

    test('pins the selected release, assets and descriptor digest', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(9801, 'de1-nightly-v1.3.0-1')]);

      final check = await github.source().check(family: de1, channel: nightly);
      final candidate = check.candidate!;

      expect(candidate.repository, repository);
      expect(candidate.releaseId, 9801);
      expect(candidate.releaseTag, 'de1-nightly-v1.3.0-1');
      expect(candidate.releaseVersion.toString(), '1.3.0-1');
      expect(candidate.archiveAssetId, 98012);
      expect(candidate.descriptorAssetId, 98011);
      expect(
        candidate.archiveUrl.toString(),
        '$downloadBase/de1-nightly-v1.3.0-1/firmware-de1-nightly-v1.3.0-1.zip',
      );
      expect(candidate.archiveByteLength, fixtureArchiveByteLength);
      expect(candidate.archiveSha256, fixtureArchiveSha256);
      expect(candidate.descriptor.releaseTag, 'de1-nightly-v1.3.0-1');
      expect(candidate.descriptor.manifest.artifact.build, 1358);
      expect(
        candidate.descriptor.manifest.artifact.source.commit,
        fixtureSourceCommit,
      );
    });

    test('pins the descriptor byte length and digest', () async {
      const tag = 'de1-nightly-v1.3.0-1';
      final descriptorBytes = utf8.encode(jsonEncode(_descriptor(tag)));
      final github = _GitHub(pageSize: 2)..page(1, [_release(15001, tag)]);

      final check = await github.source().check(family: de1, channel: nightly);
      final candidate = check.candidate!;

      expect(candidate.descriptorByteLength, descriptorBytes.length);
      expect(
        candidate.descriptorSha256,
        sha256.convert(descriptorBytes).toString(),
      );
      expect(candidate.descriptorAssetId, 150011);
      expect(
        candidate.descriptorUrl.toString(),
        '$downloadBase/$tag/firmware-$tag.json',
      );
    });

    test('keeps the descriptor size and digest across a 304', () async {
      const tag = 'de1-stable-v1.2.3';
      final descriptorBytes = utf8.encode(jsonEncode(_descriptor(tag)));
      final github = _GitHub(pageSize: 2)..page(1, [_release(15101, tag)]);
      final cache = FirmwareReleaseMetadataCache();

      final first = await github
          .source(cache: cache)
          .check(family: de1, channel: stable);
      final second = await github
          .source(cache: cache)
          .check(family: de1, channel: stable);

      expect(
        github.descriptorRequests.last.headers['If-None-Match'],
        '"descriptor-$tag"',
      );
      expect(second.status, FirmwareReleaseCheckStatus.available);
      expect(cache.descriptorCount, 1);
      expect(second.candidate!.descriptorByteLength, descriptorBytes.length);
      expect(
        second.candidate!.descriptorSha256,
        first.candidate!.descriptorSha256,
      );
      expect(
        second.candidate!.descriptorSha256,
        sha256.convert(descriptorBytes).toString(),
      );
      expect(second.candidate!.releaseId, first.candidate!.releaseId);
      expect(
        second.candidate!.descriptorAssetId,
        first.candidate!.descriptorAssetId,
      );
      expect(second.candidate!.archiveAssetId, first.candidate!.archiveAssetId);
      expect(second.candidate!.archiveSha256, first.candidate!.archiveSha256);
    });

    for (final change in _descriptorIdentityChanges) {
      test(
        'revalidates the descriptor when its ${change.name} changes',
        () async {
          final github = _GitHub(pageSize: 2);
          final cache = FirmwareReleaseMetadataCache();
          final source = github.source(cache: cache);
          final validators = <String?>[];
          var call = 0;

          github.descriptorHandler(_identityTag, (request) async {
            final validator = request.headers['If-None-Match'];
            validators.add(validator);
            if (validator == _firstDescriptorEtag) {
              return http.StreamedResponse(
                Stream.value(const []),
                304,
                headers: {'etag': _firstDescriptorEtag},
              );
            }
            call++;
            return http.StreamedResponse(
              Stream.value(call == 1 ? _firstDescriptor : _secondDescriptor),
              200,
              headers: {
                'etag': call == 1
                    ? _firstDescriptorEtag
                    : _secondDescriptorEtag,
              },
            );
          });

          github.pageHandler(
            1,
            _listing(
              () => _identityListing(
                releaseId: _stableReleaseId,
                descriptorId: _stableDescriptorId,
                descriptorSize: _firstDescriptor.length,
              ),
            ),
          );
          final before = await source.check(family: de1, channel: stable);
          expect(
            before.status,
            FirmwareReleaseCheckStatus.available,
            reason: '${before.issue} ${before.detail}',
          );

          github.pageHandler(
            1,
            _listing(
              () => _identityListing(
                releaseId: change.releaseId,
                descriptorId: change.descriptorId,
                descriptorSize: _secondDescriptor.length,
              ),
            ),
          );
          final after = await source.check(family: de1, channel: stable);

          expect(validators, [isNull, isNull]);
          expect(
            after.status,
            FirmwareReleaseCheckStatus.available,
            reason: '${after.issue} ${after.detail}',
          );
          expect(after.candidate!.releaseId, change.releaseId);
          expect(after.candidate!.descriptorAssetId, change.descriptorId);
          expect(
            after.candidate!.descriptorSha256,
            sha256.convert(_secondDescriptor).toString(),
          );
          expect(after.candidate!.descriptor.manifest.artifact.build, 1359);
        },
      );

      test(
        'rejects an unsolicited 304 when its ${change.name} changes',
        () async {
          final github = _GitHub(pageSize: 2);
          final cache = FirmwareReleaseMetadataCache();
          final source = github.source(cache: cache);
          var call = 0;

          github.descriptorHandler(
            _identityTag,
            (request) async => http.StreamedResponse(
              call++ == 0
                  ? Stream.value(_firstDescriptor)
                  : Stream.value(const []),
              call == 1 ? 200 : 304,
              headers: {'etag': _firstDescriptorEtag},
            ),
          );

          github.pageHandler(
            1,
            _listing(
              () => _identityListing(
                releaseId: _stableReleaseId,
                descriptorId: _stableDescriptorId,
                descriptorSize: _firstDescriptor.length,
              ),
            ),
          );
          final before = await source.check(family: de1, channel: stable);
          expect(before.status, FirmwareReleaseCheckStatus.available);

          github.pageHandler(
            1,
            _listing(
              () => _identityListing(
                releaseId: change.releaseId,
                descriptorId: change.descriptorId,
                descriptorSize: _secondDescriptor.length,
              ),
            ),
          );
          final after = await source.check(family: de1, channel: stable);

          expect(after.candidate, isNull);
          expect(after.isComplete, isFalse);
          expect(after.lastKnown, isNotNull);
        },
      );
    }

    for (final delta in [1, -1]) {
      test('rejects a descriptor asset listed ${delta > 0 ? 'above' : 'below'} '
          'its byte length', () async {
        const tag = 'de1-stable-v1.2.3';
        final github = _GitHub(pageSize: 2)
          ..page(1, [
            _release(
              15201,
              tag,
              assets: _assets(
                15201,
                tag,
                descriptorSize: _defaultDescriptorSize(tag) + delta,
              ),
            ),
          ]);

        final check = await github.source().check(family: de1, channel: stable);

        expect(check.status, FirmwareReleaseCheckStatus.failed);
        expect(check.issue, FirmwareReleaseCheckIssue.selectedReleaseMalformed);
        expect(check.detail, contains('descriptor_asset_size'));
        expect(check.candidate, isNull);
      });
    }
  });

  group('ambiguous candidates', () {
    test('rejects distinct tags at equal SemVer precedence', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(10001, 'de1-stable-v1.2.3+build.1'),
          _release(10002, 'de1-stable-v1.2.3+build.2'),
        ]);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.releaseAmbiguous);
      expect(check.candidate, isNull);
      expect(github.descriptorRequests, isEmpty);
    });

    test('rejects a listing that repeats one tag', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [
          _release(10101, 'de1-stable-v1.2.3'),
          _release(10102, 'de1-stable-v1.2.3'),
        ]);

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.failed);
      expect(check.issue, FirmwareReleaseCheckIssue.releaseAmbiguous);
    });
  });

  group('anonymous public access', () {
    test(
      'sends no credentials and uses the exact public asset paths',
      () async {
        final github = _GitHub(pageSize: 2)
          ..page(1, [_release(11001, 'bengle-stable-v0.9.0')]);

        await github.source().check(family: bengle, channel: stable);

        expect(github.requests, isNotEmpty);
        for (final request in github.requests) {
          final names = request.headers.keys
              .map((key) => key.toLowerCase())
              .toSet();
          expect(names, isNot(contains('authorization')));
          expect(names, isNot(contains('cookie')));
          expect(names, isNot(contains('proxy-authorization')));
          expect(request.headers['user-agent'], startsWith('Decaid/'));
        }

        final listRequest = github.pageRequests.single;
        expect(listRequest.url.host, 'api.github.com');
        expect(
          listRequest.url.path,
          '/repos/decentespresso/decent-firmware/releases',
        );

        final descriptorRequest = github.descriptorRequests.single;
        expect(descriptorRequest.headers['accept'], 'application/octet-stream');
        expect(descriptorRequest.url.host, 'github.com');
        expect(descriptorRequest.url.pathSegments, [
          'decentespresso',
          'decent-firmware',
          'releases',
          'download',
          'bengle-stable-v0.9.0',
          'firmware-bengle-stable-v0.9.0.json',
        ]);
      },
    );
    test('follows only permitted asset redirects', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(12001, 'de1-stable-v1.2.3')])
        ..otherHandler(
          (request) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(jsonEncode(_descriptor('de1-stable-v1.2.3'))),
            ),
            200,
          ),
        );
      github.descriptorHandler(
        'de1-stable-v1.2.3',
        (request) async => http.StreamedResponse(
          Stream.value(const []),
          302,
          headers: {
            'location':
                'https://objects.githubusercontent.com/assets/'
                'firmware-de1-stable-v1.2.3.json',
          },
        ),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.available);
      expect(github.requests.map((request) => request.url.host), [
        'api.github.com',
        'github.com',
        'objects.githubusercontent.com',
      ]);
    });

    test('refuses an asset redirect to another origin', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(12101, 'de1-stable-v1.2.3')]);
      github.descriptorHandler(
        'de1-stable-v1.2.3',
        (request) async => http.StreamedResponse(
          Stream.value(const []),
          302,
          headers: {'location': 'https://evil.example/descriptor.json'},
        ),
      );

      final check = await github.source().check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.unavailable);
      expect(check.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
      expect(check.candidate, isNull);
      expect(
        github.requests.map((request) => request.url.host),
        isNot(contains('evil.example')),
      );
    });

    test('reports an unparsable asset redirect without throwing', () async {
      const tag = 'de1-stable-v1.2.3';
      final github = _GitHub(pageSize: 2)..page(1, [_release(12201, tag)]);
      final source = github.source(cache: FirmwareReleaseMetadataCache());

      final first = await source.check(family: de1, channel: stable);
      expect(first.status, FirmwareReleaseCheckStatus.available);

      github.descriptorHandler(
        tag,
        (request) async => http.StreamedResponse(
          Stream.value(const []),
          302,
          headers: {'location': 'https://['},
        ),
      );

      final second = await source.check(family: de1, channel: stable);

      expect(second.status, FirmwareReleaseCheckStatus.unavailable);
      expect(second.issue, FirmwareReleaseCheckIssue.sourceUnavailable);
      expect(second.candidate, isNull);
      expect(second.isStale, isTrue);
      expect(second.lastKnown!.status, FirmwareReleaseCheckStatus.available);
      expect(second.lastKnown!.identity!.releaseTag, tag);
      expect(
        second.lastKnown!.identity!.descriptorSha256,
        first.candidate!.descriptorSha256,
      );
      expect(second.detail, isNot(contains('https://[')));
    });
  });

  group('durable last known evidence', () {
    late Directory root;
    late File evidenceFile;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('firmware-release-evidence');
      evidenceFile = File('${root.path}/$firmwareReleaseEvidenceFileName');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    FirmwareReleaseEvidenceFileStore store() =>
        FirmwareReleaseEvidenceFileStore(
          file: evidenceFile,
          repository: firmwareReleaseRepository,
        );

    test(
      'a restarted source attaches its durable evidence as stale only',
      () async {
        var now = DateTime.utc(2030, 1, 1, 12);
        final github = _GitHub(pageSize: 2)
          ..page(1, [_release(20001, 'de1-stable-v1.2.3')]);

        final fresh = await withClock(
          Clock(() => now),
          () => github
              .source(evidenceStore: store())
              .check(family: de1, channel: stable),
        );
        expect(fresh.status, FirmwareReleaseCheckStatus.available);
        expect(fresh.lastKnown, isNull);
        final descriptorRequests = github.descriptorRequests.length;

        now = now.add(const Duration(hours: 3));
        github.pageHandler(
          1,
          (_) async => http.StreamedResponse(Stream.value(const []), 500),
        );

        final failed = await withClock(
          Clock(() => now),
          () => github
              .source(evidenceStore: store())
              .check(family: de1, channel: stable),
        );

        expect(failed.status, FirmwareReleaseCheckStatus.unavailable);
        expect(failed.candidate, isNull);
        expect(failed.checkedAt, isNull);
        expect(failed.isComplete, isFalse);
        expect(failed.isStale, isTrue);
        expect(failed.lastKnown!.status, FirmwareReleaseCheckStatus.available);
        expect(failed.lastKnown!.identity!.releaseTag, 'de1-stable-v1.2.3');
        expect(
          failed.lastKnown!.checkedAt,
          now.subtract(const Duration(hours: 3)),
          reason: 'the original observation time, not the failure time',
        );
        expect(failed.lastKnown!.age, const Duration(hours: 3));
        expect(
          github.descriptorRequests,
          hasLength(descriptorRequests),
          reason: 'restored evidence never asks for an asset',
        );
      },
    );

    test('a fresh empty answer supersedes its own stream only', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 3)
        ..page(1, [
          _release(20101, 'de1-stable-v1.2.3'),
          _release(20102, 'de1-nightly-v1.3.0-1'),
        ]);

      await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );
      await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: nightly),
      );

      now = now.add(const Duration(hours: 1));
      github.page(1, [_release(20102, 'de1-nightly-v1.3.0-1')]);
      final empty = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );
      expect(empty.status, FirmwareReleaseCheckStatus.nonePublished);

      now = now.add(const Duration(minutes: 30));
      github.pageHandler(
        1,
        (_) async => http.StreamedResponse(Stream.value(const []), 500),
      );
      final stableStale = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );
      final nightlyStale = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: nightly),
      );

      expect(
        stableStale.lastKnown!.status,
        FirmwareReleaseCheckStatus.nonePublished,
      );
      expect(stableStale.lastKnown!.identity, isNull);
      expect(stableStale.lastKnown!.checkedAt, DateTime.utc(2030, 1, 1, 13));
      expect(
        nightlyStale.lastKnown!.status,
        FirmwareReleaseCheckStatus.available,
      );
      expect(
        nightlyStale.lastKnown!.identity!.releaseTag,
        'de1-nightly-v1.3.0-1',
      );
      expect(nightlyStale.lastKnown!.checkedAt, DateTime.utc(2030, 1, 1, 12));
      expect(
        nightlyStale.lastKnown!.age,
        const Duration(hours: 1, minutes: 30),
      );
    });

    test('a limited or malformed check keeps only stale evidence', () async {
      final now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(20201, 'de1-stable-v1.2.3')]);
      await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      github.pageRaw(1, '{not json');
      final malformed = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );
      expect(malformed.status, FirmwareReleaseCheckStatus.incomplete);
      expect(malformed.issue, FirmwareReleaseCheckIssue.pageMalformed);
      expect(malformed.candidate, isNull);
      expect(malformed.lastKnown!.identity!.releaseTag, 'de1-stable-v1.2.3');

      github.page(1, [_release(20201, 'de1-stable-v1.2.3')]);
      final oversized = await withClock(
        Clock(() => now),
        () => github
            .source(
              evidenceStore: store(),
              limits: const FirmwareReleaseSourceLimits(
                pageSize: 2,
                maxPageBytes: 64,
              ),
            )
            .check(family: de1, channel: stable),
      );
      expect(oversized.status, FirmwareReleaseCheckStatus.incomplete);
      expect(oversized.issue, FirmwareReleaseCheckIssue.responseTooLarge);
      expect(oversized.candidate, isNull);
      expect(oversized.lastKnown!.identity!.releaseTag, 'de1-stable-v1.2.3');

      github.page(1, [_release(20201, 'de1-stable-v1.2.3')]);
      final rateLimited = await withClock(Clock(() => now), () async {
        github.failPage(1, http.StreamedResponse(Stream.value(const []), 429));
        return github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable);
      });
      expect(rateLimited.status, FirmwareReleaseCheckStatus.unavailable);
      expect(rateLimited.issue, FirmwareReleaseCheckIssue.rateLimited);
      expect(rateLimited.candidate, isNull);
      expect(rateLimited.lastKnown!.identity!.releaseTag, 'de1-stable-v1.2.3');
    });

    test('a stale answer never supplies a revalidation validator', () async {
      final now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(20301, 'de1-stable-v1.2.3')]);
      await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      github.pageHandler(
        1,
        (_) async => http.StreamedResponse(Stream.value(const []), 500),
      );
      final failed = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );
      expect(failed.lastKnown, isNotNull);

      github.page(1, [_release(20301, 'de1-stable-v1.2.3')]);
      final recovered = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      expect(recovered.status, FirmwareReleaseCheckStatus.available);
      expect(recovered.lastKnown, isNull);
      expect(recovered.age, Duration.zero);
      expect(
        github.pageRequests.last.headers['If-None-Match'],
        isNull,
        reason: 'only the page cache may revalidate, never stale evidence',
      );
      expect(github.descriptorRequests.last.headers['If-None-Match'], isNull);
    });

    test('a rolled back clock does not offer its durable evidence', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(20401, 'de1-stable-v1.2.3')]);
      await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      now = now.subtract(const Duration(hours: 6));
      github.pageHandler(
        1,
        (_) async => http.StreamedResponse(Stream.value(const []), 500),
      );
      final failed = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      expect(failed.lastKnown, isNull);
      expect(failed.isStale, isFalse);

      now = DateTime.utc(2030, 1, 1, 13);
      final caughtUp = await withClock(
        Clock(() => now),
        () => github
            .source(evidenceStore: store())
            .check(family: de1, channel: stable),
      );

      expect(
        caughtUp.lastKnown!.checkedAt,
        DateTime.utc(2030, 1, 1, 12),
        reason: 'the observation time is never rewritten',
      );
      expect(caughtUp.lastKnown!.age, const Duration(hours: 1));
    });

    test('a persistence failure never downgrades a fresh answer', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(20501, 'de1-stable-v1.2.3')]);

      final check = await github
          .source(evidenceStore: _ThrowingEvidenceStore())
          .check(family: de1, channel: stable);

      expect(check.status, FirmwareReleaseCheckStatus.available);
      expect(check.candidate!.releaseTag, 'de1-stable-v1.2.3');
      expect(check.lastKnown, isNull);
      expect(check.checkedAt, isNotNull);
    });

    test('refuses restored evidence it cannot prove', () async {
      final github = _GitHub(pageSize: 2)
        ..page(1, [_release(20601, 'de1-stable-v1.2.3')]);
      final candidate = FirmwareReleaseEvidenceIdentity(
        repository: firmwareReleaseRepository,
        releaseId: 20601,
        releaseTag: 'de1-stable-v1.2.3',
        releaseVersion: FirmwareReleaseVersion.parse('1.2.3'),
        isPrerelease: false,
        descriptorAssetId: 206011,
        descriptorByteLength: 512,
        descriptorSha256: fixtureImageSha256,
        archiveAssetId: 206012,
        archiveByteLength: fixtureArchiveByteLength,
        archiveSha256: fixtureArchiveSha256,
      );
      final refused = <String, FirmwareReleaseEvidence>{
        'another stream': FirmwareReleaseEvidence(
          family: bengle,
          channel: stable,
          status: FirmwareReleaseCheckStatus.available,
          checkedAt: DateTime.utc(2030, 1, 1, 11),
          identity: candidate,
        ),
        'an uncompleted status': FirmwareReleaseEvidence(
          family: de1,
          channel: stable,
          status: FirmwareReleaseCheckStatus.incomplete,
          checkedAt: DateTime.utc(2030, 1, 1, 11),
          identity: null,
        ),
        'a status and identity that disagree': FirmwareReleaseEvidence(
          family: de1,
          channel: stable,
          status: FirmwareReleaseCheckStatus.available,
          checkedAt: DateTime.utc(2030, 1, 1, 11),
          identity: null,
        ),
      };

      github.pageHandler(
        1,
        (_) async => http.StreamedResponse(Stream.value(const []), 500),
      );
      for (final entry in refused.entries) {
        final check = await github
            .source(evidenceStore: _FakeEvidenceStore(entry.value))
            .check(family: de1, channel: stable);

        expect(check.lastKnown, isNull, reason: entry.key);
        expect(check.candidate, isNull, reason: entry.key);
        expect(check.isComplete, isFalse, reason: entry.key);
      }

      final accepted = await github
          .source(
            evidenceStore: _FakeEvidenceStore(
              FirmwareReleaseEvidence(
                family: de1,
                channel: stable,
                status: FirmwareReleaseCheckStatus.available,
                checkedAt: DateTime.utc(2030, 1, 1, 11),
                identity: candidate,
              ),
            ),
          )
          .check(family: de1, channel: stable);
      expect(accepted.lastKnown!.identity, candidate);
      expect(accepted.candidate, isNull);
    });

    test('keeps four streams apart across a restarted source', () async {
      var now = DateTime.utc(2030, 1, 1, 12);
      final github = _GitHub(pageSize: 4)
        ..page(1, [
          _release(20701, 'de1-stable-v1.2.3'),
          _release(20702, 'de1-nightly-v1.3.0-1'),
          _release(20703, 'bengle-stable-v0.9.0'),
          _release(20704, 'bengle-nightly-v1.0.0-1'),
        ]);

      final tags = <String, String>{};
      final observedAt = <String, DateTime>{};
      for (final (family, channel) in _streams) {
        final check = await withClock(
          Clock(() => now),
          () => github
              .source(evidenceStore: store())
              .check(family: family, channel: channel),
        );
        expect(check.status, FirmwareReleaseCheckStatus.available);
        final key = '${family.wireName}/${channel.wireName}';
        tags[key] = check.candidate!.releaseTag;
        observedAt[key] = now;
        now = now.add(const Duration(minutes: 7));
      }

      github.pageHandler(
        1,
        (_) async => http.StreamedResponse(Stream.value(const []), 500),
      );
      for (final (family, channel) in _streams) {
        final key = '${family.wireName}/${channel.wireName}';
        final failed = await withClock(
          Clock(() => now),
          () => github
              .source(evidenceStore: store())
              .check(family: family, channel: channel),
        );

        expect(failed.lastKnown!.identity!.releaseTag, tags[key], reason: key);
        expect(
          failed.lastKnown!.checkedAt.isAtSameMomentAs(observedAt[key]!),
          isTrue,
          reason: '$key keeps its own observation time',
        );
        expect(
          failed.lastKnown!.age,
          now.difference(observedAt[key]!),
          reason: '$key ages from its own observation time',
        );
      }
    });
  });
}

const List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> _streams = [
  (de1, stable),
  (de1, nightly),
  (bengle, stable),
  (bengle, nightly),
];

const String _identityTag = 'de1-stable-v1.2.3';
const int _stableReleaseId = 16001;
const int _stableDescriptorId = 160011;
const String _firstDescriptorEtag = '"descriptor-first"';
const String _secondDescriptorEtag = '"descriptor-second"';

final List<int> _firstDescriptor = _descriptorBytes(_identityTag, build: 1358);
final List<int> _secondDescriptor = _descriptorBytes(_identityTag, build: 1359);

/// The two independent descriptor identities a listing can change while the
/// download URL stays the same.
const List<_DescriptorIdentityChange> _descriptorIdentityChanges = [
  _DescriptorIdentityChange(
    'release id',
    releaseId: _stableReleaseId + 1,
    descriptorId: _stableDescriptorId,
  ),
  _DescriptorIdentityChange(
    'descriptor asset id',
    releaseId: _stableReleaseId,
    descriptorId: _stableDescriptorId + 1,
  ),
];

final class _DescriptorIdentityChange {
  const _DescriptorIdentityChange(
    this.name, {
    required this.releaseId,
    required this.descriptorId,
  });

  final String name;
  final int releaseId;
  final int descriptorId;
}

List<int> _descriptorBytes(String tag, {required int build}) =>
    utf8.encode(jsonEncode(_descriptorWithBuild(tag, build)));

Map<String, Object?> _descriptorWithBuild(String tag, int build) {
  final descriptor = _descriptor(tag);
  final manifest = descriptor['manifest']! as Map<String, Object?>;
  final artifact =
      (manifest['artifacts']! as List<Object?>).single as Map<String, Object?>;
  artifact['build'] = build;
  artifact['versionLabel'] = '$build';
  return descriptor;
}

Map<String, Object?> _identityListing({
  required int releaseId,
  required int descriptorId,
  required int descriptorSize,
}) => _release(
  releaseId,
  _identityTag,
  assets: [
    {
      'id': descriptorId,
      'name': 'firmware-$_identityTag.json',
      'size': descriptorSize,
      'browser_download_url':
          '$downloadBase/$_identityTag/firmware-$_identityTag.json',
    },
    {
      'id': descriptorId + 1,
      'name': 'firmware-$_identityTag.zip',
      'size': fixtureArchiveByteLength,
      'browser_download_url':
          '$downloadBase/$_identityTag/firmware-$_identityTag.zip',
    },
  ],
);

/// Serves one fresh listing on every request, so a changed listing is never
/// answered from the page cache's automatic 304.
_Handler _listing(Map<String, Object?> Function() release) =>
    (request) async => http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode([release()]))),
      200,
    );

Map<String, Object?> _release(
  int id,
  String tag, {
  bool draft = false,
  bool? prerelease,
  List<Map<String, Object?>>? assets,
}) {
  final isPrerelease = prerelease ?? FirmwareReleaseTag.parse(tag).isPrerelease;
  return {
    'id': id,
    'tag_name': tag,
    'draft': draft,
    'prerelease': isPrerelease,
    'assets': assets ?? _assets(id, tag),
  };
}

List<Map<String, Object?>> _assets(
  int id,
  String tag, {
  int archiveSize = fixtureArchiveByteLength,
  int? descriptorSize,
  List<String> extra = const [],
}) => [
  {
    'id': id * 10 + 1,
    'name': 'firmware-$tag.json',
    'size': descriptorSize ?? _defaultDescriptorSize(tag),
    'browser_download_url': '$downloadBase/$tag/firmware-$tag.json',
  },
  {
    'id': id * 10 + 2,
    'name': 'firmware-$tag.zip',
    'size': archiveSize,
    'browser_download_url': '$downloadBase/$tag/firmware-$tag.zip',
  },
  for (final name in extra)
    {
      'id': id * 10 + 9,
      'name': name,
      'size': 1,
      'browser_download_url': '$downloadBase/$tag/$name',
    },
];

Map<String, Object?> _descriptor(
  String tag, {
  Map<String, Object?> patch = const {},
}) {
  final parsed = FirmwareReleaseTag.parse(tag);
  return {
    ...validDescriptorJson(
      family: parsed.family.wireName,
      channel: parsed.channel.wireName,
      releaseVersion: parsed.releaseVersion.toString(),
    ),
    ...patch,
  };
}

int _defaultDescriptorSize(String tag) {
  try {
    return utf8.encode(jsonEncode(_descriptor(tag))).length;
  } on FirmwareReleaseFormatException {
    return 512;
  }
}

Object? _nested(int depth) {
  Object? node = 'leaf';
  for (var index = 0; index < depth; index++) {
    node = [node];
  }
  return node;
}

typedef _Handler = Future<http.StreamedResponse> Function(
  http.BaseRequest request,
);

final class _Chunks {
  _Chunks({required this.count, required this.size});

  final int count;
  final int size;
  int emitted = 0;

  Stream<List<int>> call() async* {
    for (var index = 0; index < count; index++) {
      emitted++;
      yield List<int>.filled(size, 0x20);
    }
  }
}

_Chunks _chunks({required int count, required int size}) =>
    _Chunks(count: count, size: size);

/// A controlled GitHub API and release-asset fake.
///
/// It serves paginated release lists with ETags and per-tag descriptors, and
/// records every request so scans, revalidation and credentials stay provable.
final class _GitHub {
  _GitHub({required this.pageSize});

  final int pageSize;
  final requests = <http.BaseRequest>[];
  final pageRequests = <http.BaseRequest>[];
  final descriptorRequests = <http.BaseRequest>[];

  final _pages = <int, List<Map<String, Object?>>>{};
  final _pageRaw = <int, String>{};
  final _pageStreams = <int, Stream<List<int>>>{};
  final _pageHandlers = <int, _Handler>{};
  final _descriptors = <String, Map<String, Object?>>{};
  final _descriptorHandlers = <String, _Handler>{};
  _Handler? _other;

  void page(int number, List<Map<String, Object?>> releases) {
    _pages[number] = releases;
    _pageRaw.remove(number);
    _pageStreams.remove(number);
    _pageHandlers.remove(number);
  }

  void pageRaw(int number, String body) {
    _pageRaw[number] = body;
    _pages.remove(number);
    _pageStreams.remove(number);
    _pageHandlers.remove(number);
  }

  void pageStream(int number, _Chunks chunks) {
    _pageStreams[number] = chunks();
    _pages.remove(number);
    _pageRaw.remove(number);
    _pageHandlers.remove(number);
  }

  void pageHandler(int number, _Handler handler) {
    _pageHandlers[number] = handler;
    _pages.remove(number);
    _pageRaw.remove(number);
    _pageStreams.remove(number);
  }

  void otherHandler(_Handler handler) => _other = handler;

  void failPage(int number, http.StreamedResponse response) {
    pageHandler(number, (_) async => response);
  }

  void descriptor(String tag, Map<String, Object?> patch) {
    descriptorJson(tag, _descriptor(tag, patch: patch));
  }

  void descriptorJson(String tag, Map<String, Object?> descriptor) {
    _descriptors[tag] = descriptor;
    _descriptorHandlers.remove(tag);
  }

  void descriptorHandler(String tag, _Handler handler) {
    _descriptorHandlers[tag] = handler;
    _descriptors.remove(tag);
  }

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request);
    final url = request.url;
    if (url.host == 'api.github.com' && url.path.endsWith('/releases')) {
      pageRequests.add(request);
      final number = int.parse(url.queryParameters['page']!);
      final requestedPerPage =
          int.tryParse(url.queryParameters['per_page'] ?? '') ?? pageSize;
      final handler = _pageHandlers[number];
      if (handler != null) return handler(request);
      final stream = _pageStreams[number];
      if (stream != null) {
        return http.StreamedResponse(stream, 200, contentLength: null);
      }
      final etag = '"page-$number"';
      if (request.headers['If-None-Match'] == etag) {
        return http.StreamedResponse(
          Stream.value(const []),
          304,
          headers: {'etag': etag},
        );
      }
      final next =
          _pages.containsKey(number + 1) || _pageRaw.containsKey(number + 1)
          ? '<https://api.github.com/repositories/157751747/releases'
                '?per_page=$requestedPerPage&page=${number + 1}>; rel="next"'
          : null;
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            _pageRaw[number] ?? jsonEncode(_pages[number] ?? const []),
          ),
        ),
        200,
        headers: {'etag': etag, 'link': ?next},
      );
    }
    if (url.pathSegments.length == 6 &&
        url.pathSegments[2] == 'releases' &&
        url.pathSegments[3] == 'download') {
      descriptorRequests.add(request);
      final tag = url.pathSegments[4];
      final handler = _descriptorHandlers[tag];
      if (handler != null) return handler(request);
      final descriptor = _descriptors[tag] ?? _descriptor(tag);
      final etag = '"descriptor-$tag"';
      if (request.headers['If-None-Match'] == etag) {
        return http.StreamedResponse(
          Stream.value(const []),
          304,
          headers: {'etag': etag},
        );
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(descriptor))),
        200,
        headers: {'etag': etag},
      );
    }
    final other = _other;
    if (other != null) return other(request);
    return http.StreamedResponse(Stream.value(const []), 404);
  });

  FirmwareReleaseProvider source({
    FirmwareReleaseMetadataCache? cache,
    FirmwareReleaseSourceLimits? limits,
    GithubRateLimit? rateLimit,
    DateTime Function()? now,
    FirmwareReleaseEvidenceStore? evidenceStore,
  }) {
    return FirmwareReleaseProvider(
      client: client,
      cache: cache ?? FirmwareReleaseMetadataCache(),
      limits: limits ?? FirmwareReleaseSourceLimits(pageSize: pageSize),
      rateLimit: rateLimit ?? GithubRateLimit(now: now ?? clock.now),
      imageFormatProfiles: provisionalImageFormatProfiles,
      evidenceStore: evidenceStore,
    );
  }
}

final class _FakeEvidenceStore implements FirmwareReleaseEvidenceStore {
  _FakeEvidenceStore(this.evidence);

  final FirmwareReleaseEvidence? evidence;

  @override
  Future<FirmwareReleaseEvidence?> restore({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async => evidence;

  @override
  Future<bool> record(FirmwareReleaseEvidence evidence) async => true;
}

final class _ThrowingEvidenceStore implements FirmwareReleaseEvidenceStore {
  @override
  Future<FirmwareReleaseEvidence?> restore({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async => throw StateError('evidence store unavailable');

  @override
  Future<bool> record(FirmwareReleaseEvidence evidence) async =>
      throw StateError('evidence store unavailable');
}
