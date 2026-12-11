import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/services/firmware/bundled_firmware_catalog.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_coordinator.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/webserver/firmware_handler.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:yaml/yaml.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../unit/services/firmware/release_fixtures.dart';

const String _proposalsPath = '/api/v1/machine/firmware/online/proposals';

/// The header the injected authority reads its caller evidence from.
const String _callerHeader = 'x-test-caller';

/// A request sent with no body at all, as distinct from `{}` or JSON `null`.
const Object _absentBody = Object();

const String _operationId = 'activation-op-1';
const String _otherOperationId = 'activation-op-2';
const String _durableMachineId = 'DE1-0042-OPAQUE';
const String _otherDurableMachineId = 'DE1-0043-OPAQUE';
const String _model = 'DE1Pro';
const String _sessionId = 'session-activation-route';
const int _connectionGeneration = 4;

final DateTime _startedAt = DateTime.utc(2026, 7, 8, 9, 10, 11, 120);
final DateTime _stagedAt = _startedAt.add(const Duration(minutes: 3));

FirmwareActivationPin _pin({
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

FirmwareActivationTarget _target({
  String model = _model,
  String? durableMachineId = _durableMachineId,
}) => FirmwareActivationTarget(
  family: FirmwareReleaseFamily.de1,
  model: model,
  durableMachineId: durableMachineId,
);

/// A readback taken by an app process that started after the transfer.
FirmwareActivationObservation _afterRestartObservation() =>
    FirmwareActivationObservation(
      sessionId: _sessionId,
      connectionGeneration: _connectionGeneration,
      processStartedAt: _stagedAt.add(const Duration(hours: 1)),
      sessionConnectedAt: _stagedAt.add(const Duration(hours: 1, seconds: 1)),
      observedAt: _stagedAt.add(const Duration(hours: 1, seconds: 2)),
    );

/// A readback from a session that connected after the transfer, in the same
/// process that recorded it.
FirmwareActivationObservation _afterReconnectObservation() =>
    FirmwareActivationObservation(
      sessionId: _sessionId,
      connectionGeneration: _connectionGeneration,
      processStartedAt: _stagedAt.subtract(const Duration(hours: 2)),
      sessionConnectedAt: _stagedAt.add(const Duration(seconds: 30)),
      observedAt: _stagedAt.add(const Duration(seconds: 45)),
    );

/// A readback that cannot be placed after the transfer.
FirmwareActivationObservation _staleObservation() =>
    FirmwareActivationObservation(
      sessionId: _sessionId,
      connectionGeneration: _connectionGeneration,
      processStartedAt: _stagedAt.subtract(const Duration(hours: 2)),
      sessionConnectedAt: _stagedAt.subtract(const Duration(hours: 1)),
      observedAt: _stagedAt.subtract(const Duration(minutes: 1)),
    );

FirmwareActivationReadback _readback({
  FirmwareReleaseFamily? family = FirmwareReleaseFamily.de1,
  String? model = _model,
  String? durableMachineId = _durableMachineId,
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
  observation: observation ?? _afterRestartObservation(),
);

FirmwareActivationExpectation _expectation({
  FirmwareActivationPin? pin,
  bool supported = true,
  String revision = fixtureSourceCommit,
  bool dirty = false,
}) => FirmwareActivationExpectation(
  pin: pin ?? _pin(),
  source: supported
      ? FirmwareActivationSupportedSourceExpectation(
          revision: revision,
          dirty: dirty,
        )
      : FirmwareActivationUnsupportedSourceExpectation(
          'this profile states no source identity for the candidate',
        ),
);

/// One readback and the recheck of the connection it was taken from.
final class _CaptureLease implements FirmwareActivationCaptureLease {
  int checks = 0;

  /// Answers by check number, so a test can lose the connection between the
  /// capture and the terminal write.
  bool Function(int check)? answer;

  @override
  bool get isLive {
    checks++;
    return answer?.call(checks) ?? true;
  }
}

/// Injected profile and machine evidence. It records every question the
/// coordinator asks and answers only what the test set, so a route can never
/// read a machine, a profile or a session of its own.
final class _EvidenceSource implements FirmwareActivationEvidenceSource {
  FirmwareActivationExpectation? expectation = _expectation();
  FirmwareActivationReadback? readback = _readback();
  final _CaptureLease lease = _CaptureLease();

  int expectationCalls = 0;
  int captures = 0;
  final List<FirmwareActivationPin> capturedPins = [];

  bool throwOnExpectation = false;

  /// Holds every capture until it is released, so a test can act on the durable
  /// record while one readback is in flight.
  Completer<void>? gate;
  Completer<void>? gateEntered;

  /// Runs inside the capture, before it answers.
  Future<void> Function()? onCapture;

  @override
  FirmwareActivationExpectation? expectationFor(FirmwareActivationPin pin) {
    expectationCalls++;
    if (throwOnExpectation) throw StateError('no profile evidence');
    return expectation;
  }

  @override
  Future<FirmwareActivationCapturedReadback?> capture({
    required FirmwareActivationPin pin,
  }) async {
    captures++;
    capturedPins.add(pin);
    await onCapture?.call();
    final pending = gate;
    if (pending != null) {
      final entered = gateEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
      await pending.future;
    }
    final captured = readback;
    return captured == null
        ? null
        : FirmwareActivationCapturedReadback(readback: captured, lease: lease);
  }
}

/// The injected request authority. It records every validated request and the
/// server-side context it was given, and answers with an explicit decision, so a
/// denial, a throw, a per-action decision and a per-caller decision can each be
/// exercised without touching a production composition.
final class _Authority implements FirmwareActivationAuthority<Request> {
  final List<FirmwareActivationRequest> requests = [];
  final List<Request> contexts = [];

  Set<FirmwareActivationAction> admitted = {
    FirmwareActivationAction.status,
    FirmwareActivationAction.reconcile,
  };

  /// When set, only a request whose caller header carries this value is
  /// admitted, so two requests with identical bodies stay distinguishable.
  String? onlyCaller;

  bool throwOnAdmit = false;

  List<FirmwareActivationAction> get actions =>
      requests.map((request) => request.action).toList();

  @override
  FirmwareActivationAdmission admit(
    FirmwareActivationRequest request,
    Request context,
  ) {
    requests.add(request);
    contexts.add(context);
    if (throwOnAdmit) throw StateError('the authority is unavailable');
    final only = onlyCaller;
    if (only != null && context.headers[_callerHeader] != only) {
      return FirmwareActivationAdmission.denied;
    }
    return admitted.contains(request.action)
        ? FirmwareActivationAdmission.admitted
        : FirmwareActivationAdmission.denied;
  }
}

/// Injected storage faults at the exact boundaries the durable store depends on.
final class _FaultyOperations implements FirmwareActivationFileOperations {
  _FaultyOperations({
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

final class _Harness {
  _Harness({
    required this.server,
    required this.controller,
    required this.supportRoot,
    required this.ownsRoot,
    required this.clock,
    required this.evidence,
    required this.authority,
    required this.coordinator,
  });

  final HttpServer server;
  final De1Controller controller;
  final Directory supportRoot;
  final bool ownsRoot;
  final _Clock clock;
  final _EvidenceSource evidence;
  final _Authority authority;
  final FirmwareActivationCoordinator<Request>? coordinator;
  final http.Client client = http.Client();

  Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<_RestResponse> get(String path) async =>
      _RestResponse(await client.get(url(path)));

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

  String activationPath(String segment) =>
      '$_proposalsPath/$segment/activation';

  /// A store without injected faults, used only to seed the fixture and to
  /// inspect what the routes left behind.
  FirmwareActivationStore healthyStore() =>
      FirmwareActivationStore(supportRoot: supportRoot.path, now: clock.call);

  File get stateFile => File(
    p.join(
      supportRoot.path,
      firmwareActivationDirectoryName,
      firmwareActivationFileName,
    ),
  );

  String? get recordedBytes =>
      stateFile.existsSync() ? stateFile.readAsStringSync() : null;

  FirmwareActivationState? recordedState(String operationId) {
    final lookup = healthyStore().readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record.state : null;
  }

  int? recordedStagedAtMillis(String operationId) {
    final lookup = healthyStore().readForOperation(operationId);
    return lookup is FirmwareActivationFound
        ? lookup.record.stagedAtMillis
        : null;
  }

  List<String> get persistedFiles =>
      supportRoot
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path)
          .toList()
        ..sort();

  void seedIntent({
    String operationId = _operationId,
    FirmwareActivationTarget? target,
    FirmwareActivationPin? pin,
  }) {
    healthyStore().recordTransferIntent(
      operationId: operationId,
      target: target ?? _target(),
      pin: pin ?? _pin(),
    );
  }

  void seedStaged({
    String operationId = _operationId,
    FirmwareActivationTarget? target,
    FirmwareActivationPin? pin,
  }) {
    seedIntent(operationId: operationId, target: target, pin: pin);
    clock.advance(const Duration(minutes: 3));
    healthyStore().recordStaged(
      operationId: operationId,
      target: target ?? _target(),
      pin: pin ?? _pin(),
    );
  }

  void seedVerified({
    String operationId = _operationId,
    FirmwareActivationTarget? target,
    FirmwareActivationPin? pin,
  }) {
    seedStaged(operationId: operationId, target: target, pin: pin);
    healthyStore().recordVerifiedActive(
      operationId: operationId,
      target: target ?? _target(),
      pin: pin ?? _pin(),
    );
  }

  void writeRecord(Object body) {
    final file = stateFile;
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(body is String ? body : jsonEncode(body));
  }

  /// Replaces the durable record with a staged operation of the same pinned
  /// candidate for another machine, as a concurrent writer would.
  Future<void> replaceWithStagedForOtherMachine() async {
    final otherRoot = await Directory.systemTemp.createTemp('replacement-');
    try {
      final otherTarget = _target(durableMachineId: _otherDurableMachineId);
      final other = FirmwareActivationStore(
        supportRoot: otherRoot.path,
        now: clock.call,
      );
      other.recordTransferIntent(
        operationId: _operationId,
        target: otherTarget,
        pin: _pin(),
      );
      other.recordStaged(
        operationId: _operationId,
        target: otherTarget,
        pin: _pin(),
      );
      final replacement = File(
        p.join(
          otherRoot.path,
          firmwareActivationDirectoryName,
          firmwareActivationFileName,
        ),
      );
      stateFile.parent.createSync(recursive: true);
      stateFile.writeAsStringSync(replacement.readAsStringSync());
    } finally {
      await otherRoot.delete(recursive: true);
    }
  }

  /// Rewrites the durable record as the same operation, target and pinned
  /// candidate, staged at a later millisecond, as a concurrent writer would.
  Future<void> restageSameRecordLater() async {
    final otherRoot = await Directory.systemTemp.createTemp('restaged-');
    try {
      final later = _stagedAt.add(const Duration(minutes: 1));
      final other = FirmwareActivationStore(
        supportRoot: otherRoot.path,
        now: () => later,
      );
      other.recordTransferIntent(
        operationId: _operationId,
        target: _target(),
        pin: _pin(),
      );
      other.recordStaged(
        operationId: _operationId,
        target: _target(),
        pin: _pin(),
      );
      final replacement = File(
        p.join(
          otherRoot.path,
          firmwareActivationDirectoryName,
          firmwareActivationFileName,
        ),
      );
      stateFile.parent.createSync(recursive: true);
      stateFile.writeAsStringSync(replacement.readAsStringSync());
    } finally {
      await otherRoot.delete(recursive: true);
    }
  }

  /// Rewrites the recorded operation as staged at [stagedAtMillis], changing
  /// nothing else, synchronously, as a concurrent writer would.
  void restageSameRecordAtSync(int stagedAtMillis) {
    final decoded = jsonDecode(stateFile.readAsStringSync());
    final records = ((decoded as Map<String, dynamic>)['records'] as List)
        .cast<Map<String, dynamic>>();
    for (final record in records) {
      if (record['operationId'] == _operationId) {
        record['stagedAtMillis'] = stagedAtMillis;
      }
    }
    stateFile.writeAsStringSync(jsonEncode(decoded));
  }

  Future<void> close() async {
    client.close();
    await server.close(force: true);
    controller.dispose();
    if (ownsRoot && supportRoot.existsSync()) {
      await supportRoot.delete(recursive: true);
    }
  }
}

Future<_Harness> _harness({
  Directory? root,
  bool installCoordinator = true,
  FirmwareActivationFileOperations? storeOperations,
}) async {
  final ownsRoot = root == null;
  final supportRoot =
      root ??
      await Directory.systemTemp.createTemp('firmware-activation-route-');
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  final controller = De1Controller(controller: devices);
  final clock = _Clock(_startedAt);
  final operations =
      storeOperations ?? const IoFirmwareActivationFileOperations();
  final store = FirmwareActivationStore(
    supportRoot: supportRoot.path,
    operations: operations,
    now: clock.call,
  );
  final evidence = _EvidenceSource();
  final authority = _Authority();
  final coordinator = installCoordinator
      ? FirmwareActivationCoordinator<Request>(
          store: store,
          evidence: evidence,
          authority: authority,
        )
      : null;

  final app = Router().plus;
  FirmwareHandler(
    controller: controller,
    catalog: BundledFirmwareCatalog(bundle: rootBundle),
    onlineActivation: coordinator,
  ).addRoutes(app);
  final server = await shelf_io.serve(
    app.call,
    InternetAddress.loopbackIPv4,
    0,
  );
  return _Harness(
    server: server,
    controller: controller,
    supportRoot: supportRoot,
    ownsRoot: ownsRoot,
    clock: clock,
    evidence: evidence,
    authority: authority,
    coordinator: coordinator,
  );
}

Future<void> _withHarness(
  Future<void> Function(_Harness harness) body, {
  bool installCoordinator = true,
  FirmwareActivationFileOperations? storeOperations,
}) async {
  final harness = await _harness(
    installCoordinator: installCoordinator,
    storeOperations: storeOperations,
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
    test('serves neither activation outcome without a coordinator', () async {
      await _withHarness(installCoordinator: false, (harness) async {
        final status = await harness.get(harness.activationPath(_operationId));
        final reconcile = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        for (final response in [status, reconcile]) {
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'unavailable', reason: response.text);
          expect(
            response['reason'],
            'operation_unconfigured',
            reason: response.text,
          );
          expect(response['operationId'], _operationId);
        }

        expect(harness.evidence.captures, 0);
        expect(harness.evidence.expectationCalls, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test('validates the request before reporting no capability', () async {
      await _withHarness(installCoordinator: false, (harness) async {
        final unknown = await harness.post(
          harness.activationPath(_operationId),
          const {'force': true},
        );
        final scalar = await harness.post(
          harness.activationPath(_operationId),
          'null',
        );

        expect(unknown.statusCode, 400, reason: unknown.text);
        expect(scalar.statusCode, 400, reason: scalar.text);
        expect(harness.evidence.captures, 0);
      });
    });
  });

  group('opaque operation id', () {
    test('decodes the path component once', () async {
      await _withHarness((harness) async {
        const encodedId = 'activation-op%2Fone';
        harness.seedStaged(operationId: encodedId);

        final decoded = await harness.get(
          harness.activationPath(Uri.encodeComponent(encodedId)),
        );
        final twice = await harness.get(
          harness.activationPath(
            Uri.encodeComponent(Uri.encodeComponent(encodedId)),
          ),
        );

        expect(decoded['status'], 'staged', reason: decoded.text);
        expect(decoded['operationId'], encodedId);
        expect(twice['status'], 'unknown_operation', reason: twice.text);
      });
    });
  });

  group('request-context authorization', () {
    test(
      'requires a separate decision for status and for reconciliation',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          harness.authority.admitted = {FirmwareActivationAction.status};

          final status = await harness.get(
            harness.activationPath(_operationId),
          );
          final refused = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(status['status'], 'staged', reason: status.text);
          expect(refused['status'], 'refused', reason: refused.text);
          expect(refused['reason'], 'not_authorized', reason: refused.text);
          expect(harness.evidence.captures, 0);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );

          harness.authority.admitted = {FirmwareActivationAction.reconcile};
          final deniedStatus = await harness.get(
            harness.activationPath(_operationId),
          );
          final verified = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(
            deniedStatus['status'],
            'unavailable',
            reason: deniedStatus.text,
          );
          expect(deniedStatus['reason'], 'not_authorized');
          expect(verified['status'], 'verified_active', reason: verified.text);
          expect(harness.authority.actions, [
            FirmwareActivationAction.status,
            FirmwareActivationAction.reconcile,
            FirmwareActivationAction.status,
            FirmwareActivationAction.reconcile,
          ]);
        });
      },
    );

    test(
      'answers a throwing authority closed without reading evidence',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final before = harness.recordedBytes;
          harness.authority.throwOnAdmit = true;

          final status = await harness.get(
            harness.activationPath(_operationId),
          );
          final reconcile = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(status['status'], 'unavailable', reason: status.text);
          expect(status['reason'], 'not_authorized');
          expect(reconcile['status'], 'refused', reason: reconcile.text);
          expect(reconcile['reason'], 'not_authorized');
          expect(harness.evidence.captures, 0);
          expect(harness.evidence.expectationCalls, 0);
          expect(harness.recordedBytes, before);
        });
      },
    );

    test('separates two identical requests by their request context', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.authority.onlyCaller = 'trusted-skin';

        final untrusted = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        final trusted = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
          headers: const {_callerHeader: 'trusted-skin'},
        );

        expect(untrusted['status'], 'refused', reason: untrusted.text);
        expect(untrusted['reason'], 'not_authorized');
        expect(trusted['status'], 'verified_active', reason: trusted.text);
        expect(harness.authority.requests.length, 2);
        expect(
          identical(
            harness.authority.contexts[0],
            harness.authority.contexts[1],
          ),
          isFalse,
        );
        expect(harness.authority.contexts[0].headers[_callerHeader], isNull);
        expect(
          harness.authority.contexts[1].headers[_callerHeader],
          'trusted-skin',
        );
      });
    });
  });

  group('durable status', () {
    test('reports an unknown operation without recording anything', () async {
      await _withHarness((harness) async {
        final response = await harness.get(
          harness.activationPath(_otherOperationId),
        );

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'unknown_operation', reason: response.text);
        expect(response['reason'], isNull);
        expect(response['operationId'], _otherOperationId);
        expect(harness.persistedFiles, isEmpty);
      });
    });

    test(
      'reports a transfer intent as indeterminate on this and a later run',
      () async {
        final first = await _harness();
        try {
          first.seedIntent();
          first.seedStaged(
            operationId: _otherOperationId,
            target: _target(durableMachineId: _otherDurableMachineId),
          );
          final intent = await first.get(first.activationPath(_operationId));

          expect(intent['status'], 'transfer_indeterminate');
          expect(intent['reason'], isNull);
          expect(
            first.recordedState(_operationId),
            FirmwareActivationState.transferIntent,
          );
          expect(
            first.recordedState(_otherOperationId),
            FirmwareActivationState.staged,
          );

          final restarted = await _harness(root: first.supportRoot);
          try {
            final afterRestart = await restarted.get(
              restarted.activationPath(_operationId),
            );
            final staged = await restarted.get(
              restarted.activationPath(_otherOperationId),
            );

            expect(afterRestart['status'], 'transfer_indeterminate');
            expect(staged['status'], 'staged', reason: staged.text);
            expect(restarted.evidence.captures, 0);
            expect(restarted.evidence.expectationCalls, 0);
          } finally {
            await restarted.close();
          }
          expect(
            first.recordedState(_operationId),
            FirmwareActivationState.transferIntent,
          );
          expect(
            first.recordedState(_otherOperationId),
            FirmwareActivationState.staged,
          );
        } finally {
          await first.close();
        }
      },
    );

    test('reports a staged record as awaiting a fresh readback', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        final before = harness.recordedBytes;

        final response = await harness.get(
          harness.activationPath(_operationId),
        );

        expect(response['status'], 'staged', reason: response.text);
        expect(response['reason'], isNull);
        expect(harness.evidence.captures, 0);
        expect(harness.recordedBytes, before);
        expect(response.text, isNot(contains(_durableMachineId)));
        expect(response.text, isNot(contains(harness.supportRoot.path)));
      });
    });

    test('reports historical verification as never running now', () async {
      await _withHarness((harness) async {
        harness.seedVerified();
        final before = harness.recordedBytes;

        final response = await harness.get(
          harness.activationPath(_operationId),
        );

        expect(
          response['status'],
          'verified_previously',
          reason: response.text,
        );
        expect(response.text, isNot(contains('verified_active')));
        expect(response.text, isNot(contains('running')));
        expect(harness.evidence.captures, 0);
        expect(harness.recordedBytes, before);
      });
    });

    test('reports an unreadable record without any raw detail', () async {
      await _withHarness((harness) async {
        harness.writeRecord('{"schemaVersion": 1, "records": [');

        final malformed = await harness.get(
          harness.activationPath(_operationId),
        );
        expect(malformed['status'], 'unreadable', reason: malformed.text);
        expect(malformed['reason'], 'malformed');
        expect(malformed.text, isNot(contains('records')));

        harness.writeRecord(const {'schemaVersion': 99, 'records': []});
        final versioned = await harness.get(
          harness.activationPath(_operationId),
        );
        expect(versioned['status'], 'unreadable', reason: versioned.text);
        expect(versioned['reason'], 'unsupported_version');
        expect(harness.evidence.captures, 0);
      });
    });
  });

  group('one fresh evidence check', () {
    test('verifies one authorized staged operation after a restart', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'verified_active', reason: response.text);
        expect(response['reason'], isNull);
        expect(response['freshness'], 'after_restart');
        expect(harness.evidence.captures, 1);
        expect(harness.evidence.capturedPins.single.toJson(), _pin().toJson());
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.verifiedActive,
        );
        expect(response.text, isNot(contains(_durableMachineId)));
        expect(response.text, isNot(contains(_sessionId)));
        expect(response.text, isNot(contains(fixtureSourceCommit)));
      });
    });

    test('reports a post-transfer reconnect as fresh', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence.readback = _readback(
          observation: _afterReconnectObservation(),
        );

        final response = await harness.post(
          harness.activationPath(_operationId),
          const <String, Object?>{},
        );

        expect(response['status'], 'verified_active', reason: response.text);
        expect(response['freshness'], 'after_reconnect');
      });
    });

    test('never verifies the same operation twice', () async {
      await _withHarness((harness) async {
        harness.seedStaged();

        final first = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        final again = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(first['status'], 'verified_active', reason: first.text);
        expect(again['status'], 'verified_previously', reason: again.text);
        expect(again['freshness'], isNull);
        expect(harness.evidence.captures, 1);
      });
    });

    test('leaves a stale readback staged and claims nothing', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence.readback = _readback(observation: _staleObservation());

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response['status'], 'inconclusive', reason: response.text);
        expect(response['reason'], 'stale_readback');
        expect(response['freshness'], isNull);
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test(
      'reports a build disagreement as a mismatch and keeps the record',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          harness.evidence.readback = _readback(installedBuild: 1401);

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'mismatch', reason: response.text);
          expect(response['reason'], 'build_mismatch');
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test('reports a divergent or dirty source as a mismatch', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence.readback = _readback(
          installedSourceCommit: '0123456789abcdef0123456789abcdef01234567',
        );

        final divergent = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        expect(divergent['status'], 'mismatch', reason: divergent.text);
        expect(divergent['reason'], 'source_mismatch');

        harness.evidence.readback = _readback(installedSourceDirty: true);
        final dirty = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        expect(dirty['status'], 'mismatch', reason: dirty.text);
        expect(dirty['reason'], 'dirty_mismatch');
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test('reports missing identity evidence as inconclusive', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence.readback = _readback(durableMachineId: null);

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response['status'], 'inconclusive', reason: response.text);
        expect(response['reason'], 'anonymous_machine');
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test('stops when no readback is available', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence.readback = null;

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response['status'], 'inconclusive', reason: response.text);
        expect(response['reason'], 'readback_unavailable');
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test(
      'stops before the machine read when no expectation is stated',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          harness.evidence.expectation = null;

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'expectation_unavailable');
          expect(harness.evidence.captures, 0);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test(
      'refuses an expectation of another pin before reading the machine',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          harness.evidence.expectation = _expectation(
            pin: _pin(expectedBuild: 1401),
          );

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'mismatch', reason: response.text);
          expect(response['reason'], 'expectation_pin_mismatch');
          expect(harness.evidence.captures, 0);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test(
      'stops before the machine read when the profile cannot state the source',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          harness.evidence.expectation = _expectation(supported: false);

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'unsupported_source_expectation');
          expect(harness.evidence.captures, 0);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test(
      'reports a refused terminal write without claiming verification',
      () async {
        await _withHarness(
          storeOperations: _FaultyOperations(failStagingWrite: true),
          (harness) async {
            harness.seedStaged();

            final response = await harness.post(
              harness.activationPath(_operationId),
              _absentBody,
            );

            expect(response['status'], 'not_persisted', reason: response.text);
            expect(response['reason'], 'write_failed');
            expect(response['freshness'], isNull);
            expect(
              harness.recordedState(_operationId),
              FirmwareActivationState.staged,
            );

            final status = await harness.get(
              harness.activationPath(_operationId),
            );
            expect(status['status'], 'staged', reason: status.text);
          },
        );
      },
    );

    test('reports an indeterminate terminal write as unknown', () async {
      await _withHarness(
        storeOperations: _FaultyOperations(loseSnapshotOnRename: true),
        (harness) async {
          harness.seedStaged();

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'not_persisted', reason: response.text);
          expect(response['reason'], 'write_indeterminate');
          expect(response['freshness'], isNull);

          final status = await harness.get(
            harness.activationPath(_operationId),
          );
          expect(
            status['status'],
            anyOf('unknown_operation', 'staged'),
            reason: status.text,
          );
        },
      );
    });

    test('never reconciles a transfer intent', () async {
      await _withHarness((harness) async {
        harness.seedIntent();
        final before = harness.recordedBytes;

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(
          response['status'],
          'transfer_indeterminate',
          reason: response.text,
        );
        expect(response['freshness'], isNull);
        expect(harness.evidence.captures, 0);
        expect(harness.evidence.expectationCalls, 0);
        expect(harness.recordedBytes, before);
      });
    });

    test('never reads evidence for a historical record', () async {
      await _withHarness((harness) async {
        harness.seedVerified();
        final before = harness.recordedBytes;

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(
          response['status'],
          'verified_previously',
          reason: response.text,
        );
        expect(response['freshness'], isNull);
        expect(harness.evidence.captures, 0);
        expect(harness.evidence.expectationCalls, 0);
        expect(harness.recordedBytes, before);
      });
    });

    test('admits one reconciliation at a time', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        harness.evidence
          ..gate = Completer<void>()
          ..gateEntered = Completer<void>();

        final verifying = harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        await harness.evidence.gateEntered!.future;

        final competing = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        expect(competing['status'], 'refused', reason: competing.text);
        expect(competing['reason'], 'reconcile_in_progress');
        expect(harness.evidence.captures, 1);

        harness.evidence.gate!.complete();
        final verified = await verifying;
        expect(verified['status'], 'verified_active', reason: verified.text);
      });
    });

    test(
      'does not verify a record replaced while the readback was captured',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final admittedBytes = harness.recordedBytes;
          String? replacementBytes;
          harness.evidence
            ..readback = _readback(durableMachineId: _otherDurableMachineId)
            ..onCapture = () async {
              await harness.replaceWithStagedForOtherMachine();
              replacementBytes = harness.recordedBytes;
            };

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'store_changed');
          expect(response.text, isNot(contains('verified_active')));
          expect(response['freshness'], isNull);
          expect(replacementBytes, isNotNull);
          expect(replacementBytes, isNot(admittedBytes));
          expect(harness.recordedBytes, replacementBytes);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test(
      'does not verify a record restaged while the readback was captured',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final admittedStagedAt = harness.recordedStagedAtMillis(_operationId);
          String? replacementBytes;
          harness.evidence.onCapture = () async {
            await harness.restageSameRecordLater();
            replacementBytes = harness.recordedBytes;
          };

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'store_changed');
          expect(response.text, isNot(contains('verified_active')));
          expect(response['freshness'], isNull);
          expect(
            harness.recordedStagedAtMillis(_operationId),
            isNot(admittedStagedAt),
          );
          expect(harness.recordedBytes, replacementBytes);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test('does not verify a readback whose connection was lost', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        final before = harness.recordedBytes;
        harness.evidence.lease.answer = (_) => false;

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response['status'], 'inconclusive', reason: response.text);
        expect(response['reason'], 'capture_lost');
        expect(response['freshness'], isNull);
        expect(harness.evidence.lease.checks, 1);
        expect(harness.recordedBytes, before);
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test(
      'does not verify a connection lost after the readback was checked',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final before = harness.recordedBytes;
          harness.evidence.lease.answer = (check) => check == 1;

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(harness.evidence.lease.checks, 2);
          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'capture_lost');
          expect(response['freshness'], isNull);
          expect(harness.recordedBytes, before);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test('does not verify a readback whose connection check throws', () async {
      await _withHarness((harness) async {
        harness.seedStaged();
        final before = harness.recordedBytes;
        harness.evidence.lease.answer = (check) {
          throw StateError('lease check $check threw: raw session detail');
        };

        final response = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );

        expect(response.statusCode, 200, reason: response.text);
        expect(response['status'], 'inconclusive', reason: response.text);
        expect(response['reason'], 'capture_lost');
        expect(response['freshness'], isNull);
        expect(response.text, isNot(contains('verified_active')));
        expect(response.text, isNot(contains('raw session detail')));
        expect(response.text, isNot(contains('StateError')));
        expect(harness.evidence.lease.checks, 1);
        expect(harness.recordedBytes, before);
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
    });

    test(
      'does not verify a connection recheck that throws before the write',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final before = harness.recordedBytes;
          harness.evidence.lease.answer = (check) {
            if (check == 2) {
              throw StateError('recheck $check threw: raw session detail');
            }
            return true;
          };

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(harness.evidence.lease.checks, 2);
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'capture_lost');
          expect(response['freshness'], isNull);
          expect(response.text, isNot(contains('verified_active')));
          expect(response.text, isNot(contains('raw session detail')));
          expect(response.text, isNot(contains('StateError')));
          expect(harness.recordedBytes, before);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test(
      'does not verify a record restaged while the connection was rechecked',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final admittedStagedAt = harness.recordedStagedAtMillis(
            _operationId,
          )!;
          final restagedAt = admittedStagedAt + 60000;
          String? restagedBytes;
          harness.evidence.lease.answer = (check) {
            if (check == 2) {
              harness.restageSameRecordAtSync(restagedAt);
              restagedBytes = harness.recordedBytes;
            }
            return true;
          };

          final response = await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          );

          expect(harness.evidence.lease.checks, 2);
          expect(response.statusCode, 200, reason: response.text);
          expect(response['status'], 'inconclusive', reason: response.text);
          expect(response['reason'], 'store_changed');
          expect(response['freshness'], isNull);
          expect(response.text, isNot(contains('verified_active')));
          expect(restagedBytes, isNotNull);
          expect(harness.recordedBytes, restagedBytes);
          expect(harness.recordedStagedAtMillis(_operationId), restagedAt);
          expect(
            harness.recordedState(_operationId),
            FirmwareActivationState.staged,
          );
        });
      },
    );

    test('refuses an id that cannot be a recorded operation', () async {
      await _withHarness((harness) async {
        final longId = 'o' * 200;
        final status = await harness.get(harness.activationPath(longId));
        final reconcile = await harness.post(
          harness.activationPath(longId),
          _absentBody,
        );

        expect(status['status'], 'unknown_operation', reason: status.text);
        expect(
          reconcile['status'],
          'unknown_operation',
          reason: reconcile.text,
        );
        expect(harness.evidence.captures, 0);
        expect(harness.persistedFiles, isEmpty);
      });
    });
  });

  group('bounded request bodies', () {
    test('accepts an absent body and an empty object', () async {
      await _withHarness((harness) async {
        harness.seedIntent(operationId: _operationId);
        harness.seedIntent(
          operationId: _otherOperationId,
          target: _target(durableMachineId: _otherDurableMachineId),
        );

        final absent = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        final empty = await harness.post(
          harness.activationPath(_otherOperationId),
          const <String, Object?>{},
        );

        expect(absent.statusCode, 200, reason: absent.text);
        expect(absent['status'], 'transfer_indeterminate');
        expect(empty.statusCode, 200, reason: empty.text);
        expect(empty['status'], 'transfer_indeterminate');
      });
    });

    test('rejects a body that is neither absent nor empty', () async {
      await _withHarness((harness) async {
        harness.seedStaged();

        final rejected = <Object?>[
          null,
          '[]',
          '"stop"',
          const {'freshness': 'after_restart'},
          const {'evidence': 'verified_active'},
          '{"force":',
        ];
        for (final body in rejected) {
          final response = await harness.post(
            harness.activationPath(_operationId),
            body,
          );
          expect(
            response.statusCode,
            400,
            reason: '$body must be refused: ${response.text}',
          );
        }

        final oversized = await harness.post(
          harness.activationPath(_operationId),
          jsonEncode({'padding': 'x' * (64 * 1024)}),
        );
        expect(oversized.statusCode, 413, reason: oversized.text);
        expect(harness.evidence.captures, 0);
        expect(
          harness.recordedState(_operationId),
          FirmwareActivationState.staged,
        );
      });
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

    test('accepts every documented activation outcome', () async {
      await _withHarness((harness) async {
        final unknown = await harness.get(harness.activationPath('missing-op'));
        expectDocumented(
          unknown.json,
          'FirmwareActivationStatusResult',
          'unknown operation',
        );

        harness.seedStaged(operationId: _operationId);
        final staged = await harness.get(harness.activationPath(_operationId));
        expect(staged['status'], 'staged', reason: staged.text);
        expectDocumented(
          staged.json,
          'FirmwareActivationStatusResult',
          'staged',
        );

        final verified = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        expect(verified['status'], 'verified_active');
        expectDocumented(
          verified.json,
          'FirmwareActivationReconcileResult',
          'verified',
        );

        final historical = await harness.get(
          harness.activationPath(_operationId),
        );
        expect(historical['status'], 'verified_previously');
        expectDocumented(
          historical.json,
          'FirmwareActivationStatusResult',
          'verified previously',
        );

        harness.seedIntent(
          operationId: _otherOperationId,
          target: _target(durableMachineId: _otherDurableMachineId),
        );
        final intent = await harness.get(
          harness.activationPath(_otherOperationId),
        );
        expectDocumented(
          intent.json,
          'FirmwareActivationStatusResult',
          'transfer intent',
        );
        final notStaged = await harness.post(
          harness.activationPath(_otherOperationId),
          _absentBody,
        );
        expect(notStaged['status'], 'transfer_indeterminate');
        expectDocumented(
          notStaged.json,
          'FirmwareActivationReconcileResult',
          'transfer indeterminate',
        );
      });

      await _withHarness(installCoordinator: false, (harness) async {
        final status = await harness.get(harness.activationPath(_operationId));
        final reconcile = await harness.post(
          harness.activationPath(_operationId),
          _absentBody,
        );
        expectDocumented(
          status.json,
          'FirmwareActivationStatusResult',
          'unconfigured status',
        );
        expectDocumented(
          reconcile.json,
          'FirmwareActivationReconcileResult',
          'unconfigured reconcile',
        );
      });
    });

    test(
      'rejects activation bodies the documented schema must refuse',
      () async {
        await _withHarness((harness) async {
          harness.seedStaged();
          final verified = (await harness.post(
            harness.activationPath(_operationId),
            _absentBody,
          )).json;
          final status = (await harness.get(
            harness.activationPath(_operationId),
          )).json;

          final rejectedReconcile = <String, Map<String, dynamic>>{
            'unknown status': {...verified, 'status': 'active'},
            'missing status': _withoutKey(verified, 'status'),
            'raw detail': {...verified, 'detail': 'readback failed: timeout'},
            'leaking the record': {
              ...verified,
              'record': {'operationId': _operationId},
            },
            'undocumented freshness': {
              ...verified,
              'freshness': 'while_running',
            },
          };
          for (final entry in rejectedReconcile.entries) {
            expect(
              _openApiValidates(
                entry.value,
                schemas['FirmwareActivationReconcileResult'] as YamlMap,
                schemas,
              ),
              isFalse,
              reason:
                  '${entry.key} must be rejected: ${jsonEncode(entry.value)}',
            );
          }

          final rejectedStatus = <String, Map<String, dynamic>>{
            'status claiming an active version': {
              ...status,
              'status': 'running_now',
            },
            'status leaking the machine': {
              ...status,
              'serial': _durableMachineId,
            },
          };
          for (final entry in rejectedStatus.entries) {
            expect(
              _openApiValidates(
                entry.value,
                schemas['FirmwareActivationStatusResult'] as YamlMap,
                schemas,
              ),
              isFalse,
              reason:
                  '${entry.key} must be rejected: ${jsonEncode(entry.value)}',
            );
          }

          final accepted = <String, Map<String, dynamic>>{
            'verified outcome': verified,
            'historical status': status,
          };
          expect(
            _openApiValidates(
              accepted['verified outcome']!,
              schemas['FirmwareActivationReconcileResult'] as YamlMap,
              schemas,
            ),
            isTrue,
          );
          expect(
            _openApiValidates(
              accepted['historical status']!,
              schemas['FirmwareActivationStatusResult'] as YamlMap,
              schemas,
            ),
            isTrue,
          );
        });
      },
    );

    test('documents the null-only fields of both activation results', () {
      const nullableFields = <String, List<String>>{
        'FirmwareActivationStatusResult': ['reason'],
        'FirmwareActivationReconcileResult': ['reason', 'freshness'],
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

    test('documents one path with a closed reconciliation body', () {
      final paths = spec['paths'] as YamlMap;
      final operations =
          paths['$_proposalsPath/{operationId}/activation'] as YamlMap?;
      expect(operations, isNotNull, reason: 'the activation path is missing');
      expect(
        (operations!['get'] as YamlMap)['responses'] as YamlMap,
        contains('200'),
      );
      final post = operations['post'] as YamlMap;
      expect((post['responses'] as YamlMap), contains('400'));
      final schema =
          (((post['requestBody'] as YamlMap)['content']
                      as YamlMap)['application/json']
                  as YamlMap)['schema']
              as YamlMap;
      expect(schema['type'], 'object');
      expect(schema['additionalProperties'], isFalse);
      expect(schema['maxProperties'], 0);
      expect((post['requestBody'] as YamlMap)['required'], isFalse);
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
/// `additionalProperties`. Same subset validator as the other firmware route
/// tests.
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
  if (value == null) return nullable == true || type == null;
  return switch (type) {
    'object' => value is Map,
    'array' => value is List,
    'string' => value is String,
    'integer' => value is int,
    'number' => value is num,
    'boolean' => value is bool,
    _ => true,
  };
}
