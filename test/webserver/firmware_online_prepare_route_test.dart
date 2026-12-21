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
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/webserver/firmware_handler.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:yaml/yaml.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../unit/services/firmware/package_fixtures.dart';

const String _preparePath = '/api/v1/machine/firmware/online/prepare';
const String _proposalsPath = '/api/v1/machine/firmware/online/proposals';
const String _checkPath = '/api/v1/machine/firmware/check';

const String _sessionId = 'session-preview-route';
const String _durableMachineId = 'DE1-0042-OPAQUE';
const int _connectionGeneration = 7;

const Duration _lifetime = Duration(minutes: 2);
final DateTime _startedAt = DateTime.utc(2026, 4, 5, 6, 7, 8);

/// Markers that no preview response may echo.
const String _sessionMarker = _sessionId;
const String _durableMarker = _durableMachineId;
const String _remoteMarker = 'githubusercontent';

final class _PreviewDe1 extends MockDe1 {
  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1300',
    model: 'DE1Pro',
    serialNumber: _durableMachineId,
    groupHeadControllerPresent: false,
    extra: const {},
  );
}

/// One shared discovery source, injected into both the metadata check route and
/// the preview service, exactly like a single in-process provider would be.
final class _Discovery {
  FirmwareReleaseCheck? answer;
  Object? failure;
  Completer<void>? gate;
  Completer<void>? entered;

  final List<(FirmwareReleaseFamily, FirmwareReleaseChannel)> calls = [];

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    calls.add((family, channel));
    final pending = gate;
    if (pending != null) {
      gate = null;
      final enteredGate = entered;
      if (enteredGate != null && !enteredGate.isCompleted) {
        enteredGate.complete();
      }
      await pending.future;
    }
    final failure = this.failure;
    if (failure != null) throw failure;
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
  FirmwareManagedMachineEvidence evidence = FirmwareManagedMachineEvidence(
    family: FirmwareReleaseFamily.de1,
    model: 'DE1Pro',
    durableMachineId: _durableMachineId,
    sessionId: _sessionId,
    connectionGeneration: _connectionGeneration,
    installedBuild: 1300,
    installedSourceCommit: 'abc1234',
    installedSourceDirty: false,
  );
  Object? failNext;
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
    final failure = failNext;
    if (failure != null) {
      failNext = null;
      throw failure;
    }
    return evidence;
  }
}

final class _FakeEvaluator implements FirmwareManagedCompatibilityEvaluator {
  FirmwareManagedCompatibilityAssessment assessment =
      const FirmwareManagedCompatibilityAssessment(
        outcome: FirmwareManagedCompatibility.compatible,
      );
  int evaluations = 0;

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) {
    evaluations++;
    return assessment;
  }
}

/// The real bounded package verification path over a synthetic package.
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

/// Records every dispatch opportunity. A preview must never reach it.
final class _RecordingUploader implements FirmwareManagedUploader {
  int transfers = 0;
  int approvals = 0;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    transfers++;
    guard(
      FirmwareManagedEraseBoundary(
        sessionId: _sessionId,
        connectionGeneration: _connectionGeneration,
        durableMachineId: _durableMachineId,
      ),
    );
    approvals++;
    return const FirmwareManagedTransferOutcome.succeeded();
  }
}

final class _Harness {
  _Harness({
    required this.server,
    required this.controller,
    required this.discovery,
    required this.reader,
    required this.acquirer,
    required this.evaluator,
    required this.uploader,
    required this.supportRoot,
    required this.store,
    required this.clock,
    required this.delegate,
    required this.previews,
    required this.handler,
  });

  final HttpServer server;
  final De1Controller controller;
  final _Discovery discovery;
  final _FakeSessionReader reader;
  final _VerifyingAcquirer acquirer;
  final _FakeEvaluator evaluator;
  final _RecordingUploader uploader;
  final Directory supportRoot;
  final FirmwareActivationStore store;
  final _Clock clock;
  final _RecordingProposalDelegate delegate;
  final FirmwareOnlinePreviewService? previews;
  final Handler handler;
  final http.Client client = http.Client();
  Future<FirmwareManagedApplyResult>? _heldApply;

  Uri url(String path) =>
      Uri.parse('http://127.0.0.1:${server.port}${Uri(path: path).toString()}');

  Uri prepareUrl() => Uri.parse('http://127.0.0.1:${server.port}$_preparePath');

  /// [pathSegment] is already percent-encoded by the caller, as the contract
  /// requires, so the route boundary is the only place that decodes it.
  Uri proposalUrl(String pathSegment) =>
      Uri.parse('http://127.0.0.1:${server.port}$_proposalsPath/$pathSegment');

  Future<_RestResponse> check([
    Map<String, Object?> body = const {'machineFamily': 'de1'},
  ]) async {
    final response = await client.post(
      url(_checkPath),
      headers: {'content-type': 'application/json'},
      body: jsonEncode(body),
    );
    return _RestResponse(response);
  }

  /// The exact `candidate` object the check route publishes, ready to submit.
  Future<Map<String, dynamic>> checkedCandidate({
    String machineFamily = 'de1',
  }) async {
    final response = await check({'machineFamily': machineFamily});
    expect(response.statusCode, 200, reason: response.text);
    expect(response['status'], 'available', reason: response.text);
    return Map<String, dynamic>.from(
      response['candidate']! as Map<String, dynamic>,
    );
  }

  Future<_RestResponse> prepare(Object? body) async {
    final response = await client.post(
      prepareUrl(),
      headers: {'content-type': 'application/json'},
      body: body is String ? body : jsonEncode(body),
    );
    return _RestResponse(response);
  }

  Future<_RestResponse> prepareCandidate(Map<String, dynamic> candidate) =>
      prepare({'candidate': candidate});

  Future<_RestResponse> abandon(String pathSegment) async {
    final response = await client.delete(proposalUrl(pathSegment));
    return _RestResponse(response);
  }

  /// Durable evidence the store holds for [operationId], if any.
  bool hasEvidence(String operationId) =>
      store.readForOperation(operationId) is FirmwareActivationFound;

  /// Everything this app persisted, so a preview can be shown to write nothing.
  List<String> get persistedFiles =>
      supportRoot
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path)
          .toList()
        ..sort();

  /// Discards the recorded proposal outside the preview, as another owner with
  /// the same proposal would.
  void discardProposalElsewhere() => delegate.discard(delegate.prepared!);

  /// Starts a confirmed apply of the recorded proposal and holds it in flight
  /// before it writes anything, so the delegate really reports it as applying.
  Future<void> startHeldApply() async {
    final proposal = delegate.prepared!;
    final acknowledgement = delegate.service.acknowledge(proposal);
    reader.entered = Completer<void>();
    reader.gate = Completer<void>();
    _heldApply = delegate.service.apply(
      proposal: proposal,
      acknowledgement: acknowledgement,
    );
    await reader.entered!.future;
  }

  /// Lets the held apply run to its own outcome.
  Future<FirmwareManagedApplyResult> finishHeldApply() async {
    final held = _heldApply!;
    _heldApply = null;
    reader.gate!.complete();
    reader.gate = null;
    return held;
  }

  Future<void> close() async {
    client.close();
    await server.close(force: true);
    controller.dispose();
    if (supportRoot.existsSync()) await supportRoot.delete(recursive: true);
  }
}

final class _Clock {
  _Clock(this.current);

  DateTime current;

  DateTime call() => current;

  void advance(Duration duration) => current = current.add(duration);
}

/// Records the exact proposal the real service returned, so a test can discard
/// that same proposal elsewhere or hold a real apply of it, while every
/// ownership answer stays the real service's.
final class _RecordingProposalDelegate
    implements FirmwareManagedProposalDelegate {
  _RecordingProposalDelegate(this.service);

  final FirmwareManagedApplyService service;
  FirmwareManagedProposal? prepared;

  @override
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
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
  FirmwareManagedAcknowledgement acknowledge(
    FirmwareManagedProposal proposal,
  ) => service.acknowledge(proposal);

  @override
  Future<FirmwareManagedApplyResult> apply({
    required FirmwareManagedProposal proposal,
    required FirmwareManagedAcknowledgement? acknowledgement,
    Future<void>? cancellation,
  }) => service.apply(
    proposal: proposal,
    acknowledgement: acknowledgement,
    cancellation: cancellation,
  );

  @override
  void discard(FirmwareManagedProposal proposal) => service.discard(proposal);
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

Map<String, dynamic> _previewOf(_RestResponse response) =>
    response['preview']! as Map<String, dynamic>;

Matcher _containsNo(Object? needle) => isNot(contains(needle));

/// Body the strict parser must refuse before any source or machine is touched.
Map<String, dynamic> _withoutKey(Map<String, dynamic> body, String key) =>
    {...body}..remove(key);

Future<_Harness> _harness({
  bool installPreviewService = true,
  bool installDiscovery = true,
  String Function()? operationIdFactory,
  Duration lifetime = _lifetime,
}) async {
  final supportRoot = await Directory.systemTemp.createTemp(
    'firmware-online-preview-',
  );
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final controller = De1Controller(controller: devices);
  await controller.connectToDe1(_PreviewDe1());

  final discovery = _Discovery();
  final reader = _FakeSessionReader();
  final evaluator = _FakeEvaluator();
  final synthetic = SyntheticPackage();
  discovery.answer = FirmwareReleaseCheck(
    family: FirmwareReleaseFamily.de1,
    channel: FirmwareReleaseChannel.stable,
    status: FirmwareReleaseCheckStatus.available,
    candidate: synthetic.candidate,
    checkedAt: _startedAt,
    age: Duration.zero,
  );
  final acquirer = _VerifyingAcquirer(
    packages: {synthetic.candidate.releaseTag: synthetic},
  );
  final uploader = _RecordingUploader();
  final clock = _Clock(_startedAt);
  var minted = 0;
  final applyService = FirmwareManagedApplyService(
    activationStore: FirmwareActivationStore(supportRoot: supportRoot.path),
    sessionReader: reader,
    packageAcquirer: acquirer,
    compatibilityEvaluator: evaluator,
    uploader: uploader,
    operationIdFactory: () => operationIdFactory?.call() ?? 'op-${++minted}',
  );
  final delegate = _RecordingProposalDelegate(applyService);
  final previews = installPreviewService
      ? FirmwareOnlinePreviewService(
          discovery: discovery.check,
          delegate: delegate,
          clock: clock.call,
          lifetime: lifetime,
        )
      : null;

  final app = Router().plus;
  FirmwareHandler(
    controller: controller,
    catalog: BundledFirmwareCatalog(bundle: rootBundle),
    discovery: previews == null && installDiscovery ? discovery.check : null,
    onlinePreviews: previews,
  ).addRoutes(app);
  final server = await shelf_io.serve(
    app.call,
    InternetAddress.loopbackIPv4,
    0,
  );
  return _Harness(
    server: server,
    controller: controller,
    discovery: discovery,
    reader: reader,
    acquirer: acquirer,
    evaluator: evaluator,
    uploader: uploader,
    supportRoot: supportRoot,
    store: FirmwareActivationStore(supportRoot: supportRoot.path),
    clock: clock,
    delegate: delegate,
    previews: previews,
    handler: app.call,
  );
}

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  bool installPreviewService = true,
  bool installDiscovery = true,
  String Function()? operationIdFactory,
  Duration lifetime = _lifetime,
}) async {
  final harness = await _harness(
    installPreviewService: installPreviewService,
    installDiscovery: installDiscovery,
    operationIdFactory: operationIdFactory,
    lifetime: lifetime,
  );
  try {
    await body(harness);
  } finally {
    await harness.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HttpOverrides.global = null;
  });

  group('strict prepare request', () {
    const invalidBodies = <String, Object?>{
      'invalid json': '{not json',
      'json array': '[]',
      'json scalar': '"de1-stable-v1.2.3"',
      'empty object': <String, Object?>{},
      'null candidate': <String, Object?>{'candidate': null},
      'candidate as an array': <String, Object?>{'candidate': <Object?>[]},
      'candidate as a string': <String, Object?>{
        'candidate': 'de1-stable-v1.2.3',
      },
      'unknown top-level field': <String, Object?>{
        'candidate': <String, Object?>{},
        'machineFamily': 'de1',
      },
      'url field beside the candidate': <String, Object?>{
        'candidate': <String, Object?>{},
        'archiveUrl': 'https://example.test/firmware.zip',
      },
      'redirect field beside the candidate': <String, Object?>{
        'candidate': <String, Object?>{},
        'redirectUrl': 'https://example.test/firmware.zip',
      },
    };

    for (final entry in invalidBodies.entries) {
      test('rejects ${entry.key} before discovery or machine access', () async {
        await _withHarness((harness) async {
          final response = await harness.prepare(entry.value);

          expect(response.statusCode, 400, reason: response.text);
          expect(response['error'], 'invalid_request');
          expect(harness.discovery.calls, isEmpty);
          expect(harness.reader.reads, 0);
          expect(harness.acquirer.calls, 0);
        });
      });
    }

    test('rejects every malformed candidate identity field', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final invalid = <String, Map<String, dynamic>>{
          'unknown candidate field': {
            ...observed,
            'archiveUrl': 'https://example.test/firmware.zip',
          },
          'missing repository': _withoutKey(observed, 'repository'),
          'missing digest': _withoutKey(observed, 'descriptorSha256'),
          'numeric releaseTag': {...observed, 'releaseTag': 1234},
          'string releaseId': {...observed, 'releaseId': '4242'},
          'boolean as string': {...observed, 'isPrerelease': 'false'},
          'null byte length': {...observed, 'archiveByteLength': null},
          'zero asset id': {...observed, 'descriptorAssetId': 0},
          'negative byte length': {...observed, 'archiveByteLength': -1},
          'short digest': {...observed, 'descriptorSha256': 'abc123'},
          'upper-case digest': {
            ...observed,
            'archiveSha256': (observed['archiveSha256'] as String)
                .toUpperCase(),
          },
          'non-hex digest': {...observed, 'archiveSha256': 'z' * 64},
          'unknown machine family': {...observed, 'machineFamily': 'decent'},
          'unknown channel': {...observed, 'channel': 'beta'},
          'tag for another stream': {
            ...observed,
            'releaseTag': 'de1-nightly-v1.2.3',
          },
          'release version disagreeing with tag': {
            ...observed,
            'releaseVersion': '9.9.9',
          },
        };

        for (final entry in invalid.entries) {
          final before = harness.discovery.calls.length;
          final response = await harness.prepareCandidate(entry.value);

          expect(
            response.statusCode,
            400,
            reason: '${entry.key} must be rejected: ${response.text}',
          );
          expect(response['error'], 'invalid_request', reason: entry.key);
          expect(harness.discovery.calls.length, before, reason: entry.key);
        }

        expect(harness.discovery.calls.length, 1);
        expect(harness.reader.reads, 0);
        expect(harness.acquirer.calls, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('rejects an oversized body before discovery runs', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final response = await harness.prepareCandidate({
          ...observed,
          'padding': 'x' * (70 * 1024),
        });

        expect(response.statusCode, 413, reason: response.text);
        expect(response['error'], 'payload_too_large');
        expect(harness.discovery.calls.length, 1);
        expect(harness.reader.reads, 0);
      });
    });
  });

  group('fresh complete evidence only', () {
    test(
      'prepares only the candidate the fresh check still observes',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          final response = await harness.prepareCandidate(observed);

          expect(response.statusCode, 200, reason: response.text);
          expect(response['previewOnly'], isTrue);
          expect(response['status'], 'prepared');
          expect(response['reason'], isNull);
          final preview = _previewOf(response);
          expect(preview['operationId'], 'op-1');
          expect(preview['candidate'], observed);
          expect(preview['target'], {'family': 'de1', 'model': 'DE1Pro'});
          expect(preview['installedBuild'], 1300);
          expect(preview['expectedBuild'], 1358);
          expect(preview['compatibility'], 'compatible');
          expect(preview['warningCodes'], isEmpty);
          expect(preview['expiresAt'], '2026-04-05T06:09:08.000Z');

          expect(response.text, _containsNo(_remoteMarker));
          expect(response.text, _containsNo('github.com'));
          expect(response.text, _containsNo('https://'));
          expect(response.text, _containsNo(_sessionMarker));
          expect(response.text, _containsNo(_durableMarker));
          expect(response.text, _containsNo('sessionId'));
          expect(response.text, _containsNo('connectionGeneration'));
          expect(response.text, _containsNo('expiresIn'));
        });
      },
    );

    test('refuses a candidate whose digest changed after the check', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final drifted = {
          ...observed,
          'descriptorSha256': 'f' * 64,
          'archiveSha256': 'e' * 64,
        };
        final response = await harness.prepareCandidate(drifted);

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'refused');
        expect(response['reason'], 'candidate_not_current');
        expect(response['preview'], isNull);
        expect(harness.acquirer.calls, 0);
        expect(harness.evaluator.evaluations, 0);
        expect(harness.reader.reads, 0);
      });
    });

    test('refuses an identity field drift one field at a time', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final drifts = <String, Map<String, dynamic>>{
          'releaseId': {...observed, 'releaseId': 4243},
          'releaseTag': {
            ...observed,
            'releaseTag': 'de1-stable-v1.2.4',
            'releaseVersion': '1.2.4',
          },
          'descriptorAssetId': {...observed, 'descriptorAssetId': 99},
          'descriptorByteLength': {...observed, 'descriptorByteLength': 641},
          'archiveAssetId': {...observed, 'archiveAssetId': 99},
          'archiveByteLength': {...observed, 'archiveByteLength': 7},
          'isPrerelease': {...observed, 'isPrerelease': true},
        };

        for (final entry in drifts.entries) {
          final response = await harness.prepareCandidate(entry.value);

          expect(response.statusCode, 200, reason: entry.key);
          expect(response['status'], 'refused', reason: entry.key);
          expect(
            response['reason'],
            'candidate_not_current',
            reason: entry.key,
          );
        }

        expect(harness.acquirer.calls, 0);
        expect(harness.reader.reads, 0);
      });
    });

    test(
      'never falls back to stale evidence when the recheck is incomplete',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          final synthetic = SyntheticPackage();
          harness.discovery.answer = FirmwareReleaseCheck(
            family: FirmwareReleaseFamily.de1,
            channel: FirmwareReleaseChannel.stable,
            status: FirmwareReleaseCheckStatus.incomplete,
            issue: FirmwareReleaseCheckIssue.timedOut,
            lastKnown: FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.available,
              identity: synthetic.candidate.identity,
              checkedAt: _startedAt,
              age: const Duration(minutes: 90),
            ),
          );

          final response = await harness.prepareCandidate(observed);

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'refused');
          expect(response['reason'], 'timed_out');
          expect(response['preview'], isNull);
          expect(harness.acquirer.calls, 0);
          expect(harness.reader.reads, 0);
        });
      },
    );

    test(
      'never falls back to an older release when the newest failed',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          harness.discovery.answer = FirmwareReleaseCheck(
            family: FirmwareReleaseFamily.de1,
            channel: FirmwareReleaseChannel.stable,
            status: FirmwareReleaseCheckStatus.failed,
            issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
            lastKnown: FirmwareReleaseLastKnown(
              status: FirmwareReleaseCheckStatus.available,
              identity: SyntheticPackage().candidate.identity,
              checkedAt: _startedAt,
              age: const Duration(minutes: 5),
            ),
          );

          final response = await harness.prepareCandidate(observed);

          expect(response['status'], 'refused');
          expect(response['reason'], 'selected_release_malformed');
          expect(harness.acquirer.calls, 0);
        });
      },
    );

    test('refuses a stream that published no candidate', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.discovery.answer = FirmwareReleaseCheck(
          family: FirmwareReleaseFamily.de1,
          channel: FirmwareReleaseChannel.stable,
          status: FirmwareReleaseCheckStatus.nonePublished,
          checkedAt: _startedAt,
          age: Duration.zero,
        );

        final response = await harness.prepareCandidate(observed);

        expect(response['status'], 'refused');
        expect(response['reason'], 'no_candidate_published');
        expect(harness.reader.reads, 0);
      });
    });

    test(
      'reports a failed source as unavailable without touching the machine',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          harness.discovery.failure = StateError(
            'socket failed for https://api.github.com/repos/'
            'decentespresso/decent-firmware/releases',
          );

          final response = await harness.prepareCandidate(observed);

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'unavailable');
          expect(response['reason'], 'discovery_failed');
          expect(response['preview'], isNull);
          expect(response.text, _containsNo('socket failed'));
          expect(response.text, _containsNo('api.github.com'));
          expect(harness.reader.reads, 0);
        });
      },
    );

    test(
      'reports a rate-limited source as refused with its own code',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          harness.discovery.answer = FirmwareReleaseCheck(
            family: FirmwareReleaseFamily.de1,
            channel: FirmwareReleaseChannel.stable,
            status: FirmwareReleaseCheckStatus.unavailable,
            issue: FirmwareReleaseCheckIssue.rateLimited,
            detail: 'release listing was rate limited (HTTP 403)',
            retryAt: _startedAt.add(const Duration(minutes: 1)),
          );

          final response = await harness.prepareCandidate(observed);

          expect(response['status'], 'refused');
          expect(response['reason'], 'rate_limited');
          expect(response.text, _containsNo('HTTP 403'));
          expect(harness.reader.reads, 0);
        });
      },
    );

    test('refuses a source answer for another stream', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.discovery.answer = FirmwareReleaseCheck(
          family: FirmwareReleaseFamily.de1,
          channel: FirmwareReleaseChannel.nightly,
          status: FirmwareReleaseCheckStatus.available,
          candidate: SyntheticPackage(channel: 'nightly').candidate,
          checkedAt: _startedAt,
          age: Duration.zero,
        );

        final response = await harness.prepareCandidate(observed);

        expect(response['status'], 'unavailable');
        expect(response['reason'], 'discovery_failed');
        expect(harness.acquirer.calls, 0);
        expect(harness.reader.reads, 0);
      });
    });
  });

  group('machine evidence and eligibility', () {
    test('refuses a disconnected machine without acquiring anything', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.reader.failNext = StateError('transport closed');

        final response = await harness.prepareCandidate(observed);

        expect(response['status'], 'refused');
        expect(response['reason'], 'session_read_failed');
        expect(response.text, _containsNo('transport closed'));
        expect(harness.acquirer.calls, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('refuses an unidentified machine and reports its own code', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.reader.evidence = FirmwareManagedMachineEvidence(
          sessionId: _sessionId,
          connectionGeneration: _connectionGeneration,
        );

        final response = await harness.prepareCandidate(observed);

        expect(response['status'], 'refused');
        expect(response['reason'], 'machine_not_identified');
        expect(harness.acquirer.calls, 0);
      });
    });

    test('reports a known incompatibility as a typed refusal', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.evaluator.assessment =
            const FirmwareManagedCompatibilityAssessment(
              outcome: FirmwareManagedCompatibility.incompatible,
              reasonCodes: ['known_bootloader_mismatch'],
            );

        final response = await harness.prepareCandidate(observed);

        expect(response['status'], 'refused');
        expect(response['reason'], 'known_incompatible');
        expect(response.text, _containsNo('known_bootloader_mismatch'));
        expect(harness.acquirer.calls, 0);
        expect(harness.uploader.transfers, 0);
      });
    });

    test(
      'reports unknown compatibility facts without inventing an outcome',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          harness.evaluator.assessment =
              const FirmwareManagedCompatibilityAssessment(
                outcome: FirmwareManagedCompatibility.compatible,
                unknownCodes: ['variant_unconfirmed'],
              );

          final response = await harness.prepareCandidate(observed);

          expect(response['status'], 'prepared');
          final preview = _previewOf(response);
          expect(preview['compatibility'], 'compatible_with_unknowns');
        });
      },
    );
  });

  group('one reserved slot', () {
    test('refuses a second prepare while a preview is current', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final first = await harness.prepareCandidate(observed);
        expect(first['status'], 'prepared', reason: first.text);

        final second = await harness.prepareCandidate(observed);

        expect(second.statusCode, 200, reason: second.text);
        expect(second['status'], 'refused');
        expect(second['reason'], 'preview_exists');
        expect(second['preview'], isNull);
        expect(harness.acquirer.calls, 1);
      });
    });

    test(
      'refuses a concurrent prepare without a duplicate acquisition',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          final gate = Completer<void>();
          harness.discovery.gate = gate;
          harness.discovery.entered = Completer<void>();

          final inFlight = harness.prepareCandidate(observed);
          await harness.discovery.entered!.future;
          final second = await harness.prepareCandidate(observed);
          gate.complete();
          final first = await inFlight;

          expect(second.statusCode, 200, reason: second.text);
          expect(second['status'], 'refused');
          expect(second['reason'], 'preview_in_progress');
          expect(first['status'], 'prepared', reason: first.text);
          expect(harness.acquirer.calls, 1);
          expect(harness.uploader.transfers, 0);
        });
      },
    );

    test('releases the slot after a refused prepare', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final drifted = await harness.prepareCandidate({
          ...observed,
          'archiveSha256': 'a' * 64,
        });
        expect(drifted['reason'], 'candidate_not_current');

        final retry = await harness.prepareCandidate(observed);

        expect(retry['status'], 'prepared', reason: retry.text);
        expect(harness.acquirer.calls, 1);
      });
    });

    test('releases the reservation after the service refuses', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        harness.reader.failNext = StateError('transport closed');
        final refused = await harness.prepareCandidate(observed);
        expect(refused['reason'], 'session_read_failed');

        final retry = await harness.prepareCandidate(observed);

        expect(retry['status'], 'prepared', reason: retry.text);
      });
    });
  });

  group('abandon exactly one proposal', () {
    test('abandons the current operation and nothing else', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        final response = await harness.abandon(operationId);

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'abandoned');
        expect(response['reason'], isNull);
        expect(response['operationId'], operationId);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('cannot abandon a replacement through a stale operation id', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final first = await harness.prepareCandidate(observed);
        final firstId = _previewOf(first)['operationId'] as String;
        final abandoned = await harness.abandon(firstId);
        expect(abandoned['status'], 'abandoned');

        final replacement = await harness.prepareCandidate(observed);
        expect(replacement['status'], 'prepared', reason: replacement.text);
        final replacementId = _previewOf(replacement)['operationId'] as String;
        expect(replacementId, isNot(firstId));

        final stale = await harness.abandon(firstId);

        expect(stale.statusCode, 200, reason: stale.text);
        expect(stale['status'], 'refused');
        expect(stale['reason'], 'unknown_operation');
        expect(stale['operationId'], firstId);

        final current = await harness.abandon(replacementId);
        expect(current['status'], 'abandoned');
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('refuses a repeated abandon without touching anything', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;
        await harness.abandon(operationId);

        final repeated = await harness.abandon(operationId);

        expect(repeated['status'], 'refused');
        expect(repeated['reason'], 'unknown_operation');
        expect(harness.uploader.transfers, 0);
      });
    });

    test('refuses an abandon of an unrelated operation id', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        final other = await harness.abandon('op-unrelated');

        expect(other['status'], 'refused');
        expect(other['reason'], 'unknown_operation');

        final own = await harness.abandon(operationId);
        expect(own['status'], 'abandoned', reason: own.text);
      });
    });

    test('decodes an opaque operation id once on the path', () async {
      const opaqueId = 'op 1%2';
      await _withHarness(operationIdFactory: () => opaqueId, (harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final preview = _previewOf(prepared);
        expect(preview['operationId'], opaqueId);

        final response = await harness.abandon(Uri.encodeComponent(opaqueId));

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'abandoned');
        expect(response['operationId'], opaqueId);
      });
    });

    test(
      'rejects a malformed operation id path component at the boundary',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          final prepared = await harness.prepareCandidate(observed);
          final operationId = _previewOf(prepared)['operationId'] as String;

          final response = await harness.abandon('%FF');

          expect(response.statusCode, 400, reason: response.text);

          final own = await harness.abandon(operationId);
          expect(own.statusCode, 200, reason: own.text);
          expect(own['status'], 'abandoned');
        });
      },
    );

    test('reports an expired preview and frees the slot lazily', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        harness.clock.advance(_lifetime + const Duration(seconds: 1));
        final expired = await harness.abandon(operationId);

        expect(expired.statusCode, 200, reason: expired.text);
        expect(expired['status'], 'refused');
        expect(expired['reason'], 'expired');

        final retry = await harness.prepareCandidate(observed);
        expect(retry['status'], 'prepared', reason: retry.text);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('does not extend the preview lifetime on activity', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;
        final expiresAt = _previewOf(prepared)['expiresAt'];

        harness.clock.advance(_lifetime - const Duration(seconds: 1));
        final blocked = await harness.prepareCandidate(observed);
        expect(blocked['reason'], 'preview_exists');

        harness.clock.advance(const Duration(seconds: 2));
        final expired = await harness.abandon(operationId);

        expect(expired['reason'], 'expired');
        expect(_previewOf(prepared)['expiresAt'], expiresAt);
        expect(expiresAt, '2026-04-05T06:09:08.000Z');
      });
    });

    test(
      'refuses a proposal the delegate no longer holds and frees the slot',
      () async {
        await _withHarness((harness) async {
          final observed = await harness.checkedCandidate();
          final prepared = await harness.prepareCandidate(observed);
          final operationId = _previewOf(prepared)['operationId'] as String;

          harness.discardProposalElsewhere();
          final response = await harness.abandon(operationId);

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'refused');
          expect(response['reason'], 'unknown_operation');
          expect(response['operationId'], operationId);

          final retry = await harness.prepareCandidate(observed);
          expect(retry['status'], 'prepared', reason: retry.text);
          expect(_previewOf(retry)['operationId'], isNot(operationId));
          expect(harness.uploader.transfers, 0);
          expect(harness.persistedFiles, isEmpty);
        });
      },
    );

    test('refuses an expired preview whose proposal is already gone', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        harness.discardProposalElsewhere();
        harness.clock.advance(_lifetime + const Duration(seconds: 1));
        final response = await harness.abandon(operationId);

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'refused');
        expect(response['reason'], 'unknown_operation');

        final retry = await harness.prepareCandidate(observed);
        expect(retry['status'], 'prepared', reason: retry.text);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('refuses an abandonment while a confirmed apply of the preview is '
        'in flight and keeps the preview', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        await harness.startHeldApply();

        final refused = await harness.abandon(operationId);

        expect(refused.statusCode, 200, reason: refused.text);
        expect(refused['status'], 'refused');
        expect(refused['reason'], 'release_in_progress');
        expect(refused['operationId'], operationId);

        final blocked = await harness.prepareCandidate(observed);
        expect(blocked['status'], 'refused', reason: blocked.text);
        expect(blocked['reason'], 'preview_exists');

        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);

        final applied = await harness.finishHeldApply();
        expect(
          applied.status,
          FirmwareManagedApplyStatus.staged,
          reason: applied.detail,
        );
        expect(harness.uploader.transfers, 1);

        final gone = await harness.abandon(operationId);
        expect(gone['status'], 'refused', reason: gone.text);
        expect(gone['reason'], 'unknown_operation');
      });
    });

    test('does not clear an expired preview it cannot release yet', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        harness.clock.advance(_lifetime + const Duration(seconds: 1));
        await harness.startHeldApply();

        final blocked = await harness.prepareCandidate(observed);
        expect(blocked['status'], 'refused', reason: blocked.text);
        expect(blocked['reason'], 'preview_exists');

        final expired = await harness.abandon(operationId);
        expect(expired['status'], 'refused', reason: expired.text);
        expect(expired['reason'], 'release_in_progress');

        await harness.finishHeldApply();
      });
    });
  });

  group('one release source', () {
    test('serves the metadata check from the preview source', () async {
      await _withHarness(installDiscovery: false, (harness) async {
        final response = await harness.check();

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'available', reason: response.text);
        expect(harness.discovery.calls, [
          (FirmwareReleaseFamily.de1, FirmwareReleaseChannel.stable),
        ]);
      });
    });

    test('reports the metadata check unavailable without any source', () async {
      await _withHarness(
        installPreviewService: false,
        installDiscovery: false,
        (harness) async {
          final response = await harness.check();

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'unavailable');
          expect(response['reason'], 'discovery_unconfigured');
          expect(harness.discovery.calls, isEmpty);
        },
      );
    });

    test('refuses a second release source beside the preview source', () async {
      await _withHarness((harness) async {
        expect(
          () => FirmwareHandler(
            controller: harness.controller,
            catalog: BundledFirmwareCatalog(bundle: rootBundle),
            discovery: harness.discovery.check,
            onlinePreviews: harness.previews,
          ),
          throwsArgumentError,
        );
        expect(harness.discovery.calls, isEmpty);
      });
    });
  });

  group('unconfigured production path', () {
    test('reports prepare and abandon as explicitly unavailable', () async {
      await _withHarness(installPreviewService: false, (harness) async {
        final observed = await harness.checkedCandidate();
        final prepare = await harness.prepareCandidate(observed);

        expect(prepare.statusCode, 200, reason: prepare.text);
        expect(prepare['previewOnly'], isTrue);
        expect(prepare['status'], 'unavailable');
        expect(prepare['reason'], 'preview_unconfigured');
        expect(prepare['preview'], isNull);

        final abandon = await harness.abandon('op-1');
        expect(abandon.statusCode, 200, reason: abandon.text);
        expect(abandon['status'], 'unavailable');
        expect(abandon['reason'], 'preview_unconfigured');
        expect(abandon['operationId'], 'op-1');

        expect(harness.reader.reads, 0);
        expect(harness.acquirer.calls, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('keeps the legacy firmware routes unchanged', () async {
      await _withHarness((harness) async {
        final catalog = await harness.client.get(
          harness.url('/api/v1/machine/firmware'),
        );
        final body = jsonDecode(catalog.body) as Map<String, dynamic>;
        expect(catalog.statusCode, 200, reason: catalog.body);
        expect(body.keys, containsAll(<String>['artifacts', 'operation']));
        expect(body, isNot(contains('previewOnly')));
        expect(body, isNot(contains('operationId')));

        final cancel = await harness.client.delete(
          harness.url('/api/v1/machine/firmware'),
        );
        expect(cancel.statusCode, 202, reason: cancel.body);
        expect(jsonDecode(cancel.body), {
          'operation': {'state': 'idle'},
        });

        final raw = await harness.client.post(
          harness.url('/api/v1/machine/firmware'),
          headers: {'content-type': 'application/octet-stream'},
          body: const <int>[],
        );
        expect(raw.statusCode, 400, reason: raw.body);
        expect(harness.uploader.transfers, 0);
      });
    });

    test('shares one discovery source between check and preview', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        expect(harness.discovery.calls.length, 1);

        final prepared = await harness.prepareCandidate(observed);

        expect(prepared['status'], 'prepared', reason: prepared.text);
        expect(harness.discovery.calls.length, 2);
        expect(harness.discovery.calls.last, (
          FirmwareReleaseFamily.de1,
          FirmwareReleaseChannel.stable,
        ));
      });
    });
  });

  group('no write authorization', () {
    test('never dispatches or persists for any preparation outcome', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();

        await harness.prepareCandidate({
          ...observed,
          'archiveSha256': 'b' * 64,
        });
        harness.reader.failNext = StateError('transport closed');
        await harness.prepareCandidate(observed);
        harness.discovery.failure = StateError('source failed');
        await harness.prepareCandidate(observed);
        harness.discovery.failure = null;
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;
        await harness.abandon(operationId);

        expect(harness.uploader.transfers, 0);
        expect(harness.uploader.approvals, 0);
        expect(harness.persistedFiles, isEmpty);
        expect(harness.hasEvidence(operationId), isFalse);
      });
    });
  });

  group('openapi response bodies', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
    final schemas = (spec['components'] as YamlMap)['schemas'] as YamlMap;
    final prepare = schemas['FirmwareOnlinePrepareResult'] as YamlMap;
    final abandon = schemas['FirmwareOnlineAbandonResult'] as YamlMap;

    void expectDocumented(Map<String, dynamic> body, String scenario) {
      expect(
        _openApiValidates(body, prepare, schemas),
        isTrue,
        reason:
            '$scenario body violates FirmwareOnlinePrepareResult: '
            '${jsonEncode(body)}',
      );
    }

    test('accepts a prepared preview', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final response = await harness.prepareCandidate(observed);
        expectDocumented(response.json, 'prepared');
        expect(
          _openApiValidates(
            _previewOf(response),
            schemas['FirmwareOnlinePreview'] as YamlMap,
            schemas,
          ),
          isTrue,
        );
        expect(
          _openApiValidates(
            _previewOf(response)['candidate'],
            schemas['FirmwareReleaseCandidateIdentity'] as YamlMap,
            schemas,
          ),
          isTrue,
        );
      });
    });

    test('accepts prepare refusals and the unconfigured result', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final drifted = await harness.prepareCandidate({
          ...observed,
          'releaseId': 4243,
        });
        expect(drifted['status'], 'refused');
        expectDocumented(drifted.json, 'drifted');

        harness.discovery.failure = StateError('source failed');
        final unavailable = await harness.prepareCandidate(observed);
        expect(unavailable['status'], 'unavailable');
        expectDocumented(unavailable.json, 'failed source');
      });

      await _withHarness(installPreviewService: false, (harness) async {
        final observed = await harness.checkedCandidate();
        final response = await harness.prepareCandidate(observed);
        expect(response['reason'], 'preview_unconfigured');
        expectDocumented(response.json, 'unconfigured');
      });
    });

    test('accepts documented abandon outcomes', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        final abandoned = await harness.abandon(operationId);
        expect(
          _openApiValidates(abandoned.json, abandon, schemas),
          isTrue,
          reason: abandoned.text,
        );

        final repeated = await harness.abandon(operationId);
        expect(
          _openApiValidates(repeated.json, abandon, schemas),
          isTrue,
          reason: repeated.text,
        );
      });

      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = await harness.prepareCandidate(observed);
        final operationId = _previewOf(prepared)['operationId'] as String;

        await harness.startHeldApply();
        final busy = await harness.abandon(operationId);

        expect(busy['reason'], 'release_in_progress');
        expect(
          _openApiValidates(busy.json, abandon, schemas),
          isTrue,
          reason: busy.text,
        );

        await harness.finishHeldApply();
      });
    });

    test('rejects bodies the documented schema must refuse', () async {
      await _withHarness((harness) async {
        final observed = await harness.checkedCandidate();
        final prepared = (await harness.prepareCandidate(observed)).json;
        final preview = prepared['preview']! as Map<String, dynamic>;

        final rejected = <String, Map<String, dynamic>>{
          'unknown status': {...prepared, 'status': 'staged'},
          'missing reason': _withoutKey(prepared, 'reason'),
          'unknown reason code': {...prepared, 'reason': 'remote_error_text'},
          'preview missing a required field': {
            ...prepared,
            'preview': _withoutKey(preview, 'operationId'),
          },
          'preview with a mistyped installed build': {
            ...prepared,
            'preview': {...preview, 'installedBuild': '1300'},
          },
          'preview with an unknown compatibility': {
            ...prepared,
            'preview': {...preview, 'compatibility': 'installable'},
          },
          'preview leaking a url field': {
            ...prepared,
            'preview': {
              ...preview,
              'archiveUrl': 'https://example.test/firmware.zip',
            },
          },
          'previewOnly missing': _withoutKey(prepared, 'previewOnly'),
        };

        for (final entry in rejected.entries) {
          expect(
            _openApiValidates(entry.value, prepare, schemas),
            isFalse,
            reason: '${entry.key} must be rejected: ${jsonEncode(entry.value)}',
          );
        }
      });
    });

    test('documents each nullable preview field as an explicit null', () {
      const nullableFields = <String, List<String>>{
        'FirmwareOnlinePrepareResult': ['reason', 'preview'],
        'FirmwareOnlinePreview': ['installedBuild'],
        'FirmwareOnlineAbandonResult': ['reason'],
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
                '${entry.key}.$field needs exactly one explicit null-only '
                'alternative',
          );
        }
      }
    });
  });

  group('openapi document', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
    final paths = spec['paths'] as YamlMap;

    test('documents prepare and the proposal routes only', () {
      final prepare = paths[_preparePath] as YamlMap?;
      expect(prepare, isNotNull, reason: '$_preparePath must be documented');
      expect(prepare!.keys.toList(), ['post']);

      final proposals = paths['$_proposalsPath/{operationId}'] as YamlMap?;
      expect(
        proposals,
        isNotNull,
        reason: '$_proposalsPath/{operationId} must be documented',
      );
      expect(proposals!.keys.toList(), ['delete']);

      for (final operation in ['confirm', 'cancel']) {
        final path = paths['$_proposalsPath/{operationId}/$operation'];
        expect((path as YamlMap?)?.keys.toList(), [
          'post',
        ], reason: '$_proposalsPath/{operationId}/$operation');
      }

      for (final forbidden in [
        '/api/v1/machine/firmware/online/apply',
        '/api/v1/machine/firmware/online/confirm',
        '/api/v1/machine/firmware/online/cancel',
        '/api/v1/machine/firmware/online/prepared',
      ]) {
        expect(paths.containsKey(forbidden), isFalse, reason: forbidden);
      }
    });

    test('documents the strict prepare request', () {
      final request =
          (((((paths[_preparePath] as YamlMap)['post']
                              as YamlMap)['requestBody']
                          as YamlMap)['content']
                      as YamlMap)['application/json']
                  as YamlMap)['schema']
              as YamlMap;
      final requestRef = request['\$ref'] as String;
      final schema =
          (spec['components']['schemas'] as YamlMap)[requestRef.split('/').last]
              as YamlMap;
      expect(schema['required'], ['candidate']);
      expect(schema['additionalProperties'], isFalse);
      final candidate =
          (schema['properties'] as YamlMap)['candidate'] as YamlMap;
      expect(
        candidate['\$ref'],
        '#/components/schemas/FirmwareOnlineCandidateIdentity',
      );
      final identity =
          (spec['components']['schemas']
                  as YamlMap)['FirmwareOnlineCandidateIdentity']
              as YamlMap;
      expect(identity['additionalProperties'], isFalse);
      expect((identity['required'] as YamlList).length, 13);
    });

    test('documents prepare refusals and status values', () {
      final components = spec['components'] as YamlMap;
      final schema =
          (components['schemas'] as YamlMap)['FirmwareOnlinePrepareResult']
              as YamlMap;
      final properties = schema['properties'] as YamlMap;
      expect(
        properties.keys,
        containsAll(<String>['previewOnly', 'status', 'reason', 'preview']),
      );
      expect((properties['status'] as YamlMap)['enum'], [
        'prepared',
        'refused',
        'unavailable',
      ]);
      final reason = properties['reason'] as YamlMap;
      final codes =
          ((reason['oneOf'] as YamlList).first as YamlMap)['enum'] as YamlList;
      expect(
        codes,
        containsAll(<String>[
          'preview_unconfigured',
          'discovery_failed',
          'no_candidate_published',
          'candidate_not_current',
          'preview_in_progress',
          'preview_exists',
          'rate_limited',
          'selected_release_malformed',
          'session_read_failed',
          'machine_not_identified',
          'known_incompatible',
        ]),
      );

      final preview =
          (components['schemas'] as YamlMap)['FirmwareOnlinePreview']
              as YamlMap;
      final previewProperties = preview['properties'] as YamlMap;
      expect(previewProperties.keys, [
        'operationId',
        'candidate',
        'target',
        'installedBuild',
        'expectedBuild',
        'compatibility',
        'warningCodes',
        'expiresAt',
      ]);
      expect((previewProperties['compatibility'] as YamlMap)['enum'], [
        'compatible',
        'compatible_with_unknowns',
      ]);
    });
  });
}

/// Explicit null-only alternative: a declared type plus the singleton `null`.
bool _isNullOnly(YamlMap schema) {
  final allowed = schema['enum'];
  return schema['type'] != null &&
      schema['nullable'] == true &&
      allowed is YamlList &&
      allowed.length == 1 &&
      allowed.first == null;
}

/// Validates [value] against one OpenAPI 3.0 schema node, following the parts of
/// the specification this document uses: `$ref`, a single typed `type` with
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
