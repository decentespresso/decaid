import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/firmware/bundled_firmware_catalog.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/webserver/firmware_handler.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:yaml/yaml.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../unit/services/firmware/release_fixtures.dart';

const String _checkPath = '/api/v1/machine/firmware/check';
const String _candidateRepository = 'decentespresso/decent-firmware';
final DateTime _checkedAt = DateTime.utc(2026, 3, 4, 5, 6, 7);
final DateTime _retryAt = DateTime.utc(2026, 3, 4, 5, 7, 7);
final DateTime _staleCheckedAt = DateTime.utc(2026, 3, 4, 4, 0, 0);

const String _descriptorSha256 =
    '1111111111111111111111111111111111111111111111111111111111111111';

final class _CheckDe1 extends MockDe1 {
  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1358',
    model: 'DE1Pro',
    serialNumber: 'check-route-test',
    groupHeadControllerPresent: false,
    extra: const {},
  );
}

final class _Discovery {
  _Discovery([this._onCheck]);

  final Future<FirmwareReleaseCheck> Function(
    FirmwareReleaseFamily family,
    FirmwareReleaseChannel channel,
  )?
  _onCheck;

  final List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> calls = [];

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    calls.add((family, channel));
    final onCheck = _onCheck;
    if (onCheck == null) {
      throw StateError('discovery must not be called for this request');
    }
    return onCheck(family, channel);
  }
}

final class _Harness {
  _Harness({
    required this.server,
    required this.controller,
    required this.discovery,
    required this.handler,
  });

  final HttpServer server;
  final De1Controller controller;
  final _Discovery discovery;
  final Handler handler;
  final http.Client client = http.Client();

  Uri get checkUrl => Uri.parse('http://127.0.0.1:${server.port}$_checkPath');

  Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<_RestResponse> check(Object? body) async {
    final response = await client.post(
      checkUrl,
      headers: {'content-type': 'application/json'},
      body: body is String ? body : jsonEncode(body),
    );
    return _RestResponse(response);
  }

  Future<void> close() async {
    client.close();
    await server.close(force: true);
    controller.dispose();
  }
}

final class _RestResponse {
  _RestResponse(this._response);

  final http.Response _response;

  int get statusCode => _response.statusCode;

  String get text => _response.body;

  Map<String, dynamic> get json =>
      jsonDecode(_response.body) as Map<String, dynamic>;

  Object? operator [](String key) => json[key];
}

Future<_Harness> _harness({
  _Discovery? discovery,
  bool installDiscovery = true,
  bool connectMachine = true,
  int maxManagedBodyBytes = 64 * 1024,
  Duration managedBodyReadTimeout = const Duration(seconds: 5),
}) async {
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final controller = De1Controller(controller: devices);
  if (connectMachine) await controller.connectToDe1(_CheckDe1());
  final app = Router().plus;
  final resolved = discovery ?? _Discovery();
  FirmwareHandler(
    controller: controller,
    catalog: BundledFirmwareCatalog(bundle: rootBundle),
    discovery: installDiscovery ? resolved.check : null,
    maxManagedBodyBytes: maxManagedBodyBytes,
    managedBodyReadTimeout: managedBodyReadTimeout,
  ).addRoutes(app);
  final server = await shelf_io.serve(
    app.call,
    InternetAddress.loopbackIPv4,
    0,
  );
  return _Harness(
    server: server,
    controller: controller,
    discovery: resolved,
    handler: app.call,
  );
}

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  _Discovery? discovery,
  bool installDiscovery = true,
  bool connectMachine = true,
  int maxManagedBodyBytes = 64 * 1024,
  Duration managedBodyReadTimeout = const Duration(seconds: 5),
}) async {
  final harness = await _harness(
    discovery: discovery,
    installDiscovery: installDiscovery,
    connectMachine: connectMachine,
    maxManagedBodyBytes: maxManagedBodyBytes,
    managedBodyReadTimeout: managedBodyReadTimeout,
  );
  try {
    await body(harness);
  } finally {
    await harness.close();
  }
}

Future<Map<String, dynamic>> _checkBody({
  _Discovery? discovery,
  bool installDiscovery = true,
  bool connectMachine = true,
}) async {
  Map<String, dynamic>? captured;
  await _withHarness(
    (harness) async {
      final response = await harness.check({'machineFamily': 'de1'});
      expect(response.statusCode, 200, reason: response.text);
      captured = response.json;
    },
    discovery: discovery,
    installDiscovery: installDiscovery,
    connectMachine: connectMachine,
  );
  return captured!;
}

Map<String, dynamic> _withoutKey(Map<String, dynamic> body, String key) =>
    {...body}..remove(key);

Matcher _containsNo(Object? needle) => isNot(contains(needle));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HttpOverrides.global = null;
  });

  group('strict check request', () {
    const invalidBodies = <String, Object?>{
      'invalid json': '{not json',
      'json array': '[]',
      'json scalar': '"de1"',
      'empty object': <String, Object?>{},
      'null machineFamily': <String, Object?>{'machineFamily': null},
      'numeric machineFamily': <String, Object?>{'machineFamily': 1},
      'empty machineFamily': <String, Object?>{'machineFamily': ''},
      'upper-case machineFamily': <String, Object?>{'machineFamily': 'DE1'},
      'unknown machineFamily': <String, Object?>{'machineFamily': 'decent'},
      'explicit null channel': <String, Object?>{
        'machineFamily': 'de1',
        'channel': null,
      },
      'numeric channel': <String, Object?>{
        'machineFamily': 'de1',
        'channel': 2,
      },
      'unknown channel': <String, Object?>{
        'machineFamily': 'de1',
        'channel': 'beta',
      },
      'channel only': <String, Object?>{'channel': 'stable'},
      'unknown field': <String, Object?>{
        'machineFamily': 'de1',
        'channel': 'stable',
        'install': true,
      },
      'nested machine object': <String, Object?>{
        'machineFamily': 'de1',
        'machine': <String, Object?>{'model': 'DE1Pro'},
      },
    };

    for (final entry in invalidBodies.entries) {
      test('rejects ${entry.key} before discovery runs', () async {
        await _withHarness((harness) async {
          final response = await harness.check(entry.value);

          expect(response.statusCode, 400, reason: response.text);
          expect(response['error'], 'invalid_request');
          expect(response['message'], isA<String>());
          expect(harness.discovery.calls, isEmpty);
        });
      });
    }

    test('rejects an oversized body before discovery runs', () async {
      await _withHarness(maxManagedBodyBytes: 32, (harness) async {
        final response = await harness.check({
          'machineFamily': 'de1',
          'channel': 'stable',
          'padding': 'x' * 64,
        });

        expect(response.statusCode, 413, reason: response.text);
        expect(response['error'], 'payload_too_large');
        expect(harness.discovery.calls, isEmpty);
      });
    });

    test('rejects a stalled body before discovery runs', () async {
      final harness = await _harness(
        managedBodyReadTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(harness.close);
      final body = StreamController<List<int>>();
      addTearDown(body.close);

      final response = await harness.handler(
        Request(
          'POST',
          harness.checkUrl,
          headers: {'content-type': 'application/json'},
          body: body.stream,
        ),
      );

      expect(response.statusCode, 408);
      expect(
        jsonDecode(await response.readAsString()),
        containsPair('error', 'request_timeout'),
      );
      expect(harness.discovery.calls, isEmpty);
    });

    test('accepts the bounded release source as its seam', () {
      final discovery = FirmwareReleaseProvider(client: http.Client());
      final FirmwareReleaseDiscovery seam = discovery.check;

      expect(seam, isNotNull);
    });
  });

  group('stream selection', () {
    test('defaults a missing channel to stable for both families', () async {
      for (final family in ['de1', 'bengle']) {
        await _withHarness(
          discovery: _Discovery(
            (requestedFamily, channel) async => FirmwareReleaseCheck(
              family: requestedFamily,
              channel: channel,
              status: FirmwareReleaseCheckStatus.nonePublished,
              checkedAt: _checkedAt,
              age: Duration.zero,
            ),
          ),
          (harness) async {
            final response = await harness.check({'machineFamily': family});

            expect(response.statusCode, 200, reason: response.text);
            expect(harness.discovery.calls.single.$1.wireName, family);
            expect(harness.discovery.calls.single.$2.wireName, 'stable');
            expect(response['stream'], {
              'machineFamily': family,
              'channel': 'stable',
            });
          },
        );
      }
    });

    test('never substitutes one channel for another', () async {
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.nonePublished,
            checkedAt: _checkedAt,
            age: Duration.zero,
          ),
        ),
        (harness) async {
          for (final channel in ['stable', 'nightly']) {
            final response = await harness.check({
              'machineFamily': 'de1',
              'channel': channel,
            });

            expect(response.statusCode, 200, reason: response.text);
            expect(response['stream'], {
              'machineFamily': 'de1',
              'channel': channel,
            });
          }

          expect(harness.discovery.calls.map((call) => call.$2.wireName), [
            'stable',
            'nightly',
          ]);
        },
      );
    });
  });

  group('metadata projection', () {
    test('reports an available candidate identity without URLs', () async {
      final candidate = _candidate();
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.available,
            candidate: candidate,
            checkedAt: _checkedAt,
            age: Duration.zero,
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'de1'});

          expect(response.statusCode, 200, reason: response.text);
          expect(response['metadataOnly'], isTrue);
          expect(response['stream'], {
            'machineFamily': 'de1',
            'channel': 'stable',
          });
          expect(response['status'], 'available');
          expect(response['reason'], isNull);
          expect(response['checkedAt'], '2026-03-04T05:06:07.000Z');
          expect(response['retryAt'], isNull);
          expect(response['staleEvidence'], isNull);
          expect(response['candidate'], {
            'repository': _candidateRepository,
            'releaseId': 4242,
            'releaseTag': 'de1-stable-v1.2.3',
            'releaseVersion': '1.2.3',
            'machineFamily': 'de1',
            'channel': 'stable',
            'isPrerelease': false,
            'descriptorAssetId': 11,
            'descriptorByteLength': 640,
            'descriptorSha256': _descriptorSha256,
            'archiveAssetId': 12,
            'archiveByteLength': fixtureArchiveByteLength,
            'archiveSha256': fixtureArchiveSha256,
          });
          expect(response.text, _containsNo(candidate.archiveUrl.toString()));
          expect(
            response.text,
            _containsNo(candidate.descriptorUrl.toString()),
          );
          expect(response.text, _containsNo('githubusercontent'));
          expect(response.text, _containsNo('installable'));
          expect(response.text, _containsNo('updateAvailable'));
        },
      );
    });

    test('reports a complete empty stream without a candidate', () async {
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.nonePublished,
            checkedAt: _checkedAt,
            age: Duration.zero,
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'bengle'});

          expect(response['status'], 'none_published');
          expect(response['reason'], isNull);
          expect(response['checkedAt'], '2026-03-04T05:06:07.000Z');
          expect(response['candidate'], isNull);
          expect(response['staleEvidence'], isNull);
        },
      );
    });

    test(
      'reports a rate limit with its retry time and no remote detail',
      () async {
        await _withHarness(
          discovery: _Discovery(
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.unavailable,
              issue: FirmwareReleaseCheckIssue.rateLimited,
              detail:
                  'release listing was rate limited (HTTP 403) for '
                  'https://api.github.com/repos/$_candidateRepository/releases',
              retryAt: _retryAt,
            ),
          ),
          (harness) async {
            final response = await harness.check({'machineFamily': 'de1'});

            expect(response['status'], 'unavailable');
            expect(response['reason'], 'rate_limited');
            expect(response['retryAt'], '2026-03-04T05:07:07.000Z');
            expect(response['checkedAt'], isNull);
            expect(response['candidate'], isNull);
            expect(response.text, _containsNo('api.github.com'));
            expect(response.text, _containsNo('HTTP 403'));
          },
        );
      },
    );

    test('reports an incomplete scan as indeterminate', () async {
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.incomplete,
            issue: FirmwareReleaseCheckIssue.pageBudgetExhausted,
            detail:
                'release listing has more pages than the scan budget allows',
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'de1'});

          expect(response['status'], 'incomplete');
          expect(response['reason'], 'page_budget_exhausted');
          expect(response['checkedAt'], isNull);
          expect(response['candidate'], isNull);
          expect(response.text, _containsNo('scan budget'));
        },
      );
    });

    test('reports a malformed newest release as a failure', () async {
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.failed,
            issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
            detail:
                'release "de1-stable-v1.2.3" descriptor rejected: '
                'invalid_release_tag',
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'de1'});

          expect(response['status'], 'failed');
          expect(response['reason'], 'selected_release_malformed');
          expect(response['candidate'], isNull);
          expect(response.text, _containsNo('invalid_release_tag'));
        },
      );
    });

    test('reports an unconfigured source as unavailable', () async {
      await _withHarness(installDiscovery: false, connectMachine: false, (
        harness,
      ) async {
        final response = await harness.check({'machineFamily': 'de1'});

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'unavailable');
        expect(response['reason'], 'discovery_unconfigured');
        expect(response['checkedAt'], isNull);
        expect(response['retryAt'], isNull);
        expect(response['candidate'], isNull);
        expect(response['staleEvidence'], isNull);
      });
    });

    test('redacts a failing discovery source', () async {
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => throw StateError(
            'socket failed for https://api.github.com/repos/'
            '$_candidateRepository/releases',
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'de1'});

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'unavailable');
          expect(response['reason'], 'discovery_failed');
          expect(response.text, _containsNo('socket failed'));
          expect(response.text, _containsNo('api.github.com'));
        },
      );
    });

    test('keeps stale evidence separate from the current result', () async {
      final candidate = _candidate();
      await _withHarness(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.incomplete,
            issue: FirmwareReleaseCheckIssue.timedOut,
            lastKnown: FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.available,
              identity: candidate.identity,
              checkedAt: _staleCheckedAt,
              age: const Duration(minutes: 90),
            ),
          ),
        ),
        (harness) async {
          final response = await harness.check({'machineFamily': 'de1'});

          expect(response['status'], 'incomplete');
          expect(response['reason'], 'timed_out');
          expect(response['candidate'], isNull);
          expect(response['checkedAt'], isNull);
          final stale = response['staleEvidence']! as Map<String, dynamic>;
          expect(stale['status'], 'available');
          expect(stale['checkedAt'], '2026-03-04T04:00:00.000Z');
          expect(stale['ageSeconds'], 90 * 60);
          expect(
            (stale['candidate']! as Map<String, dynamic>)['releaseTag'],
            candidate.releaseTag,
          );
          expect(response.text, _containsNo(candidate.archiveUrl.toString()));
        },
      );
    });

    test('keeps every provider distinction observable', () async {
      final observed = <String>{};
      final checks =
          <
            Future<FirmwareReleaseCheck> Function(
              FirmwareReleaseFamily,
              FirmwareReleaseChannel,
            )
          >[
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.available,
              candidate: _candidate(),
              checkedAt: _checkedAt,
              age: Duration.zero,
            ),
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.nonePublished,
              checkedAt: _checkedAt,
              age: Duration.zero,
            ),
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.incomplete,
              issue: FirmwareReleaseCheckIssue.pageMalformed,
            ),
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.unavailable,
              issue: FirmwareReleaseCheckIssue.sourceUnavailable,
            ),
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.unavailable,
              issue: FirmwareReleaseCheckIssue.rateLimited,
              retryAt: _retryAt,
            ),
            (family, channel) async => FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.failed,
              issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
            ),
          ];

      for (final check in checks) {
        await _withHarness(
          discovery: _Discovery((family, channel) => check(family, channel)),
          (harness) async {
            final response = await harness.check({'machineFamily': 'de1'});
            observed.add('${response['status']}/${response['reason']}');
          },
        );
      }

      expect(observed, {
        'available/null',
        'none_published/null',
        'incomplete/page_malformed',
        'unavailable/source_unavailable',
        'unavailable/rate_limited',
        'failed/selected_release_malformed',
      });
    });
  });

  group('existing firmware routes', () {
    test('serve the bundled catalog unchanged and run no check', () async {
      await _withHarness((harness) async {
        final response = await harness.client.get(
          harness.url('/api/v1/machine/firmware'),
        );
        final body = jsonDecode(response.body) as Map<String, dynamic>;

        expect(response.statusCode, 200, reason: response.body);
        expect(body.keys, containsAll(<String>['artifacts', 'operation']));
        expect(body, contains('recommendedArtifactId'));
        expect(body, contains('updateAvailable'));
        expect(body, contains('machine'));
        expect(body, isNot(contains('metadataOnly')));
        expect(body, isNot(contains('staleEvidence')));
        expect(harness.discovery.calls, isEmpty);
      });
    });

    test('keep raw upload and cancellation contracts', () async {
      await _withHarness((harness) async {
        final raw = await harness.client.post(
          harness.url('/api/v1/machine/firmware'),
          headers: {'content-type': 'application/octet-stream'},
          body: const <int>[],
        );
        expect(raw.statusCode, 400, reason: raw.body);

        final cancel = await harness.client.delete(
          harness.url('/api/v1/machine/firmware'),
        );
        expect(cancel.statusCode, 202, reason: cancel.body);
        expect(jsonDecode(cancel.body), {
          'operation': {'state': 'idle'},
        });
        expect(harness.discovery.calls, isEmpty);
      });
    });
  });

  group('openapi response bodies', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
    final schemas = (spec['components'] as YamlMap)['schemas'] as YamlMap;
    final check = schemas['FirmwareReleaseCheck'] as YamlMap;

    void expectDocumented(Map<String, dynamic> body, String scenario) {
      expect(
        _openApiValidates(body, check, schemas),
        isTrue,
        reason:
            '$scenario body violates FirmwareReleaseCheck: '
            '${jsonEncode(body)}',
      );
    }

    Future<FirmwareReleaseCheck> rateLimitedWith(
      FirmwareReleaseFamily family,
      FirmwareReleaseChannel channel,
      FirmwareReleaseLastKnown lastKnown,
    ) async => FirmwareReleaseCheck(
      family: family,
      channel: channel,
      status: FirmwareReleaseCheckStatus.unavailable,
      issue: FirmwareReleaseCheckIssue.rateLimited,
      retryAt: _retryAt,
      lastKnown: lastKnown,
    );

    test('accepts an available check with a candidate identity', () async {
      final body = await _checkBody(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.available,
            candidate: _candidate(),
            checkedAt: _checkedAt,
            age: Duration.zero,
          ),
        ),
      );

      expect(body['status'], 'available');
      expect(body['candidate'], isA<Map<String, dynamic>>());
      expectDocumented(body, 'available');
    });

    test('accepts a complete empty stream', () async {
      final body = await _checkBody(
        discovery: _Discovery(
          (family, channel) async => FirmwareReleaseCheck(
            family: family,
            channel: channel,
            status: FirmwareReleaseCheckStatus.nonePublished,
            checkedAt: _checkedAt,
            age: Duration.zero,
          ),
        ),
      );

      expect(body['status'], 'none_published');
      expect(body['candidate'], isNull);
      expect(body['reason'], isNull);
      expectDocumented(body, 'complete empty');
    });

    test('accepts the default unconfigured source', () async {
      final body = await _checkBody(
        installDiscovery: false,
        connectMachine: false,
      );

      expect(body['reason'], 'discovery_unconfigured');
      expect(body['checkedAt'], isNull);
      expect(body['retryAt'], isNull);
      expectDocumented(body, 'unconfigured');
    });

    test('accepts a rate limit with stale available evidence', () async {
      final body = await _checkBody(
        discovery: _Discovery(
          (family, channel) => rateLimitedWith(
            family,
            channel,
            FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.available,
              identity: _candidate().identity,
              checkedAt: _staleCheckedAt,
              age: const Duration(minutes: 90),
            ),
          ),
        ),
      );

      expect(body['reason'], 'rate_limited');
      expect(body['candidate'], isNull);
      final stale = body['staleEvidence']! as Map<String, dynamic>;
      expect(stale['status'], 'available');
      expect(stale['candidate'], isA<Map<String, dynamic>>());
      expectDocumented(body, 'rate limited with stale available');
    });

    test('accepts a rate limit with stale empty evidence', () async {
      final body = await _checkBody(
        discovery: _Discovery(
          (family, channel) => rateLimitedWith(
            family,
            channel,
            FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.nonePublished,
              identity: null,
              checkedAt: _staleCheckedAt,
              age: const Duration(minutes: 90),
            ),
          ),
        ),
      );

      final stale = body['staleEvidence']! as Map<String, dynamic>;
      expect(stale['status'], 'none_published');
      expect(stale['candidate'], isNull);
      expectDocumented(body, 'rate limited with stale empty');
    });

    test('rejects bodies the documented schema must refuse', () async {
      final valid = await _checkBody(
        discovery: _Discovery(
          (family, channel) => rateLimitedWith(
            family,
            channel,
            FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.available,
              identity: _candidate().identity,
              checkedAt: _staleCheckedAt,
              age: const Duration(minutes: 90),
            ),
          ),
        ),
      );
      expectDocumented(valid, 'rate limited with stale available');

      final candidate = valid['candidate'];
      expect(candidate, isNull);
      final stale = valid['staleEvidence']! as Map<String, dynamic>;
      final staleCandidate = stale['candidate']! as Map<String, dynamic>;

      final rejected = <String, Map<String, dynamic>>{
        'candidate as an array': {...valid, 'candidate': <Object?>[]},
        'candidate as a string': {...valid, 'candidate': 'de1-stable-v1.2.3'},
        'candidate missing a required field': {
          ...valid,
          'candidate': _withoutKey(staleCandidate, 'archiveSha256'),
        },
        'candidate with a mistyped field': {
          ...valid,
          'candidate': {...staleCandidate, 'releaseId': '4242'},
        },
        'candidate missing entirely': _withoutKey(valid, 'candidate'),
        'unknown reason code': {...valid, 'reason': 'remote_error_text'},
        'non-string reason': {...valid, 'reason': 7},
        'reason missing entirely': _withoutKey(valid, 'reason'),
        'unknown status': {...valid, 'status': 'up_to_date'},
        'stale evidence missing a required field': {
          ...valid,
          'staleEvidence': _withoutKey(stale, 'ageSeconds'),
        },
        'stale evidence with an unknown status': {
          ...valid,
          'staleEvidence': {...stale, 'status': 'incomplete'},
        },
        'stale candidate missing a required field': {
          ...valid,
          'staleEvidence': {
            ...stale,
            'candidate': _withoutKey(staleCandidate, 'releaseId'),
          },
        },
      };

      for (final entry in rejected.entries) {
        expect(
          _openApiValidates(entry.value, check, schemas),
          isFalse,
          reason: '${entry.key} must be rejected: ${jsonEncode(entry.value)}',
        );
      }
    });

    test('keeps the candidate identity and stale evidence non-nullable', () {
      expect(
        _openApiValidates(
          null,
          schemas['FirmwareReleaseCandidateIdentity'] as YamlMap,
          schemas,
        ),
        isFalse,
      );
      expect(
        _openApiValidates(
          null,
          schemas['FirmwareReleaseStaleEvidence'] as YamlMap,
          schemas,
        ),
        isFalse,
      );
    });

    test('documents each nullable response field as an explicit null', () {
      const nullableFields = <String, List<String>>{
        'FirmwareReleaseCheck': ['reason', 'candidate', 'staleEvidence'],
        'FirmwareReleaseStaleEvidence': ['candidate'],
      };

      for (final entry in nullableFields.entries) {
        final properties =
            (schemas[entry.key] as YamlMap)['properties'] as YamlMap;
        for (final field in entry.value) {
          final schema = properties[field] as YamlMap;
          final branches = schema['oneOf'] as YamlList?;
          expect(
            branches,
            isNotNull,
            reason: '${entry.key}.$field must declare a oneOf alternative',
          );
          expect(
            branches!.where((branch) => _isNullOnly(branch as YamlMap)).length,
            1,
            reason:
                '${entry.key}.$field needs exactly one null-only '
                'alternative, not a nullable wrapper without a type',
          );
        }
      }
    });
  });

  group('openapi document', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;

    test('documents the additive metadata-only check', () {
      final path = (spec['paths'] as YamlMap)[_checkPath] as YamlMap?;
      expect(path, isNotNull, reason: '$_checkPath must be documented');
      expect((path!.keys).toList(), ['post']);
      final post = path['post'] as YamlMap;
      final request =
          (((post['requestBody'] as YamlMap)['content']
                      as YamlMap)['application/json']
                  as YamlMap)['schema']
              as YamlMap;
      final requestRef = request['\$ref'] as String;
      final requestSchema =
          (spec['components']['schemas'] as YamlMap)[requestRef.split('/').last]
              as YamlMap;
      expect(requestSchema['required'], ['machineFamily']);
      expect(requestSchema['additionalProperties'], isFalse);
      expect(
        (requestSchema['properties'] as YamlMap)['machineFamily']['enum'],
        ['de1', 'bengle'],
      );
      expect((requestSchema['properties'] as YamlMap)['channel']['enum'], [
        'stable',
        'nightly',
      ]);

      final response =
          ((post['responses'] as YamlMap)['200'] as YamlMap)['content']
              as YamlMap;
      final responseRef =
          ((response['application/json'] as YamlMap)['schema']
                  as YamlMap)['\$ref']
              as String;
      final responseSchema =
          (spec['components']['schemas'] as YamlMap)[responseRef
                  .split('/')
                  .last]
              as YamlMap;
      expect((responseSchema['properties'] as YamlMap)['status']['enum'], [
        'available',
        'none_published',
        'incomplete',
        'unavailable',
        'failed',
      ]);
      final reasonSchema =
          (responseSchema['properties'] as YamlMap)['reason'] as YamlMap;
      final reasonBranches = reasonSchema['oneOf'] as YamlList;
      expect(
        (reasonBranches.first as YamlMap)['enum'],
        containsAll(<String>[
          'source_unavailable',
          'rate_limited',
          'page_budget_exhausted',
          'selected_release_malformed',
          'discovery_unconfigured',
          'discovery_failed',
        ]),
      );
      expect(
        (responseSchema['properties'] as YamlMap).keys,
        containsAll(<String>[
          'metadataOnly',
          'stream',
          'status',
          'reason',
          'checkedAt',
          'retryAt',
          'candidate',
          'staleEvidence',
        ]),
      );
    });
  });
}

FirmwareReleaseCandidate _candidate({
  String family = 'de1',
  String channel = 'stable',
}) {
  final descriptor = FirmwareReleaseDescriptor.fromJson(
    validDescriptorJson(family: family, channel: channel),
    imageFormatProfiles: provisionalImageFormatProfiles,
  );
  final tag = descriptor.releaseTag;
  return FirmwareReleaseCandidate(
    repository: _candidateRepository,
    releaseId: 4242,
    releaseTag: tag,
    releaseVersion: descriptor.releaseVersion,
    isPrerelease: channel == 'nightly',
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

bool _isNullOnly(YamlMap schema) {
  final allowed = schema['enum'];
  return schema['nullable'] == true &&
      allowed is YamlList &&
      allowed.contains(null);
}

/// Validates [value] against one OpenAPI 3.0 schema node, following the parts
/// of the specification this document uses: `$ref`, a single typed `type` with
/// `nullable`, `enum`, `allOf`/`oneOf`, `required`, `properties` and a closed
/// `additionalProperties`. `nullable` only widens a declared `type`, as
/// specified, so a nullable wrapper without a type admits nothing.
bool _openApiValidates(Object? value, YamlMap schema, YamlMap schemas) {
  final ref = schema[r'$ref'];
  if (ref is String) {
    return _openApiValidates(
      value,
      schemas[ref.split('/').last] as YamlMap,
      schemas,
    );
  }

  if (!_matchesDocumentedType(value, schema['type'], schema['nullable'])) {
    return false;
  }

  final allowed = schema['enum'];
  if (allowed is YamlList && !allowed.contains(value)) {
    return false;
  }

  final allOf = schema['allOf'];
  if (allOf is YamlList &&
      !allOf.every(
        (branch) => _openApiValidates(value, branch as YamlMap, schemas),
      )) {
    return false;
  }

  final oneOf = schema['oneOf'];
  if (oneOf is YamlList &&
      oneOf
              .where(
                (branch) =>
                    _openApiValidates(value, branch as YamlMap, schemas),
              )
              .length !=
          1) {
    return false;
  }

  if (value is! Map) {
    return true;
  }

  final required = schema['required'];
  if (required is YamlList && !required.every(value.containsKey)) {
    return false;
  }

  final properties = schema['properties'];
  final declared = properties is YamlMap ? properties : null;
  if (schema['additionalProperties'] == false &&
      declared != null &&
      value.keys.any((key) => !declared.containsKey(key))) {
    return false;
  }

  return value.entries.every((entry) {
    final property = declared?[entry.key];
    return property is! YamlMap ||
        _openApiValidates(entry.value, property, schemas);
  });
}

bool _matchesDocumentedType(Object? value, Object? type, Object? nullable) {
  if (value == null) {
    return type == null || nullable == true;
  }

  return switch (type) {
    null => true,
    'object' => value is Map,
    'array' => value is List,
    'string' => value is String,
    'integer' => value is int,
    'number' => value is num,
    'boolean' => value is bool,
    _ => false,
  };
}
