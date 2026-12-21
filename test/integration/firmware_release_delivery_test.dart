// One simulated, skin-like online firmware journey through the app HTTP
// middleware around synthetic composition: routes from the exported
// `createApiRouter()` served through the exported `buildWebServerHandler` and
// its default request middleware on loopback, a real HTTP client, the real
// release provider and package acquirer (fed from one synthetic GitHub surface
// through MockClient), the real managed apply, online preview/operation
// coordinator, activation coordinator and reconciler, and one shared durable
// activation store on a disposable temp directory.
//
// Fake seams, and only these: the machine evidence reader, the fresh activation
// readback (with its capture lease), the guarded uploader that counts
// guard/erase/image write, and the compatibility evaluator. The package seam is
// a forwarding adapter because FirmwarePackageAcquirer does not declare the
// FirmwareManagedPackageAcquirer type it already satisfies; acquisition and
// verification are the real ones. Every value is synthetic and invented here;
// nothing describes a published release, a real machine, a native boot or
// production authorization.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/firmware/bundled_firmware_catalog.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_coordinator.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_reconciler.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_operation.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver/firmware_handler.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../helpers/mock_device_discovery_service.dart';
import '../unit/services/firmware/package_fixtures.dart';
import '../unit/services/firmware/release_fixtures.dart';

const String _checkPath = '/api/v1/machine/firmware/check';
const String _preparePath = '/api/v1/machine/firmware/online/prepare';
const String _proposalsPath = '/api/v1/machine/firmware/online/proposals';

/// A request sent with no body at all, as distinct from `{}` or JSON `null`.
const Object _absentBody = Object();

const String _syntheticRepository = 'decentespresso/decent-firmware';
const String _syntheticReleaseTag = 'de1-stable-v1.2.3';
const String _syntheticDurableMachineId = 'SYNTH-DE1-0001';
const String _syntheticSessionId = 'synthetic-session-s6a';
const String _syntheticPreviousSource =
    '1111111111111111111111111111111111111111';
const String _syntheticCompatibilityUnknown =
    'synthetic_compatibility_unverified';
const int _syntheticInstalledBuild = 1300;
const int _syntheticCandidateBuild = 1358;
const int _syntheticReleaseId = 4242;
const int _syntheticDescriptorAssetId = 4243;
const int _syntheticArchiveAssetId = 4244;

const Set<String> _syntheticNetworkHosts = {'api.github.com', 'github.com'};

/// The release order one fully started composition records when it is torn
/// down: server and client first, then the device simulation, the controller
/// that subscribed to it, the device controller and finally discovery.
const List<String> _startedTeardown = [
  'client.close',
  'server.close',
  'device.disconnect',
  'controller.dispose',
  'device.dispose',
  'devices.dispose',
  'discovery.dispose',
];

final DateTime _startedAt = DateTime.utc(2026, 7, 8, 9, 10, 11);

/// The fake machine: the single source of every reported firmware value, and the
/// only place an erase or an image write can be counted.
final class _SyntheticMachine {
  final String model = 'DE1Pro';
  final String durableMachineId = _syntheticDurableMachineId;
  final String sessionId = _syntheticSessionId;

  int connectionGeneration = 1;
  int reportedBuild = _syntheticInstalledBuild;
  String reportedSourceCommit = _syntheticPreviousSource;
  bool reportedDirty = false;

  int transfers = 0;
  int guardApprovals = 0;
  int guardRefusals = 0;
  int erases = 0;
  int imageWrites = 0;

  /// The machine now reports the firmware it booted after its power cycle.
  void powerCycleWith({
    required int build,
    required String sourceCommit,
    required bool dirty,
  }) {
    connectionGeneration++;
    reportedBuild = build;
    reportedSourceCommit = sourceCommit;
    reportedDirty = dirty;
  }
}

final class _SyntheticDe1 extends MockDe1 {
  _SyntheticDe1(this.machine, this.lifecycleTrace);

  final _SyntheticMachine machine;
  final List<String> lifecycleTrace;

  int connects = 0;
  int disconnects = 0;
  int disposals = 0;

  @override
  Future<void> onConnect() async {
    connects++;
    await super.onConnect();
  }

  @override
  Future<void> onDisconnect() async {
    lifecycleTrace.add('device.disconnect');
    disconnects++;
    await super.onDisconnect();
  }

  @override
  Future<void> dispose() async {
    lifecycleTrace.add('device.dispose');
    disposals++;
    await super.dispose();
  }

  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '${machine.reportedBuild}',
    model: machine.model,
    serialNumber: machine.durableMachineId,
    groupHeadControllerPresent: false,
    extra: const {},
  );
}

/// The fixture-owned discovery service: it records its own disposal and every
/// cancellation of its device stream, so a released composition keeps neither a
/// live discovery subject nor a subscriber of its own.
final class _OwnedDiscovery extends MockDeviceDiscoveryService {
  _OwnedDiscovery(this.lifecycleTrace);

  final List<String> lifecycleTrace;
  bool disposed = false;
  int deviceSubscriptionCancels = 0;

  @override
  Stream<List<Device>> get devices =>
      super.devices.doOnCancel(() => deviceSubscriptionCancels++);

  @override
  void dispose() {
    lifecycleTrace.add('discovery.dispose');
    disposed = true;
    super.dispose();
  }
}

/// One anonymous GitHub surface: the release listing, the descriptor asset and
/// the archive asset of one synthetic package. Every host stays inside
/// [MockClient], so no request can leave the process.
final class _SyntheticGitHub {
  _SyntheticGitHub(this.package) {
    descriptorBytes = utf8.encode(jsonEncode(package.descriptorJson));
    listing = [
      {
        'id': package.candidate.releaseId,
        'tag_name': package.candidate.releaseTag,
        'draft': false,
        'prerelease': package.candidate.isPrerelease,
        'assets': [
          {
            'id': package.candidate.descriptorAssetId,
            'name': 'firmware-${package.candidate.releaseTag}.json',
            'size': descriptorBytes.length,
            'browser_download_url': package.candidate.descriptorUrl.toString(),
          },
          {
            'id': package.candidate.archiveAssetId,
            'name': 'firmware-${package.candidate.releaseTag}.zip',
            'size': package.archiveBytes.length,
            'browser_download_url': package.candidate.archiveUrl.toString(),
          },
        ],
      },
    ];
  }

  final SyntheticPackage package;
  late final List<int> descriptorBytes;
  late final List<Map<String, Object?>> listing;
  final List<Uri> requests = [];

  late final http.Client client = MockClient.streaming((request, _) async {
    requests.add(request.url);
    final url = request.url;
    if (url.host == 'api.github.com' && url.path.endsWith('/releases')) {
      return _stream(utf8.encode(jsonEncode(listing)));
    }
    if (url.path.endsWith('.json')) return _stream(descriptorBytes);
    if (url.path.endsWith('.zip')) return _stream(package.archiveBytes);
    return http.StreamedResponse(Stream.value(const <int>[]), 404);
  });

  http.StreamedResponse _stream(List<int> body) => http.StreamedResponse(
    Stream.value(body),
    200,
    contentLength: body.length,
    headers: const {'content-type': 'application/octet-stream'},
  );
}

/// Fake machine evidence seam: reports only what [_SyntheticMachine] holds.
final class _MachineSessionReader implements FirmwareManagedSessionReader {
  _MachineSessionReader(this.machine);

  final _SyntheticMachine machine;
  int reads = 0;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    reads++;
    return FirmwareManagedMachineEvidence(
      family: FirmwareReleaseFamily.de1,
      model: machine.model,
      durableMachineId: machine.durableMachineId,
      sessionId: machine.sessionId,
      connectionGeneration: machine.connectionGeneration,
      installedBuild: machine.reportedBuild,
      installedSourceCommit: machine.reportedSourceCommit,
      installedSourceDirty: machine.reportedDirty,
    );
  }
}

/// Fake compatibility seam: one known-synthetic unknown fact, so the
/// confirmation has to cover a warning code that no route invents.
final class _SyntheticCompatibilityEvaluator
    implements FirmwareManagedCompatibilityEvaluator {
  int evaluations = 0;

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) {
    evaluations++;
    return const FirmwareManagedCompatibilityAssessment(
      outcome: FirmwareManagedCompatibility.compatible,
      unknownCodes: [_syntheticCompatibilityUnknown],
    );
  }
}

/// Fake device seam: honours the synchronous pre-erase guard exactly like a
/// conforming adapter, and counts every dispatch it was allowed to make.
final class _GuardedFakeUploader implements FirmwareManagedUploader {
  _GuardedFakeUploader(this.machine);

  final _SyntheticMachine machine;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    machine.transfers++;
    try {
      guard(
        FirmwareManagedEraseBoundary(
          sessionId: machine.sessionId,
          connectionGeneration: machine.connectionGeneration,
          durableMachineId: machine.durableMachineId,
        ),
      );
    } on FirmwareManagedPreEraseRejected catch (error) {
      machine.guardRefusals++;
      return FirmwareManagedTransferOutcome.failedBeforeErase(
        error.reason.code,
      );
    }
    machine.guardApprovals++;
    machine.erases++;
    machine.imageWrites += package.imageByteLength;
    return const FirmwareManagedTransferOutcome.succeeded();
  }
}

/// [FirmwarePackageAcquirer] performs the acquisition and verification, but it
/// does not declare the `FirmwareManagedPackageAcquirer` seam it satisfies, so
/// this forwarding adapter is the only way to compose the real acquirer here.
final class _RealPackageAcquirer implements FirmwareManagedPackageAcquirer {
  _RealPackageAcquirer(this.acquirer);

  final FirmwarePackageAcquirer acquirer;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) => acquirer.acquire(candidate: candidate, cancellation: cancellation);
}

final class _SyntheticLease implements FirmwareActivationCaptureLease {
  bool live = true;

  @override
  bool get isLive => live;
}

/// Fake readback seam: one readback of the same [_SyntheticMachine], observed
/// by the process this instance belongs to. The expectation is derived from the
/// durable pin alone, so it can never describe another candidate.
final class _SyntheticReadback implements FirmwareActivationEvidenceSource {
  _SyntheticReadback({required this.machine, required this.processStartedAt});

  final _SyntheticMachine machine;
  final DateTime processStartedAt;
  final _SyntheticLease lease = _SyntheticLease();

  int captures = 0;
  FirmwareActivationObservation? observationOverride;

  @override
  FirmwareActivationExpectation? expectationFor(FirmwareActivationPin pin) {
    final pinnedSource = pin.sourceCommit;
    if (pinnedSource == null) return null;
    return FirmwareActivationExpectation(
      pin: pin,
      source: FirmwareActivationSupportedSourceExpectation(
        revision: pinnedSource,
        dirty: false,
      ),
    );
  }

  @override
  Future<FirmwareActivationCapturedReadback?> capture({
    required FirmwareActivationPin pin,
  }) async {
    captures++;
    final observation =
        observationOverride ??
        FirmwareActivationObservation(
          sessionId: machine.sessionId,
          connectionGeneration: machine.connectionGeneration,
          processStartedAt: processStartedAt,
          sessionConnectedAt: processStartedAt.add(const Duration(seconds: 1)),
          observedAt: processStartedAt.add(const Duration(seconds: 2)),
        );
    return FirmwareActivationCapturedReadback(
      readback: FirmwareActivationReadback(
        family: FirmwareReleaseFamily.de1,
        model: machine.model,
        durableMachineId: machine.durableMachineId,
        installedBuild: machine.reportedBuild,
        installedSourceCommit: machine.reportedSourceCommit,
        installedSourceDirty: machine.reportedDirty,
        observation: observation,
      ),
      lease: lease,
    );
  }
}

final class _OperationAuthority
    implements FirmwareOnlineOperationAuthority<Request> {
  bool deny = false;
  final List<FirmwareOnlineOperationRequest> requests = [];

  @override
  FirmwareOnlineAdmission admit(
    FirmwareOnlineOperationRequest request,
    Request context,
  ) {
    requests.add(request);
    return deny
        ? FirmwareOnlineAdmission.denied
        : FirmwareOnlineAdmission.admitted;
  }
}

final class _ActivationAuthority
    implements FirmwareActivationAuthority<Request> {
  bool deny = false;
  final List<FirmwareActivationRequest> requests = [];

  @override
  FirmwareActivationAdmission admit(
    FirmwareActivationRequest request,
    Request context,
  ) {
    requests.add(request);
    return deny
        ? FirmwareActivationAdmission.denied
        : FirmwareActivationAdmission.admitted;
  }
}

final class _RestResponse {
  _RestResponse(this._response);

  final http.Response _response;

  int get statusCode => _response.statusCode;

  String? header(String name) => _response.headers[name];

  String get text => _response.body;

  Map<String, dynamic> get json =>
      jsonDecode(_response.body) as Map<String, dynamic>;

  Object? operator [](String key) => json[key];
}

/// A start-phase point a test may observe, so startup can be failed after the
/// resources before it were created and no later ones exist yet.
enum _StartupCheckpoint { deviceControllerInitialized, machineConnected }

/// Runs every step, so one failing cleanup cannot strand the rest, and rethrows
/// the first failure once all of them have been attempted.
Future<void> _releaseAll(List<FutureOr<void> Function()> steps) async {
  Object? firstFailure;
  StackTrace? firstStackTrace;
  for (final step in steps) {
    try {
      await step();
    } catch (error, stackTrace) {
      firstFailure ??= error;
      firstStackTrace ??= stackTrace;
    }
  }
  if (firstFailure != null) {
    Error.throwWithStackTrace(
      firstFailure,
      firstStackTrace ?? StackTrace.current,
    );
  }
}

/// Every resource one in-process composition owns, in creation order. [release]
/// stops the device simulation, then the controller that subscribed to it, then
/// the device controller that subscribed to discovery, then discovery itself,
/// and records each release in the host's lifecycle trace.
final class _Composition {
  _Composition(this.lifecycleTrace)
    : discovery = _OwnedDiscovery(lifecycleTrace);

  final List<String> lifecycleTrace;
  final _OwnedDiscovery discovery;
  late final DeviceController devices = DeviceController([discovery]);
  _SyntheticDe1? device;
  De1Controller? controller;
  HttpServer? server;
  http.Client? client;
  bool _released = false;

  Future<void> release() async {
    if (_released) return;
    _released = true;
    final ownedClient = client;
    final ownedServer = server;
    final ownedDevice = device;
    final ownedController = controller;
    await _releaseAll([
      if (ownedClient != null)
        () {
          lifecycleTrace.add('client.close');
          ownedClient.close();
        },
      if (ownedServer != null)
        () async {
          lifecycleTrace.add('server.close');
          await ownedServer.close(force: true);
        },
      if (ownedDevice != null) () => ownedDevice.disconnect(),
      if (ownedController != null)
        () {
          lifecycleTrace.add('controller.dispose');
          return ownedController.dispose();
        },
      if (ownedDevice != null) () => ownedDevice.dispose(),
      () {
        lifecycleTrace.add('devices.dispose');
        devices.dispose();
      },
      () => discovery.dispose(),
    ]);
  }
}

/// One in-process host/dependency composition over the same temp storage: its
/// own store handle, provider, acquirer, apply service, coordinators, handler
/// and loopback server, all over the host's durable support directory and the
/// host's one synthetic machine.
final class _SimulatedProcess {
  _SimulatedProcess._({
    required this.composition,
    required this.store,
    required this.readback,
    required this.operationAuthority,
    required this.activationAuthority,
  });

  final _Composition composition;
  final FirmwareActivationStore store;
  final _SyntheticReadback readback;
  final _OperationAuthority operationAuthority;
  final _ActivationAuthority activationAuthority;

  HttpServer get server => composition.server!;
  _SyntheticDe1 get device => composition.device!;
  DeviceController get devices => composition.devices;
  _OwnedDiscovery get discovery => composition.discovery;
  http.Client get _client => composition.client!;

  static Future<_SimulatedProcess> start({
    required _SimulatedHost host,
    required DateTime processStartedAt,
    Future<void> Function(_StartupCheckpoint reached)? onStartupCheckpoint,
  }) async {
    final composition = host.trackedComposition();
    try {
      final devices = composition.devices;
      await devices.initialize();
      await onStartupCheckpoint?.call(
        _StartupCheckpoint.deviceControllerInitialized,
      );

      final controller = De1Controller(controller: devices);
      composition.controller = controller;
      final device = _SyntheticDe1(host.machine, host.lifecycleTrace);
      composition.device = device;
      await controller.connectToDe1(device);
      await onStartupCheckpoint?.call(_StartupCheckpoint.machineConnected);

      final store = FirmwareActivationStore(
        supportRoot: host.root.path,
        now: () => host.now,
      );
      final reader = _MachineSessionReader(host.machine);
      final uploader = _GuardedFakeUploader(host.machine);
      final evaluator = _SyntheticCompatibilityEvaluator();
      final acquirer = _RealPackageAcquirer(
        FirmwarePackageAcquirer(
          client: host.github.client,
          imageFormatProfiles: provisionalImageFormatProfiles,
          imageHeaderProfiles: syntheticImageHeaderProfiles,
        ),
      );
      final provider = FirmwareReleaseProvider(
        client: host.github.client,
        imageFormatProfiles: provisionalImageFormatProfiles,
      );
      final apply = FirmwareManagedApplyService(
        activationStore: store,
        sessionReader: reader,
        packageAcquirer: acquirer,
        compatibilityEvaluator: evaluator,
        uploader: uploader,
        operationIdFactory: host.mintOperationId,
      );
      final previews = FirmwareOnlinePreviewService(
        discovery: provider.check,
        delegate: apply,
        clock: () => host.now,
      );
      final operationAuthority = _OperationAuthority();
      final operations = FirmwareOnlineOperationCoordinator<Request>(
        previews: previews,
        authority: operationAuthority,
      );
      final activationAuthority = _ActivationAuthority();
      final readback = _SyntheticReadback(
        machine: host.machine,
        processStartedAt: processStartedAt,
      );
      final activation = FirmwareActivationCoordinator<Request>(
        store: store,
        evidence: readback,
        authority: activationAuthority,
      );

      final app = createApiRouter();
      FirmwareHandler(
        controller: controller,
        catalog: BundledFirmwareCatalog(bundle: rootBundle),
        onlineOperations: operations,
        onlineActivation: activation,
      ).addRoutes(app);
      composition.server = await shelf_io.serve(
        buildWebServerHandler(
          app.call,
          browserOrigins: ExtensionManagementBrowserOrigins(
            apiListenerPort: () => composition.server!.port,
            pagePorts: () => const {},
            deviceAddresses: () async => const {'127.0.0.1'},
          ),
        ),
        InternetAddress.loopbackIPv4,
        0,
      );
      composition.client = http.Client();
      return _SimulatedProcess._(
        composition: composition,
        store: store,
        readback: readback,
        operationAuthority: operationAuthority,
        activationAuthority: activationAuthority,
      );
    } catch (error, stackTrace) {
      await composition.release().catchError((Object _) {});
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Uri _url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<_RestResponse> _get(String path) async =>
      _RestResponse(await _client.get(_url(path)));

  Future<_RestResponse> _post(
    String path,
    Object? body, {
    String? origin,
  }) async {
    final request = http.Request('POST', _url(path))
      ..headers['content-type'] = 'application/json';
    if (origin != null) request.headers['origin'] = origin;
    if (!identical(body, _absentBody)) request.body = jsonEncode(body);
    return _RestResponse(
      await http.Response.fromStream(await _client.send(request)),
    );
  }

  Future<_RestResponse> preflight(String path, {required String origin}) async {
    final request = http.Request('OPTIONS', _url(path))
      ..headers['origin'] = origin
      ..headers['access-control-request-method'] = 'POST';
    return _RestResponse(
      await http.Response.fromStream(await _client.send(request)),
    );
  }

  String _operationPath(String operationId, String action) =>
      '$_proposalsPath/${Uri.encodeComponent(operationId)}/$action';

  Future<_RestResponse> check({
    Map<String, Object?> body = const {'machineFamily': 'de1'},
    String? origin,
  }) => _post(_checkPath, body, origin: origin);

  Future<Map<String, dynamic>> checkedCandidate() async {
    final response = await check();
    expect(response.statusCode, 200, reason: response.text);
    expect(response['status'], 'available', reason: response.text);
    return Map<String, dynamic>.from(
      response['candidate']! as Map<String, dynamic>,
    );
  }

  Future<_RestResponse> prepare(Map<String, dynamic> candidate) =>
      _post(_preparePath, {'candidate': candidate});

  Future<_RestResponse> confirm(
    String operationId, {
    required Map<String, dynamic> candidate,
    required bool userConfirmed,
    required List<String> warningCodes,
  }) => _post(_operationPath(operationId, 'confirm'), {
    'candidate': candidate,
    'userConfirmed': userConfirmed,
    'warningCodes': warningCodes,
  });

  Future<_RestResponse> cancel(String operationId) =>
      _post(_operationPath(operationId, 'cancel'), _absentBody);

  Future<_RestResponse> status(String operationId) =>
      _get(_operationPath(operationId, 'activation'));

  Future<_RestResponse> reconcile(String operationId) =>
      _post(_operationPath(operationId, 'activation'), _absentBody);

  FirmwareActivationState? durableState(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record.state : null;
  }

  FirmwareActivationPin? durablePin(String operationId) {
    final lookup = store.readForOperation(operationId);
    return lookup is FirmwareActivationFound ? lookup.record.pin : null;
  }

  Future<void> close() async {
    await composition.release();
  }
}

final class _SimulatedHost {
  _SimulatedHost._({
    required this.root,
    required this.package,
    required this.machine,
  });

  static Future<_SimulatedHost> create() async {
    final root = await Directory.systemTemp.createTemp(
      'firmware-online-journey-',
    );
    return _SimulatedHost._(
      root: root,
      package: SyntheticPackage(),
      machine: _SyntheticMachine(),
    );
  }

  final Directory root;
  final SyntheticPackage package;
  final _SyntheticMachine machine;

  DateTime now = _startedAt;
  int _minted = 0;
  late final _SyntheticGitHub github = _SyntheticGitHub(package);
  final List<_SimulatedProcess> _processes = [];
  final List<_Composition> compositions = [];

  /// Every resource release this host performed, in order, across all of the
  /// compositions it owned.
  final List<String> lifecycleTrace = [];

  void advance(Duration duration) => now = now.add(duration);

  String mintOperationId() => 'synthetic-op-${++_minted}';

  _Composition trackedComposition() {
    final composition = _Composition(lifecycleTrace);
    compositions.add(composition);
    return composition;
  }

  Future<_SimulatedProcess> start({
    Future<void> Function(_StartupCheckpoint reached)? onStartupCheckpoint,
  }) async {
    final process = await _SimulatedProcess.start(
      host: this,
      processStartedAt: now,
      onStartupCheckpoint: onStartupCheckpoint,
    );
    _processes.add(process);
    return process;
  }

  Future<void> dispose() async {
    await _releaseAll([
      for (final process in _processes) process.close,
      github.client.close,
      () async {
        if (root.existsSync()) await root.delete(recursive: true);
      },
    ]);
  }
}

/// One disposable support directory, one synthetic machine and one loopback
/// host; every in-process composition started here recreates its dependencies
/// over them and is closed on failure.
Future<void> _withJourney(
  Future<void> Function(_SimulatedHost host, _SimulatedProcess process) body,
) async {
  final host = await _SimulatedHost.create();
  try {
    final process = await host.start();
    await body(host, process);
  } finally {
    await host.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? hostOverrides;

  setUp(() {
    hostOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDown(() {
    HttpOverrides.global = hostOverrides;
  });

  test(
    'delivers one release from discovery to a historical verified record',
    () async {
      await _withJourney((host, process) async {
        var active = process;
        final machine = host.machine;
        final candidate = await active.checkedCandidate();

        expect(candidate, {
          'repository': _syntheticRepository,
          'releaseId': _syntheticReleaseId,
          'releaseTag': _syntheticReleaseTag,
          'releaseVersion': '1.2.3',
          'machineFamily': 'de1',
          'channel': 'stable',
          'isPrerelease': false,
          'descriptorAssetId': _syntheticDescriptorAssetId,
          'descriptorByteLength': host.github.descriptorBytes.length,
          'descriptorSha256': syntheticSha256(host.github.descriptorBytes),
          'archiveAssetId': _syntheticArchiveAssetId,
          'archiveByteLength': host.package.archiveBytes.length,
          'archiveSha256': syntheticSha256(host.package.archiveBytes),
        });
        expect(host.github.requests, isNotEmpty);
        expect(
          host.github.requests.every(
            (uri) => _syntheticNetworkHosts.contains(uri.host),
          ),
          isTrue,
          reason: 'only the synthetic GitHub surface may be read',
        );

        final prepared = await active.prepare(candidate);
        expect(prepared.statusCode, 200, reason: prepared.text);
        expect(prepared['status'], 'prepared', reason: prepared.text);
        expect(prepared['previewOnly'], isTrue);
        final preview = prepared['preview']! as Map<String, dynamic>;
        final operationId = preview['operationId']! as String;
        expect(operationId, 'synthetic-op-1');
        expect(preview['candidate'], candidate);
        expect(preview['target'], {'family': 'de1', 'model': 'DE1Pro'});
        expect(preview['installedBuild'], _syntheticInstalledBuild);
        expect(preview['expectedBuild'], _syntheticCandidateBuild);
        expect(preview['compatibility'], 'compatible_with_unknowns');
        expect(preview['warningCodes'], [_syntheticCompatibilityUnknown]);
        expect(machine.transfers, 0);
        expect(machine.erases, 0);

        host.advance(const Duration(minutes: 1));
        final confirmed = await active.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: true,
          warningCodes: [_syntheticCompatibilityUnknown],
        );
        expect(confirmed.statusCode, 200, reason: confirmed.text);
        expect(confirmed['status'], 'staged', reason: confirmed.text);
        expect(confirmed['activation'], {
          'state': 'staged',
          'requiresFreshReadback': true,
        });
        expect(machine.transfers, 1);
        expect(machine.guardApprovals, 1);
        expect(machine.guardRefusals, 0);
        expect(machine.erases, 1);
        expect(machine.imageWrites, host.package.imageBytes.length);
        expect(
          active.durableState(operationId),
          FirmwareActivationState.staged,
        );
        expect(
          active.durablePin(operationId)?.releaseTag,
          _syntheticReleaseTag,
        );
        expect(active.durablePin(operationId)?.releaseId, _syntheticReleaseId);
        expect(
          active.durablePin(operationId)?.descriptorAssetId,
          _syntheticDescriptorAssetId,
        );
        expect(
          active.durablePin(operationId)?.archiveAssetId,
          _syntheticArchiveAssetId,
        );
        expect(
          active.durablePin(operationId)?.archiveSha256,
          syntheticSha256(host.package.archiveBytes),
        );
        expect(
          active.durablePin(operationId)?.expectedBuild,
          _syntheticCandidateBuild,
        );
        expect(
          active.durablePin(operationId)?.sourceCommit,
          fixtureSourceCommit,
        );

        final staged = await active.status(operationId);
        expect(staged.statusCode, 200, reason: staged.text);
        expect(staged['status'], 'staged', reason: staged.text);
        expect(staged['status'], isNot('verified_active'));

        final networkBeforeRestart = host.github.requests.length;
        final transfersBeforeRestart = machine.transfers;
        await active.close();
        expect(host.lifecycleTrace, _startedTeardown);
        expect(active.device.disconnects, 1);
        expect(active.device.disposals, 1);
        expect(active.discovery.disposed, isTrue);
        expect(active.discovery.deviceSubscriptionCancels, 1);

        host.advance(const Duration(hours: 2));
        active = await host.start();
        expect(
          host.lifecycleTrace,
          _startedTeardown,
          reason: 'the restarted host started after the old one was released',
        );
        expect(machine.transfers, transfersBeforeRestart);
        expect(machine.guardApprovals, 1);
        expect(machine.erases, 1);

        final recreated = await active.status(operationId);
        expect(recreated['status'], 'staged', reason: recreated.text);
        expect(
          host.github.requests.length,
          networkBeforeRestart,
          reason: 'a restarted host scans and acquires nothing on its own',
        );

        machine.reportedBuild = _syntheticCandidateBuild - 1;
        final wrongBuild = await active.reconcile(operationId);
        expect(wrongBuild.statusCode, 200, reason: wrongBuild.text);
        expect(wrongBuild['status'], 'mismatch', reason: wrongBuild.text);
        expect(wrongBuild['reason'], 'build_mismatch', reason: wrongBuild.text);
        expect(wrongBuild['freshness'], isNull);
        expect(
          active.durableState(operationId),
          FirmwareActivationState.staged,
        );

        machine.powerCycleWith(
          build: _syntheticCandidateBuild,
          sourceCommit: fixtureSourceCommit,
          dirty: false,
        );
        active.readback.observationOverride = FirmwareActivationObservation(
          sessionId: machine.sessionId,
          connectionGeneration: machine.connectionGeneration,
          processStartedAt: _startedAt,
          sessionConnectedAt: _startedAt.add(const Duration(seconds: 1)),
          observedAt: _startedAt.add(const Duration(seconds: 2)),
        );
        final stale = await active.reconcile(operationId);
        expect(stale['status'], 'inconclusive', reason: stale.text);
        expect(stale['reason'], 'stale_readback', reason: stale.text);
        expect(
          active.durableState(operationId),
          FirmwareActivationState.staged,
        );
        expect(machine.transfers, transfersBeforeRestart);

        active.readback.observationOverride = null;
        final verified = await active.reconcile(operationId);
        expect(verified.statusCode, 200, reason: verified.text);
        expect(verified['status'], 'verified_active', reason: verified.text);
        expect(verified['freshness'], 'after_restart');
        expect(
          active.durableState(operationId),
          FirmwareActivationState.verifiedActive,
        );

        final historical = await active.status(operationId);
        expect(
          historical['status'],
          'verified_previously',
          reason: historical.text,
        );
        expect(historical['status'], isNot('verified_active'));
        expect(historical['status'], isNot('staged'));
        expect(machine.transfers, transfersBeforeRestart);
        expect(machine.guardApprovals, 1);
        expect(machine.erases, 1);
        expect(
          host.github.requests.length,
          networkBeforeRestart,
          reason: 'verification reads a machine, never a release source',
        );

        final restored = await active.status(operationId);
        expect(
          restored['status'],
          'verified_previously',
          reason: restored.text,
        );
        expect(
          active.activationAuthority.requests.map((request) => request.action),
          [
            FirmwareActivationAction.status,
            FirmwareActivationAction.reconcile,
            FirmwareActivationAction.reconcile,
            FirmwareActivationAction.reconcile,
            FirmwareActivationAction.status,
            FirmwareActivationAction.status,
          ],
          reason: 'every readback on the recreated host was admitted alone',
        );
      });
    },
  );

  test(
    'serves the firmware routes behind the default request middleware',
    () async {
      await _withJourney((host, process) async {
        final refused = await process.check(origin: 'http://synthetic-ui.test');
        expect(refused.statusCode, 403, reason: refused.text);
        expect(refused.header('access-control-allow-origin'), isNull);
        expect(host.github.requests, isEmpty);

        final origin = process._url('/').origin;
        final checked = await process.check(origin: origin);
        expect(checked.statusCode, 200, reason: checked.text);
        expect(checked['status'], 'available', reason: checked.text);
        expect(checked.header('access-control-allow-origin'), origin);
        expect(checked.header('access-control-allow-credentials'), 'true');
        expect(
          checked.header('access-control-allow-methods'),
          contains('POST'),
        );
        expect(
          checked.header('access-control-expose-headers'),
          contains('X-Request-Id'),
          reason: 'the exposed headers are the ones buildWebServerHandler sets',
        );

        final networkBeforePreflight = host.github.requests.length;
        expect(networkBeforePreflight, greaterThan(0));
        final preflight = await process.preflight(_preparePath, origin: origin);
        expect(preflight.statusCode, 200, reason: preflight.text);
        expect(preflight.text, isEmpty);
        expect(preflight.header('access-control-allow-origin'), origin);
        expect(
          preflight.header('access-control-allow-headers'),
          contains('Content-Type'),
        );
        expect(
          host.github.requests.length,
          networkBeforePreflight,
          reason: 'a preflight is answered by middleware, never by a route',
        );
      });
    },
  );

  test(
    'dispatches nothing for absent, uncovered or unauthorized consent',
    () async {
      await _withJourney((host, process) async {
        final machine = host.machine;
        final candidate = await process.checkedCandidate();
        final prepared = await process.prepare(candidate);
        expect(prepared['status'], 'prepared', reason: prepared.text);
        final operationId =
            (prepared['preview']! as Map<String, dynamic>)['operationId']!
                as String;
        expect(machine.transfers, 0);

        final absent = await process.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: false,
          warningCodes: [_syntheticCompatibilityUnknown],
        );
        expect(absent['status'], 'refused', reason: absent.text);
        expect(absent['reason'], 'confirmation_required', reason: absent.text);

        final uncovered = await process.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: true,
          warningCodes: const [],
        );
        expect(uncovered['status'], 'refused', reason: uncovered.text);
        expect(
          uncovered['reason'],
          'warnings_mismatch',
          reason: uncovered.text,
        );

        process.operationAuthority.deny = true;
        final denied = await process.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: true,
          warningCodes: [_syntheticCompatibilityUnknown],
        );
        expect(denied['status'], 'refused', reason: denied.text);
        expect(denied['reason'], 'not_authorized', reason: denied.text);
        expect(process.operationAuthority.requests, hasLength(3));
        expect(
          process.operationAuthority.requests.map((request) => request.action),
          everyElement(FirmwareOnlineOperationAction.confirm),
        );
        process.operationAuthority.deny = false;

        expect(machine.transfers, 0);
        expect(machine.guardApprovals, 0);
        expect(machine.erases, 0);
        expect(process.durableState(operationId), isNull);
        expect(process.durablePin(operationId), isNull);

        host.advance(const Duration(minutes: 1));
        final staged = await process.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: true,
          warningCodes: [_syntheticCompatibilityUnknown],
        );
        expect(staged['status'], 'staged', reason: staged.text);
        expect(machine.transfers, 1);
        expect(machine.guardApprovals, 1);
        expect(machine.erases, 1);

        final replayed = await process.confirm(
          operationId,
          candidate: candidate,
          userConfirmed: true,
          warningCodes: [_syntheticCompatibilityUnknown],
        );
        expect(replayed['status'], 'refused', reason: replayed.text);
        expect(replayed['reason'], 'unknown_operation', reason: replayed.text);
        expect(machine.transfers, 1);
        expect(machine.guardApprovals, 1);
        expect(machine.erases, 1);
        expect(
          process.durableState(operationId),
          FirmwareActivationState.staged,
        );
      });
    },
  );

  test('refuses cancellation and manual checks across a restart', () async {
    await _withJourney((host, process) async {
      var active = process;
      final machine = host.machine;
      final candidate = await active.checkedCandidate();
      final prepared = await active.prepare(candidate);
      expect(prepared['status'], 'prepared', reason: prepared.text);
      final operationId =
          (prepared['preview']! as Map<String, dynamic>)['operationId']!
              as String;
      host.advance(const Duration(minutes: 1));
      final staged = await active.confirm(
        operationId,
        candidate: candidate,
        userConfirmed: true,
        warningCodes: [_syntheticCompatibilityUnknown],
      );
      expect(staged['status'], 'staged', reason: staged.text);
      expect(machine.erases, 1);

      final late = await active.cancel(operationId);
      expect(late['status'], 'refused', reason: late.text);
      expect(late['reason'], 'cancel_not_in_flight', reason: late.text);
      expect(late['operationId'], operationId);

      final transfersBeforeRestart = machine.transfers;
      await active.close();
      host.advance(const Duration(hours: 1));
      active = await host.start();

      final again = await active.cancel(operationId);
      expect(again['status'], 'refused', reason: again.text);
      expect(again['reason'], 'cancel_not_in_flight', reason: again.text);
      expect(machine.transfers, transfersBeforeRestart);
      expect(machine.erases, 1);

      active.activationAuthority.deny = true;
      final denied = await active.reconcile(operationId);
      expect(denied['status'], 'refused', reason: denied.text);
      expect(denied['reason'], 'not_authorized', reason: denied.text);
      expect(active.readback.captures, 0);
      active.activationAuthority.deny = false;

      final status = await active.status(operationId);
      expect(status['status'], 'staged', reason: status.text);
      expect(active.durableState(operationId), FirmwareActivationState.staged);
      expect(machine.transfers, transfersBeforeRestart);
      expect(machine.guardApprovals, 1);
      expect(machine.erases, 1);
    });
  });

  test(
    'releases every owned resource before a restarted host starts',
    () async {
      final host = await _SimulatedHost.create();
      try {
        final first = await host.start();
        expect(first.device.connects, 1);
        expect(
          host.lifecycleTrace,
          isEmpty,
          reason: 'a running composition has released nothing',
        );

        await first.close();
        expect(host.lifecycleTrace, _startedTeardown);
        expect(first.device.disconnects, 1);
        expect(first.device.disposals, 1);
        expect(first.discovery.disposed, isTrue);
        expect(
          first.discovery.deviceSubscriptionCancels,
          1,
          reason:
              'the released device controller keeps no discovery subscriber',
        );

        await first.close();
        expect(
          host.lifecycleTrace,
          _startedTeardown,
          reason: 'closing twice releases nothing twice',
        );

        final second = await host.start();
        expect(
          host.lifecycleTrace,
          _startedTeardown,
          reason: 'the old host released everything before the new one started',
        );
        expect(second.device, isNot(same(first.device)));
        expect(second.device.connects, 1);
        expect(second.device.disconnects, 0);
        expect(second.discovery.disposed, isFalse);

        await second.close();
        expect(host.lifecycleTrace, [..._startedTeardown, ..._startedTeardown]);
      } finally {
        await host.dispose();
      }
    },
  );

  test('releases what it created when startup fails part way', () async {
    final host = await _SimulatedHost.create();
    try {
      await expectLater(
        host.start(
          onStartupCheckpoint: (reached) async {
            if (reached == _StartupCheckpoint.deviceControllerInitialized) {
              throw StateError('synthetic startup failure at $reached');
            }
          },
        ),
        throwsA(isA<StateError>()),
      );
      final afterInitialize = host.compositions.last;
      expect(afterInitialize.controller, isNull);
      expect(afterInitialize.device, isNull);
      expect(afterInitialize.server, isNull);
      expect(afterInitialize.discovery.disposed, isTrue);
      expect(afterInitialize.discovery.deviceSubscriptionCancels, 1);
      expect(host.lifecycleTrace, ['devices.dispose', 'discovery.dispose']);

      host.lifecycleTrace.clear();
      await expectLater(
        host.start(
          onStartupCheckpoint: (reached) async {
            if (reached == _StartupCheckpoint.machineConnected) {
              throw StateError('synthetic startup failure at $reached');
            }
          },
        ),
        throwsA(isA<StateError>()),
      );
      final afterConnect = host.compositions.last;
      expect(afterConnect.device?.disconnects, 1);
      expect(afterConnect.device?.disposals, 1);
      expect(afterConnect.controller, isNotNull);
      expect(afterConnect.server, isNull);
      expect(afterConnect.discovery.disposed, isTrue);
      expect(afterConnect.discovery.deviceSubscriptionCancels, 1);
      expect(host.lifecycleTrace, [
        'device.disconnect',
        'controller.dispose',
        'device.dispose',
        'devices.dispose',
        'discovery.dispose',
      ]);

      host.lifecycleTrace.clear();
      final recovered = await host.start();
      expect(
        host.lifecycleTrace,
        isEmpty,
        reason: 'a start after a released failure releases nothing',
      );
      expect(recovered.device.connects, 1);
      await recovered.close();
      expect(host.lifecycleTrace, _startedTeardown);
    } finally {
      await host.dispose();
    }
  });
}
