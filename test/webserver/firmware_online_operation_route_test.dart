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
import 'package:reaprime/src/services/firmware/firmware_online_operation.dart';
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

const String _firmwarePath = '/api/v1/machine/firmware';
const String _preparePath = '/api/v1/machine/firmware/online/prepare';
const String _proposalsPath = '/api/v1/machine/firmware/online/proposals';
const String _checkPath = '/api/v1/machine/firmware/check';

/// The header the injected authority reads its caller evidence from.
const String _callerHeader = 'x-test-caller';

/// A request sent with no body at all, as distinct from `{}` or JSON `null`.
const Object _absentBody = Object();

const String _sessionId = 'session-operation-route';
const String _durableMachineId = 'DE1-0042-OPAQUE';
const int _connectionGeneration = 7;

const Duration _lifetime = Duration(minutes: 2);
final DateTime _startedAt = DateTime.utc(2026, 4, 5, 6, 7, 8);

final class _OperationDe1 extends MockDe1 {
  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1300',
    model: 'DE1Pro',
    serialNumber: _durableMachineId,
    groupHeadControllerPresent: false,
    extra: const {},
  );
}

/// The one release source both the metadata check and the preview share.
final class _Discovery {
  FirmwareReleaseCheck? answer;

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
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

  int reads = 0;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    reads++;
    return evidence;
  }
}

final class _FakeEvaluator implements FirmwareManagedCompatibilityEvaluator {
  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) => const FirmwareManagedCompatibilityAssessment(
    outcome: FirmwareManagedCompatibility.compatible,
  );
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

/// Fake dispatch adapter that counts every transfer, guard approval and erase,
/// and calls the guard synchronously immediately before its erase.
final class _ScriptedUploader implements FirmwareManagedUploader {
  _ScriptedUploader({required this.boundary});

  FirmwareManagedEraseBoundary boundary;

  int transfers = 0;
  int approvals = 0;
  int refusals = 0;
  int erases = 0;

  /// Holds this transfer at its start, so a test can act while it is in flight.
  Completer<void>? gate;
  Completer<void>? gateEntered;

  /// Waits for this operation's own cancellation before it approves an erase.
  bool waitForCancellation = false;

  /// Approves its erase and then waits for the cancellation before reporting an
  /// unknown outcome.
  bool loseAfterErase = false;

  Completer<void>? eraseReached;
  bool cancellationObserved = false;

  /// The cancellation future this transfer really received.
  Future<void>? receivedCancellation;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    transfers++;
    receivedCancellation = cancellation;
    final pending = gate;
    if (pending != null) {
      final entered = gateEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
      await pending.future;
    }
    if (waitForCancellation) {
      await cancellation;
      cancellationObserved = true;
      try {
        guard(boundary);
      } on FirmwareManagedPreEraseRejected {
        refusals++;
        return const FirmwareManagedTransferOutcome.failedBeforeErase(
          'the erase was refused after the stop request',
        );
      }
      approvals++;
      erases++;
      return const FirmwareManagedTransferOutcome.succeeded();
    }
    guard(boundary);
    approvals++;
    erases++;
    if (loseAfterErase) {
      final reached = eraseReached;
      if (reached != null && !reached.isCompleted) reached.complete();
      await cancellation;
      cancellationObserved = true;
      return const FirmwareManagedTransferOutcome.indeterminate(
        'the transfer was lost after the erase',
      );
    }
    return const FirmwareManagedTransferOutcome.succeeded();
  }
}

/// Records every ownership question the operation coordinator asks, while every
/// answer stays the real managed service's.
final class _CountingDelegate implements FirmwareManagedProposalDelegate {
  _CountingDelegate(this.service);

  final FirmwareManagedApplyService service;
  int prepares = 0;
  int acknowledgements = 0;
  int applies = 0;
  int discards = 0;

  @override
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) {
    prepares++;
    return service.prepare(candidate: candidate, cancellation: cancellation);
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
  }) {
    applies++;
    return service.apply(
      proposal: proposal,
      acknowledgement: acknowledgement,
      cancellation: cancellation,
    );
  }

  @override
  void discard(FirmwareManagedProposal proposal) {
    discards++;
    service.discard(proposal);
  }
}

/// The injected request authority. It records every validated request and the
/// server-side context it was given, and answers with an explicit decision, so a
/// denial, a throw, a per-action decision and a per-caller decision can each be
/// exercised without touching the production composition.
final class _Authority implements FirmwareOnlineOperationAuthority<Request> {
  final List<FirmwareOnlineOperationRequest> requests = [];
  final List<Request> contexts = [];

  Set<FirmwareOnlineOperationAction> admitted = {
    FirmwareOnlineOperationAction.confirm,
    FirmwareOnlineOperationAction.cancel,
  };

  /// When set, only a request whose caller header carries this value is
  /// admitted, so two requests with identical bodies are still separable.
  String? onlyCaller;

  bool throwOnAdmit = false;

  @override
  FirmwareOnlineAdmission admit(
    FirmwareOnlineOperationRequest request,
    Request context,
  ) {
    requests.add(request);
    contexts.add(context);
    if (throwOnAdmit) throw StateError('the authority is unavailable');
    final only = onlyCaller;
    if (only != null && context.headers[_callerHeader] != only) {
      return FirmwareOnlineAdmission.denied;
    }
    return admitted.contains(request.action)
        ? FirmwareOnlineAdmission.admitted
        : FirmwareOnlineAdmission.denied;
  }
}

/// A delegate that must never be reached, used only to build a second preview
/// owner for composition checks.
final class _UnusedDelegate implements FirmwareManagedProposalDelegate {
  @override
  Future<FirmwareManagedProposalResult> prepare({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async => throw UnimplementedError();

  @override
  FirmwareManagedProposalState proposalState(
    FirmwareManagedProposal proposal,
  ) => throw UnimplementedError();

  @override
  FirmwareManagedAcknowledgement acknowledge(
    FirmwareManagedProposal proposal,
  ) => throw UnimplementedError();

  @override
  Future<FirmwareManagedApplyResult> apply({
    required FirmwareManagedProposal proposal,
    required FirmwareManagedAcknowledgement? acknowledgement,
    Future<void>? cancellation,
  }) async => throw UnimplementedError();

  @override
  void discard(FirmwareManagedProposal proposal) => throw UnimplementedError();
}

final class _Harness {
  _Harness({
    required this.server,
    required this.controller,
    required this.reader,
    required this.acquirer,
    required this.uploader,
    required this.supportRoot,
    required this.store,
    required this.clock,
    required this.delegate,
    required this.authority,
    required this.coordinator,
  });

  final HttpServer server;
  final De1Controller controller;
  final _FakeSessionReader reader;
  final _VerifyingAcquirer acquirer;
  final _ScriptedUploader uploader;
  final Directory supportRoot;
  final FirmwareActivationStore store;
  final _Clock clock;
  final _CountingDelegate delegate;
  final _Authority authority;
  final FirmwareOnlineOperationCoordinator<Request>? coordinator;
  final http.Client client = http.Client();

  Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<_RestResponse> get(String path) async =>
      _RestResponse(await client.get(url(path)));

  Future<_RestResponse> delete(String path) async =>
      _RestResponse(await client.delete(url(path)));

  /// Posts [body] as JSON. [_absentBody] sends no body at all, `null` sends the
  /// JSON literal `null`, and a string is sent verbatim.
  Future<_RestResponse> post(
    String path,
    Object? body, {
    Map<String, String> headers = const {},
  }) async {
    final request = http.Request('POST', url(path))
      ..headers['content-type'] = 'application/json'
      ..headers.addAll(headers);
    if (!identical(body, _absentBody)) {
      request.body = body is String ? body : jsonEncode(body);
    }
    return _RestResponse(
      await http.Response.fromStream(await client.send(request)),
    );
  }

  /// [segment] is already percent-encoded by the caller.
  Future<_RestResponse> confirm(
    String segment,
    Object? body, {
    Map<String, String> headers = const {},
  }) => post('$_proposalsPath/$segment/confirm', body, headers: headers);

  Future<_RestResponse> cancel(
    String segment, {
    Object? body = const <String, Object?>{},
    Map<String, String> headers = const {},
  }) => post('$_proposalsPath/$segment/cancel', body, headers: headers);

  /// The exact `candidate` object the check route publishes.
  Future<Map<String, dynamic>> checkedCandidate() async {
    final response = await post(_checkPath, const {'machineFamily': 'de1'});
    expect(response.statusCode, 200, reason: response.text);
    return Map<String, dynamic>.from(
      response['candidate']! as Map<String, dynamic>,
    );
  }

  /// Prepares the one current preview and returns it.
  Future<Map<String, dynamic>> preview() async {
    final candidate = await checkedCandidate();
    final prepared = await post(_preparePath, {'candidate': candidate});
    expect(prepared.statusCode, 200, reason: prepared.text);
    expect(prepared['status'], 'prepared', reason: prepared.text);
    return Map<String, dynamic>.from(
      prepared['preview']! as Map<String, dynamic>,
    );
  }

  /// A strict confirmation body for exactly [preview].
  Map<String, Object?> confirmationOf(
    Map<String, dynamic> preview, {
    bool userConfirmed = true,
    Object? warningCodes,
    Object? candidate,
  }) => {
    'candidate': candidate ?? preview['candidate'],
    'userConfirmed': userConfirmed,
    'warningCodes': warningCodes ?? preview['warningCodes'],
  };

  FirmwareActivationState? recordedState(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record.state : null;
  }

  List<String> get persistedFiles =>
      supportRoot
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path)
          .toList()
        ..sort();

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
  bool installCoordinator = true,
  bool installPreviews = true,
  bool passPreviewsToHandler = true,
}) async {
  final supportRoot = await Directory.systemTemp.createTemp(
    'firmware-online-operation-',
  );
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final controller = De1Controller(controller: devices);
  await controller.connectToDe1(_OperationDe1());

  final discovery = _Discovery();
  final reader = _FakeSessionReader();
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
  final uploader = _ScriptedUploader(
    boundary: FirmwareManagedEraseBoundary(
      sessionId: _sessionId,
      connectionGeneration: _connectionGeneration,
      durableMachineId: _durableMachineId,
    ),
  );
  final clock = _Clock(_startedAt);
  final store = FirmwareActivationStore(supportRoot: supportRoot.path);
  var minted = 0;
  final delegate = _CountingDelegate(
    FirmwareManagedApplyService(
      activationStore: store,
      sessionReader: reader,
      packageAcquirer: acquirer,
      compatibilityEvaluator: _FakeEvaluator(),
      uploader: uploader,
      operationIdFactory: () => 'op-${++minted}',
    ),
  );
  final previews = installPreviews
      ? FirmwareOnlinePreviewService(
          discovery: discovery.check,
          delegate: delegate,
          clock: clock.call,
          lifetime: _lifetime,
        )
      : null;
  final authority = _Authority();
  final coordinator = installCoordinator && previews != null
      ? FirmwareOnlineOperationCoordinator<Request>(
          previews: previews,
          authority: authority,
        )
      : null;

  final app = Router().plus;
  FirmwareHandler(
    controller: controller,
    catalog: BundledFirmwareCatalog(bundle: rootBundle),
    onlinePreviews: passPreviewsToHandler ? previews : null,
    onlineOperations: coordinator,
  ).addRoutes(app);
  final server = await shelf_io.serve(
    app.call,
    InternetAddress.loopbackIPv4,
    0,
  );
  return _Harness(
    server: server,
    controller: controller,
    reader: reader,
    acquirer: acquirer,
    uploader: uploader,
    supportRoot: supportRoot,
    store: store,
    clock: clock,
    delegate: delegate,
    authority: authority,
    coordinator: coordinator,
  );
}

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  bool installCoordinator = true,
  bool installPreviews = true,
  bool passPreviewsToHandler = true,
}) async {
  final harness = await _harness(
    installCoordinator: installCoordinator,
    installPreviews: installPreviews,
    passPreviewsToHandler: passPreviewsToHandler,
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

  group('default disabled composition', () {
    test('serves no confirmation and no cancellation without one', () async {
      await _withHarness(installCoordinator: false, (harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final readsAfterPrepare = harness.reader.reads;
        final acquisitions = harness.acquirer.calls;

        for (final response in [
          await harness.confirm(operationId, harness.confirmationOf(preview)),
          await harness.cancel(operationId),
        ]) {
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'unavailable', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlineOperationRefusal.unconfigured,
            reason: response.text,
          );
          expect(response['operationId'], operationId);
        }

        expect(harness.reader.reads, readsAfterPrepare);
        expect(harness.acquirer.calls, acquisitions);
        expect(harness.uploader.transfers, 0);
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.delegate.applies, 0);
        expect(harness.recordedState(operationId), isNull);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('leaves every legacy firmware route unchanged', () async {
      await _withHarness(installCoordinator: false, (harness) async {
        final catalog = await harness.get(_firmwarePath);
        expect(catalog.statusCode, 200, reason: catalog.text);
        expect(catalog.json.containsKey('artifacts'), isTrue);

        final raw = await harness.post(_firmwarePath, '');
        expect(raw.statusCode, 400, reason: raw.text);

        final applied = await harness.post('$_firmwarePath/apply', const {
          'force': 'yes',
        });
        expect(applied.statusCode, 400, reason: applied.text);

        final cancelled = await harness.delete(_firmwarePath);
        expect(cancelled.statusCode, 202, reason: cancelled.text);
        expect(cancelled['operation'], isA<Map<String, dynamic>>());

        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final abandoned = await harness.delete('$_proposalsPath/$operationId');
        expect(abandoned.statusCode, 200, reason: abandoned.text);
        expect(abandoned['status'], 'abandoned', reason: abandoned.text);
      });
    });

    test('answers an empty-body cancellation as unavailable', () async {
      await _withHarness(installCoordinator: false, (harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final cancelled = await harness.cancel(operationId, body: _absentBody);

        expect(cancelled.statusCode, 200, reason: cancelled.text);
        expect(cancelled['status'], 'unavailable', reason: cancelled.text);
        expect(
          cancelled['reason'],
          FirmwareOnlineOperationRefusal.unconfigured,
          reason: cancelled.text,
        );
      });
    });
  });

  group('one operation owner', () {
    test('refuses a second preview owner beside the coordinator', () async {
      await _withHarness((harness) async {
        final other = FirmwareOnlinePreviewService(
          discovery: ({required family, required channel}) async =>
              FirmwareReleaseCheck(
                family: family,
                channel: channel,
                status: FirmwareReleaseCheckStatus.nonePublished,
                checkedAt: _startedAt,
                age: Duration.zero,
              ),
          delegate: _UnusedDelegate(),
        );

        expect(
          () => FirmwareHandler(
            controller: harness.controller,
            catalog: BundledFirmwareCatalog(bundle: rootBundle),
            onlinePreviews: other,
            onlineOperations: harness.coordinator!,
          ),
          throwsArgumentError,
        );
        expect(
          () => FirmwareHandler(
            controller: harness.controller,
            catalog: BundledFirmwareCatalog(bundle: rootBundle),
            discovery: other.releaseCheck,
            onlineOperations: harness.coordinator!,
          ),
          throwsArgumentError,
        );
        expect(harness.delegate.prepares, 0);
      });
    });

    test('prepares and confirms on the coordinator owner alone', () async {
      await _withHarness(passPreviewsToHandler: false, (harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final confirmed = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );

        expect(confirmed['status'], 'staged', reason: confirmed.text);
        expect(harness.delegate.prepares, 1);
        expect(harness.delegate.acknowledgements, 1);
        expect(harness.delegate.applies, 1);
        expect(harness.uploader.transfers, 1);
        expect(
          harness.recordedState(operationId),
          FirmwareActivationState.staged,
        );
      });
    });
  });

  group('request admission', () {
    test(
      'mints, dispatches and erases nothing when the authority denies',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.preview();
          final operationId = preview['operationId'] as String;
          harness.authority.admitted = {};

          final denied = await harness.confirm(
            operationId,
            harness.confirmationOf(preview),
          );

          expect(denied.statusCode, 200, reason: denied.text);
          expect(denied['status'], 'refused', reason: denied.text);
          expect(
            denied['reason'],
            FirmwareOnlineOperationRefusal.notAuthorized,
            reason: denied.text,
          );
          expect(denied['activation'], isNull);
          expect(harness.delegate.acknowledgements, 0);
          expect(harness.delegate.applies, 0);
          expect(harness.uploader.transfers, 0);
          expect(harness.uploader.erases, 0);
          expect(harness.recordedState(operationId), isNull);
          expect(harness.persistedFiles, isEmpty);

          harness.authority.admitted = {
            FirmwareOnlineOperationAction.confirm,
            FirmwareOnlineOperationAction.cancel,
          };
          final admitted = await harness.confirm(
            operationId,
            harness.confirmationOf(preview),
          );

          expect(admitted['status'], 'staged', reason: admitted.text);
          expect(harness.uploader.transfers, 1);
          expect(harness.uploader.erases, 1);
        });
      },
    );

    test('treats a throwing authority exactly like a denial', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.authority.throwOnAdmit = true;

        final confirmed = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        final cancelled = await harness.cancel(operationId);

        for (final response in [confirmed, cancelled]) {
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'refused', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlineOperationRefusal.notAuthorized,
            reason: response.text,
          );
        }
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('requires its own decision for a cancellation', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.authority.admitted = {FirmwareOnlineOperationAction.confirm};

        final confirmed = harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        final cancelled = await harness.cancel(operationId);
        final settled = await confirmed;

        expect(cancelled['status'], 'refused', reason: cancelled.text);
        expect(
          cancelled['reason'],
          FirmwareOnlineOperationRefusal.notAuthorized,
          reason: cancelled.text,
        );
        expect(settled['status'], 'staged', reason: settled.text);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 1);
      });
    });

    test('hands the authority exactly the submitted request', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        await harness.confirm(operationId, harness.confirmationOf(preview));
        await harness.cancel(operationId);

        expect(harness.authority.requests.length, 2);
        final confirmRequest = harness.authority.requests.first;
        expect(confirmRequest.action, FirmwareOnlineOperationAction.confirm);
        expect(confirmRequest.operationId, operationId);
        expect(
          confirmRequest.candidate?.releaseTag,
          preview['candidate']['releaseTag'],
        );
        expect(confirmRequest.userConfirmed, isTrue);
        expect(confirmRequest.warningCodes, preview['warningCodes']);
        expect(
          () => confirmRequest.warningCodes!.add('invented_code'),
          throwsUnsupportedError,
        );

        final cancelRequest = harness.authority.requests.last;
        expect(cancelRequest.action, FirmwareOnlineOperationAction.cancel);
        expect(cancelRequest.operationId, operationId);
        expect(cancelRequest.candidate, isNull);
        expect(cancelRequest.userConfirmed, isNull);
        expect(cancelRequest.warningCodes, isNull);
      });
    });

    test('separates identical requests by their own request context', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final body = harness.confirmationOf(preview);
        harness.authority.onlyCaller = 'owner';

        final stranger = await harness.confirm(
          operationId,
          body,
          headers: {_callerHeader: 'stranger'},
        );

        expect(stranger.statusCode, 200, reason: stranger.text);
        expect(stranger['status'], 'refused', reason: stranger.text);
        expect(
          stranger['reason'],
          FirmwareOnlineOperationRefusal.notAuthorized,
          reason: stranger.text,
        );
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);

        final owner = await harness.confirm(
          operationId,
          body,
          headers: {_callerHeader: 'owner'},
        );

        expect(owner['status'], 'staged', reason: owner.text);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 1);

        final first = harness.authority.requests.first;
        final second = harness.authority.requests.last;
        expect(second.action, first.action);
        expect(second.operationId, first.operationId);
        expect(second.userConfirmed, first.userConfirmed);
        expect(second.warningCodes, first.warningCodes);
        expect(second.candidate?.releaseTag, first.candidate?.releaseTag);
        expect(
          harness.authority.contexts.first.headers[_callerHeader],
          'stranger',
        );
        expect(harness.authority.contexts.last.headers[_callerHeader], 'owner');
      });
    });

    test('keeps another request context from cancelling it', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.authority.onlyCaller = 'owner';
        harness.uploader
          ..waitForCancellation = true
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final confirming = harness.confirm(
          operationId,
          harness.confirmationOf(preview),
          headers: {_callerHeader: 'owner'},
        );
        await harness.uploader.gateEntered!.future;

        final stranger = await harness.cancel(
          operationId,
          headers: {_callerHeader: 'stranger'},
        );

        expect(stranger.statusCode, 200, reason: stranger.text);
        expect(stranger['status'], 'refused', reason: stranger.text);
        expect(
          stranger['reason'],
          FirmwareOnlineOperationRefusal.notAuthorized,
          reason: stranger.text,
        );
        expect(harness.uploader.cancellationObserved, isFalse);

        final owner = await harness.cancel(
          operationId,
          headers: {_callerHeader: 'owner'},
        );
        expect(owner['status'], 'requested', reason: owner.text);

        harness.uploader.gate!.complete();
        final settled = await confirming;

        expect(settled['status'], 'not_started', reason: settled.text);
        expect(harness.uploader.cancellationObserved, isTrue);
        expect(harness.uploader.refusals, 1);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 0);
      });
    });
  });

  group('cancel request body', () {
    test('accepts no body and an empty object', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        for (final body in <Object?>[
          _absentBody,
          '',
          const <String, Object?>{},
        ]) {
          final response = await harness.cancel(operationId, body: body);

          expect(
            response.statusCode,
            200,
            reason: '${body.runtimeType}: ${response.text}',
          );
          expect(response['status'], 'refused', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlineOperationRefusal.cancelNotInFlight,
            reason: response.text,
          );
        }
        expect(harness.authority.requests.length, 3);
        expect(harness.uploader.transfers, 0);
      });
    });

    test('asks for its own admission decision with no body', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.authority.admitted = {FirmwareOnlineOperationAction.confirm};

        final denied = await harness.cancel(operationId, body: _absentBody);

        expect(denied['status'], 'refused', reason: denied.text);
        expect(
          denied['reason'],
          FirmwareOnlineOperationRefusal.notAuthorized,
          reason: denied.text,
        );
        final request = harness.authority.requests.single;
        expect(request.action, FirmwareOnlineOperationAction.cancel);
        expect(request.operationId, operationId);
      });
    });

    test('rejects an explicit null, a scalar and any field', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final rejected = <String, Object?>{
          'explicit null': null,
          'json array': '[]',
          'json string': '"de1-stable-v1.2.3"',
          'json number': 7,
          'json boolean': true,
          'unknown field': const <String, Object?>{'stop': 'now'},
          'echoed operation id': <String, Object?>{'operationId': operationId},
        };

        for (final entry in rejected.entries) {
          final response = await harness.cancel(operationId, body: entry.value);

          expect(
            response.statusCode,
            400,
            reason: '${entry.key}: ${response.text}',
          );
          expect(response['error'], 'invalid_request', reason: entry.key);
        }
        expect(harness.authority.requests, isEmpty);
        expect(harness.uploader.transfers, 0);
      });
    });
  });

  group('strict confirm request', () {
    test('rejects a malformed body before any effect', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final readsAfterPrepare = harness.reader.reads;
        final acquisitions = harness.acquirer.calls;
        final candidate = preview['candidate'] as Map<String, dynamic>;

        final invalid = <String, Object?>{
          'invalid json': '{not json',
          'json array': '[]',
          'json scalar': '"de1-stable-v1.2.3"',
          'empty object': <String, Object?>{},
          'force field': {...harness.confirmationOf(preview), 'force': false},
          'machine field': {
            ...harness.confirmationOf(preview),
            'machineFamily': 'de1',
          },
          'url field': {
            ...harness.confirmationOf(preview),
            'archiveUrl': 'https://example.test/firmware.zip',
          },
          'missing candidate': _withoutKey(
            harness.confirmationOf(preview),
            'candidate',
          ),
          'candidate as an array': {
            ...harness.confirmationOf(preview),
            'candidate': <Object?>[],
          },
          'candidate with a short digest': {
            ...harness.confirmationOf(preview),
            'candidate': {...candidate, 'descriptorSha256': 'abc123'},
          },
          'candidate with an unknown field': {
            ...harness.confirmationOf(preview),
            'candidate': {...candidate, 'signature': 'deadbeef'},
          },
          'missing userConfirmed': _withoutKey(
            harness.confirmationOf(preview),
            'userConfirmed',
          ),
          'userConfirmed as a string': {
            ...harness.confirmationOf(preview),
            'userConfirmed': 'true',
          },
          'missing warningCodes': _withoutKey(
            harness.confirmationOf(preview),
            'warningCodes',
          ),
          'warningCodes as a string': {
            ...harness.confirmationOf(preview),
            'warningCodes': 'reinstall_same_build',
          },
          'warningCodes with a non-string': {
            ...harness.confirmationOf(preview),
            'warningCodes': [7],
          },
          'malformed warning code': {
            ...harness.confirmationOf(preview),
            'warningCodes': ['Not A Code'],
          },
          'unbounded warning codes': {
            ...harness.confirmationOf(preview),
            'warningCodes': List<String>.generate(
              firmwareManagedMaxWarningCodes + 1,
              (index) => 'code_$index',
            ),
          },
        };

        for (final entry in invalid.entries) {
          final response = await harness.confirm(operationId, entry.value);

          expect(
            response.statusCode,
            400,
            reason: '${entry.key} must be rejected: ${response.text}',
          );
          expect(response['error'], 'invalid_request', reason: entry.key);
        }

        expect(harness.reader.reads, readsAfterPrepare);
        expect(harness.acquirer.calls, acquisitions);
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('rejects a malformed operation id path component', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final body = harness.confirmationOf(preview);

        final confirmed = await harness.confirm('%FF', body);
        final cancelled = await harness.cancel('%FF');

        expect(confirmed.statusCode, 400, reason: confirmed.text);
        expect(cancelled.statusCode, 400, reason: cancelled.text);
        expect(harness.uploader.transfers, 0);

        final own = await harness.confirm(operationId, body);
        expect(own['status'], 'staged', reason: own.text);
      });
    });

    test('refuses a cancellation body that carries any field', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final refused = await harness.cancel(
          operationId,
          body: const {'force': true},
        );

        expect(refused.statusCode, 400, reason: refused.text);
        expect(harness.uploader.transfers, 0);
      });
    });
  });

  group('consent, candidate and warnings', () {
    test(
      'refuses a confirmation that is not an explicit affirmation',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.preview();
          final operationId = preview['operationId'] as String;

          final response = await harness.confirm(
            operationId,
            harness.confirmationOf(preview, userConfirmed: false),
          );

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'refused', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlineConfirmRefusal.confirmationRequired,
            reason: response.text,
          );
          expect(harness.delegate.acknowledgements, 0);
          expect(harness.uploader.transfers, 0);
        });
      },
    );

    test('refuses a candidate that is not the previewed one', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final candidate = preview['candidate'] as Map<String, dynamic>;

        final response = await harness.confirm(
          operationId,
          harness.confirmationOf(
            preview,
            candidate: {...candidate, 'releaseId': 4243},
          ),
        );

        expect(response['status'], 'refused', reason: response.text);
        expect(
          response['reason'],
          FirmwareOnlineConfirmRefusal.candidateMismatch,
          reason: response.text,
        );
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
      });
    });

    test('refuses warnings that are not exactly the previewed ones', () async {
      await _withHarness((harness) async {
        harness.reader.evidence = FirmwareManagedMachineEvidence(
          family: FirmwareReleaseFamily.de1,
          model: 'DE1Pro',
          durableMachineId: _durableMachineId,
          sessionId: _sessionId,
          connectionGeneration: _connectionGeneration,
          installedBuild: 1358,
          installedSourceCommit: 'abc1234',
          installedSourceDirty: false,
        );
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final warnings = (preview['warningCodes'] as List).cast<String>();
        expect(warnings, isNotEmpty);

        final cases = <String, Object?>{
          'a missing code': warnings.sublist(1),
          'an additional code': [...warnings, 'invented_code'],
        };
        for (final entry in cases.entries) {
          final response = await harness.confirm(
            operationId,
            harness.confirmationOf(preview, warningCodes: entry.value),
          );
          expect(response['status'], 'refused', reason: entry.key);
          expect(
            response['reason'],
            FirmwareOnlineConfirmRefusal.warningsMismatch,
            reason: '${entry.key}: ${response.text}',
          );
        }

        final duplicate = await harness.confirm(
          operationId,
          harness.confirmationOf(
            preview,
            warningCodes: [warnings.first, ...warnings],
          ),
        );
        expect(duplicate['status'], 'refused', reason: duplicate.text);
        expect(
          duplicate['reason'],
          FirmwareOnlineConfirmRefusal.warningsDuplicate,
          reason: duplicate.text,
        );
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('refuses an unknown, stale or unrelated operation id', () async {
      await _withHarness((harness) async {
        final stale = await harness.preview();
        await harness.delete('$_proposalsPath/${stale['operationId']}');
        final current = await harness.preview();

        final responses = [
          await harness.confirm(
            stale['operationId'] as String,
            harness.confirmationOf(current),
          ),
          await harness.confirm(
            'op-unrelated',
            harness.confirmationOf(current),
          ),
        ];

        for (final response in responses) {
          expect(response['status'], 'refused', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlinePreviewRefusal.unknownOperation,
            reason: response.text,
          );
        }
        expect(harness.delegate.acknowledgements, 0);
        expect(harness.uploader.transfers, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });
  });

  group('one admitted confirmation', () {
    test(
      'stages a verified transfer without claiming an active version',
      () async {
        await _withHarness((harness) async {
          final preview = await harness.preview();
          final operationId = preview['operationId'] as String;

          final response = await harness.confirm(
            operationId,
            harness.confirmationOf(preview),
          );

          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'staged', reason: response.text);
          expect(response['reason'], isNull);
          expect(response['operationId'], operationId);
          expect(response['activation'], {
            'state': 'staged',
            'requiresFreshReadback': true,
          });
          expect(response.json.containsKey('detail'), isFalse);
          for (final marker in [
            _sessionId,
            _durableMachineId,
            'githubusercontent',
          ]) {
            expect(response.text, isNot(contains(marker)));
          }
          expect(harness.uploader.transfers, 1);
          expect(harness.uploader.erases, 1);
          expect(
            harness.recordedState(operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test('refuses a duplicate confirmation while one is in flight', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final body = harness.confirmationOf(preview);
        harness.uploader
          ..waitForCancellation = true
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final first = harness.confirm(operationId, body);
        await harness.uploader.gateEntered!.future;
        final duplicate = await harness.confirm(operationId, body);

        expect(duplicate.statusCode, 200, reason: duplicate.text);
        expect(duplicate['status'], 'refused', reason: duplicate.text);
        expect(
          duplicate['reason'],
          FirmwareOnlineConfirmRefusal.confirmInProgress,
          reason: duplicate.text,
        );
        expect(harness.authority.requests.length, 2);

        final stopped = await harness.cancel(operationId);
        expect(stopped['status'], 'requested', reason: stopped.text);

        harness.uploader.gate!.complete();
        final settled = await first;
        expect(settled['status'], 'not_started', reason: settled.text);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 0);
      });
    });

    test('never confirms the same preview twice', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final body = harness.confirmationOf(preview);

        final first = await harness.confirm(operationId, body);
        expect(first['status'], 'staged', reason: first.text);

        final repeated = await harness.confirm(operationId, body);

        expect(repeated['status'], 'refused', reason: repeated.text);
        expect(
          repeated['reason'],
          FirmwareOnlinePreviewRefusal.unknownOperation,
          reason: repeated.text,
        );
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 1);
      });
    });
  });

  group('operation-scoped cancellation', () {
    test('requests a stop instead of claiming one', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.uploader
          ..waitForCancellation = true
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final confirming = harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        await harness.uploader.gateEntered!.future;

        final first = await harness.cancel(operationId);
        final repeated = await harness.cancel(operationId);

        for (final response in [first, repeated]) {
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'requested', reason: response.text);
          expect(response['reason'], isNull);
          expect(response['operationId'], operationId);
          expect(response.json.containsKey('detail'), isFalse);
        }
        expect(harness.uploader.cancellationObserved, isFalse);

        harness.uploader.gate!.complete();
        final settled = await confirming;

        expect(settled['status'], 'not_started', reason: settled.text);
        expect(
          settled['reason'],
          FirmwareOnlineConfirmRefusal.transferNotStarted,
          reason: settled.text,
        );
        expect(harness.uploader.cancellationObserved, isTrue);
        expect(harness.uploader.refusals, 1);
        expect(harness.uploader.erases, 0);
        expect(harness.recordedState(operationId), isNull);
      });
    });

    test('leaves another operation and its transfer untouched', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.uploader
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final confirming = harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        await harness.uploader.gateEntered!.future;

        final unrelated = await harness.cancel('op-unrelated');
        final stale = await harness.cancel('op-0');

        for (final response in [unrelated, stale]) {
          expect(response['status'], 'refused', reason: response.text);
          expect(
            response['reason'],
            FirmwareOnlineOperationRefusal.cancelNotInFlight,
            reason: response.text,
          );
        }
        expect(harness.uploader.cancellationObserved, isFalse);

        harness.uploader.gate!.complete();
        final settled = await confirming;
        expect(settled['status'], 'staged', reason: settled.text);
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 1);
      });
    });

    test('refuses a cancellation with no admitted confirmation', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final beforeConfirm = await harness.cancel(operationId);

        expect(beforeConfirm.statusCode, 200, reason: beforeConfirm.text);
        expect(beforeConfirm['status'], 'refused', reason: beforeConfirm.text);
        expect(
          beforeConfirm['reason'],
          FirmwareOnlineOperationRefusal.cancelNotInFlight,
          reason: beforeConfirm.text,
        );
        expect(harness.uploader.transfers, 0);

        final confirmed = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        expect(confirmed['status'], 'staged', reason: confirmed.text);

        final late = await harness.cancel(operationId);
        expect(late['status'], 'refused', reason: late.text);
        expect(
          late['reason'],
          FirmwareOnlineOperationRefusal.cancelNotInFlight,
          reason: late.text,
        );
        expect(harness.uploader.transfers, 1);
        expect(
          harness.recordedState(operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test('keeps a post-erase ambiguity indeterminate without replay', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final body = harness.confirmationOf(preview);
        harness.uploader
          ..loseAfterErase = true
          ..eraseReached = Completer<void>();

        final confirming = harness.confirm(operationId, body);
        await harness.uploader.eraseReached!.future;

        final stopped = await harness.cancel(operationId);
        expect(stopped['status'], 'requested', reason: stopped.text);

        final settled = await confirming;

        expect(settled.statusCode, 200, reason: settled.text);
        expect(settled['status'], 'indeterminate', reason: settled.text);
        expect(
          settled['reason'],
          FirmwareOnlineConfirmRefusal.transferIndeterminate,
          reason: settled.text,
        );
        expect(settled['activation'], {
          'state': 'transfer_intent',
          'requiresFreshReadback': true,
        });
        expect(harness.uploader.erases, 1);
        expect(
          harness.recordedState(operationId),
          FirmwareActivationState.transferIntent,
        );

        final replay = await harness.confirm(operationId, body);

        expect(replay['status'], 'refused', reason: replay.text);
        expect(
          replay['reason'],
          FirmwareOnlinePreviewRefusal.unknownOperation,
          reason: replay.text,
        );
        expect(harness.uploader.transfers, 1);
        expect(harness.uploader.erases, 1);
        expect(
          harness.recordedState(operationId),
          FirmwareActivationState.transferIntent,
        );
      });
    });
  });

  group('activation projection', () {
    test('reports only a recorded intent or a staged record', () {
      expect(
        projectOnlineActivation(FirmwareActivationState.transferIntent)
            ?.toJson(),
        {'state': 'transfer_intent', 'requiresFreshReadback': true},
      );
      expect(
        projectOnlineActivation(FirmwareActivationState.staged)?.toJson(),
        {'state': 'staged', 'requiresFreshReadback': true},
      );
      expect(projectOnlineActivation(null), isNull);
    });

    test('withholds a historically verified activation', () {
      expect(
        projectOnlineActivation(FirmwareActivationState.verifiedActive),
        isNull,
        reason:
            'this route performs no fresh readback, so it cannot report '
            'an activation, and it must not substitute a different outcome',
      );
    });
  });

  group('openapi response bodies', () {
    final spec =
        loadYaml(File('assets/api/rest_v1.yml').readAsStringSync()) as YamlMap;
    final schemas = (spec['components'] as YamlMap)['schemas'] as YamlMap;

    void expectDocumented(
      Map<String, dynamic> body,
      String schema,
      String scenario,
    ) {
      final node = schemas[schema] as YamlMap;
      expect(
        _openApiValidates(body, node, schemas),
        isTrue,
        reason: '$scenario body violates $schema: ${jsonEncode(body)}',
      );
    }

    test('accepts every documented confirm and cancel outcome', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final denied = await harness.cancel(operationId);
        expectDocumented(denied.json, 'FirmwareOnlineCancelResult', 'refused');

        final staged = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        expect(staged['status'], 'staged');
        expectDocumented(staged.json, 'FirmwareOnlineConfirmResult', 'staged');

        final repeated = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        expect(repeated['status'], 'refused');
        expectDocumented(
          repeated.json,
          'FirmwareOnlineConfirmResult',
          'refused',
        );
      });

      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        harness.uploader
          ..waitForCancellation = true
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final confirming = harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        await harness.uploader.gateEntered!.future;
        final requested = await harness.cancel(operationId);
        expect(requested['status'], 'requested');
        expectDocumented(
          requested.json,
          'FirmwareOnlineCancelResult',
          'requested',
        );

        harness.uploader.gate!.complete();
        final notStarted = await confirming;
        expect(notStarted['status'], 'not_started');
        expectDocumented(
          notStarted.json,
          'FirmwareOnlineConfirmResult',
          'not_started',
        );
      });

      await _withHarness(installCoordinator: false, (harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;

        final confirmed = await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        );
        final cancelled = await harness.cancel(operationId);

        expect(confirmed['status'], 'unavailable');
        expectDocumented(
          confirmed.json,
          'FirmwareOnlineConfirmResult',
          'unconfigured',
        );
        expectDocumented(
          cancelled.json,
          'FirmwareOnlineCancelResult',
          'unconfigured',
        );
      });
    });

    test('rejects confirm bodies the documented schema must refuse', () async {
      await _withHarness((harness) async {
        final preview = await harness.preview();
        final operationId = preview['operationId'] as String;
        final staged = (await harness.confirm(
          operationId,
          harness.confirmationOf(preview),
        )).json;

        final rejected = <String, Map<String, dynamic>>{
          'unknown status': {...staged, 'status': 'active'},
          'missing status': _withoutKey(staged, 'status'),
          'success claiming an active version': {...staged, 'active': true},
          'activation claiming a verified active version': {
            ...staged,
            'activation': {
              'state': 'verified_active',
              'requiresFreshReadback': true,
            },
          },
          'activation without a required fresh readback': {
            ...staged,
            'activation': {'state': 'staged', 'requiresFreshReadback': false},
          },
          'activation leaking the record': {
            ...staged,
            'activation': {
              'state': 'staged',
              'requiresFreshReadback': true,
              'operationId': operationId,
            },
          },
          'raw detail': {...staged, 'detail': 'upload_failed: SocketException'},
          'missing operationId': _withoutKey(staged, 'operationId'),
        };

        final accepted = <String, Map<String, dynamic>>{
          'recorded intent': {
            ...staged,
            'activation': {
              'state': 'transfer_intent',
              'requiresFreshReadback': true,
            },
          },
          'staged record': staged,
        };
        for (final entry in accepted.entries) {
          expect(
            _openApiValidates(
              entry.value,
              schemas['FirmwareOnlineConfirmResult'] as YamlMap,
              schemas,
            ),
            isTrue,
            reason: '${entry.key} must be accepted: ${jsonEncode(entry.value)}',
          );
        }

        for (final entry in rejected.entries) {
          expect(
            _openApiValidates(
              entry.value,
              schemas['FirmwareOnlineConfirmResult'] as YamlMap,
              schemas,
            ),
            isFalse,
            reason: '${entry.key} must be rejected: ${jsonEncode(entry.value)}',
          );
        }
      });
    });

    test('documents both operations with a strict request', () {
      final paths = spec['paths'] as YamlMap;
      for (final path in [
        '$_proposalsPath/{operationId}/confirm',
        '$_proposalsPath/{operationId}/cancel',
      ]) {
        final operations = paths[path] as YamlMap?;
        expect(operations, isNotNull, reason: '$path must be documented');
        expect(operations!.keys.toList(), ['post'], reason: path);
      }

      final request =
          (((((paths['$_proposalsPath/{operationId}/confirm']
                                  as YamlMap)['post']
                              as YamlMap)['requestBody']
                          as YamlMap)['content']
                      as YamlMap)['application/json']
                  as YamlMap)['schema']
              as YamlMap;
      final requestSchema =
          (schemas[request['\$ref'].toString().split('/').last]) as YamlMap;
      expect(requestSchema['additionalProperties'], isFalse);
      expect(
        requestSchema['required'],
        containsAll(<String>['candidate', 'userConfirmed', 'warningCodes']),
      );
      final properties = requestSchema['properties'] as YamlMap;
      expect(
        (properties['candidate'] as YamlMap)['\$ref'],
        '#/components/schemas/FirmwareOnlineCandidateIdentity',
      );
      expect((properties['userConfirmed'] as YamlMap)['type'], 'boolean');
      final warnings = properties['warningCodes'] as YamlMap;
      expect(warnings['type'], 'array');
      expect(warnings['maxItems'], firmwareManagedMaxWarningCodes);
    });

    test('documents the null-only fields of both results', () {
      const nullableFields = <String, List<String>>{
        'FirmwareOnlineConfirmResult': ['reason', 'activation'],
        'FirmwareOnlineCancelResult': ['reason'],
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
            reason: '${entry.key}.$field needs one explicit null alternative',
          );
        }
      }
    });
  });
}

Map<String, dynamic> _withoutKey(Map<String, Object?> body, String key) =>
    {...body}..remove(key);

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
/// `additionalProperties`. Same subset validator as the prepare route test.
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
