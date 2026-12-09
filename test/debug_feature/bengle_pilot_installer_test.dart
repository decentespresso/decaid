import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/debug_feature/bengle_pilot_installer.dart';
import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/cup_warmer.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/impl/bengle/mock_bengle.dart';
import 'package:reaprime/src/models/device/led_strip.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/scale_calibration.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/firmware_wake_window.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/test_de1.dart';
import '../unit/services/firmware/package_fixtures.dart';

/// The synthetic Bengle fixture pins this source and declares its first seven
/// characters as the readback prefix.
const String _pinnedPrefix = 'fedcba9';
const int _installedBuild = 1300;
const int _candidateBuild = 1358;

final class _FakeBengle extends TestDe1
    implements BengleInterface, ManagedFirmwareUploadCapability {
  _FakeBengle({super.serialNumber = '42', this.sessionId = 'session-a'});

  String sessionId;
  int generation = 1;
  String model = benglePilotModel;
  int managedUploads = 0;
  int guardApprovals = 0;
  int legacyUploads = 0;
  final List<double> progress = [];
  Completer<void>? uploadGate;

  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1',
    model: model,
    serialNumber: serialNumber,
    groupHeadControllerPresent: false,
    extra: const {},
  );

  @override
  FirmwareManagedEraseBoundary? get managedFirmwareBoundary =>
      FirmwareManagedEraseBoundary(
        sessionId: sessionId,
        connectionGeneration: generation,
        durableMachineId: serialNumber,
      );

  @override
  Future<void> updateFirmware(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
  }) async {
    legacyUploads++;
  }

  @override
  Future<void> updateFirmwareManaged(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  }) async {
    managedUploads++;
    onProgress(0.4);
    final pending = uploadGate;
    if (pending != null) await pending.future;
    guard(managedFirmwareBoundary!);
    guardApprovals++;
    onProgress(1);
  }

  @override
  Future<ScaleCalibrationState> getScaleCalibrationState() =>
      throw UnimplementedError();

  @override
  Future<bool> startScaleCalibration(
    ScaleCalibrationCommand command, {
    double? weightGrams,
  }) => throw UnimplementedError();

  @override
  Future<void> setCupWarmerTemperature(double celsius) =>
      throw UnimplementedError();

  @override
  Future<double> getCupWarmerTemperature() => throw UnimplementedError();

  @override
  Future<void> setCupWarmerEnabled(bool enabled) => throw UnimplementedError();

  @override
  Future<bool> getCupWarmerEnabled() => throw UnimplementedError();

  @override
  Future<double?> getCupWarmerCurrentTemperature() =>
      throw UnimplementedError();

  @override
  Future<void> setCupWarmerPreheat({
    required bool enabled,
    required int leadMinutes,
  }) => throw UnimplementedError();

  @override
  Future<CupWarmerPreheatState> getCupWarmerPreheatState() =>
      throw UnimplementedError();

  @override
  Future<void> setInactivitySleepTimeout(int minutes) =>
      throw UnimplementedError();

  @override
  Future<void> pushFirmwareWakeSchedule({
    required int secondsSinceSundayLocal,
    required List<FirmwareWakeWindow> windows,
  }) => throw UnimplementedError();

  @override
  Stream<ScaleSnapshot> get weightSnapshot => const Stream.empty();

  @override
  Future<void> tareIntegratedScale() => throw UnimplementedError();

  @override
  Future<void> setStopAtWeightTarget(double grams) =>
      throw UnimplementedError();

  @override
  Future<double> getStopAtWeightTarget() => throw UnimplementedError();

  @override
  Stream<double> get stopAtWeightTarget => const Stream.empty();

  @override
  Stream<LedStripState?> get ledStripState => const Stream.empty();

  @override
  Future<LedStripState?> getLedStripState() => throw UnimplementedError();

  @override
  Future<void> setLedStrip(LedStripState state) => throw UnimplementedError();

  @override
  Future<void> previewLedStrip({Color16? front, Color16? back}) =>
      throw UnimplementedError();

  @override
  Future<void> clearLedStripPreview() => throw UnimplementedError();

  @override
  Future<void> commitLedStrip() => throw UnimplementedError();

  @override
  Future<LedStripState?> resetLedStrip() => throw UnimplementedError();

  @override
  Future<void> setStopAtTemperatureTarget(double celsius) =>
      throw UnimplementedError();

  @override
  Future<double> getStopAtTemperatureTarget() => throw UnimplementedError();

  @override
  Stream<double> get stopAtTemperatureTarget => const Stream.empty();

  @override
  Stream<bool> get probeAttached => const Stream.empty();

  @override
  Stream<double> get probeTemperature => const Stream.empty();
}

BenglePilotEvidence _evidence({
  String? serial = '42',
  int? build = _installedBuild,
  String? commit = _pinnedPrefix,
  bool? dirty = false,
  MachineState? state = MachineState.idle,
  String? model = benglePilotModel,
  TransportType transport = TransportType.ble,
}) => BenglePilotEvidence(
  transport: transport,
  model: model,
  serial: serial,
  installedBuild: build,
  sourceCommit: commit,
  sourceDirty: dirty,
  operatingState: state,
);

final class _FakeReader implements BenglePilotEvidenceReader {
  bool supported = true;
  final Map<De1Interface, BenglePilotEvidence> byMachine = {};
  BenglePilotEvidence? fallback;
  void Function()? beforeReturn;
  int reads = 0;

  @override
  bool supportsTransport(De1Interface machine) => supported;

  @override
  Future<BenglePilotEvidence> read(De1Interface machine) async {
    reads++;
    final evidence = byMachine[machine] ?? fallback;
    if (evidence == null) {
      throw const BenglePilotEvidenceUnavailable('scripted_absent');
    }
    beforeReturn?.call();
    return evidence;
  }
}

final class _Clock {
  DateTime now = DateTime.utc(2026, 5, 1, 9);
  Duration offset = Duration.zero;

  DateTime call() => now.add(offset);

  void advance(Duration duration) => now = now.add(duration);
}

FirmwareOnlineCandidateIdentity _identityOf(
  FirmwareReleaseCandidate candidate,
) => FirmwareOnlineCandidateIdentity.fromJson(<String, Object?>{
  'repository': candidate.repository,
  'releaseId': candidate.releaseId,
  'releaseTag': candidate.releaseTag,
  'releaseVersion': candidate.releaseVersion.toString(),
  'machineFamily': candidate.family.wireName,
  'channel': candidate.channel.wireName,
  'isPrerelease': candidate.isPrerelease,
  'descriptorAssetId': candidate.descriptorAssetId,
  'descriptorByteLength': candidate.descriptorByteLength,
  'descriptorSha256': candidate.descriptorSha256,
  'archiveAssetId': candidate.archiveAssetId,
  'archiveByteLength': candidate.archiveByteLength,
  'archiveSha256': candidate.archiveSha256,
});

De1ShotSettings _shotSettings() => De1ShotSettings(
  steamSetting: 0,
  targetSteamTemp: 150,
  targetSteamDuration: 30,
  targetHotWaterTemp: 75,
  targetHotWaterVolume: 50,
  targetHotWaterDuration: 30,
  targetShotVolume: 36,
  groupTemp: 94,
);

final class _Counter {
  int acquires = 0;
}

final class _Acquirer implements FirmwareManagedPackageAcquirer {
  _Acquirer({required this.counter, required this.package});

  final _Counter counter;
  final SyntheticPackage package;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) {
    counter.acquires++;
    return Future<FirmwarePackageResult>.value(
      syntheticAcquirer().verifyArchive(
        candidate: candidate,
        archiveBytes: package.archiveBytes,
      ),
    );
  }
}

final class _Harness {
  _Harness({
    required this.root,
    required this.clock,
    required this.reader,
    required this.store,
    required this.installer,
    required this.package,
    required this.counter,
    required this.checks,
  });

  final Directory root;
  final _Clock clock;
  final _FakeReader reader;
  final FirmwareActivationStore store;
  final BenglePilotInstaller installer;
  final SyntheticPackage package;
  final _Counter counter;
  final List<FirmwareReleaseCheck> checks;

  void close() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  }
}

_Harness _harness({
  _Clock? clock,
  FirmwareActivationStore? store,
  _FakeReader? reader,
  BenglePilotInstaller? installer,
}) {
  final root = Directory.systemTemp.createTempSync('bengle-pilot-');
  final tick = clock ?? _Clock();
  final package = SyntheticPackage(family: 'bengle', channel: 'nightly');
  final fakeReader = reader ?? _FakeReader();
  final counter = _Counter();
  final activationStore =
      store ?? FirmwareActivationStore(supportRoot: root.path, now: tick.call);
  final checks = <FirmwareReleaseCheck>[];
  return _Harness(
    root: root,
    clock: tick,
    reader: fakeReader,
    store: activationStore,
    package: package,
    counter: counter,
    checks: checks,
    installer:
        installer ??
        BenglePilotInstaller(
          controller: _controller,
          store: activationStore,
          checkRelease: ({required family, required channel}) async {
            final result = FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.available,
              candidate: package.candidate,
              checkedAt: tick(),
              age: Duration.zero,
            );
            checks.add(result);
            return result;
          },
          packageAcquirer: _Acquirer(counter: counter, package: package),
          evidenceReader: fakeReader,
          clock: tick.call,
        ),
  );
}

late De1Controller _controller;
late DeviceController _devices;

Future<void> _connect(TestDe1 machine) async {
  await _controller.connectToDe1(machine);
  machine.emitShotSettings(_shotSettings());
  await _controller.initSettled.firstWhere((generation) => generation != null);
}

Future<FirmwareManagedInstallClient> _clientFor(
  BenglePilotInstaller installer,
  De1Interface machine,
) async {
  final binding = installer.bind(machine);
  expect(binding, isNotNull, reason: 'the pilot entry is offered');
  expect(binding!.machine, same(machine));
  return binding.client;
}

FirmwareManagedInstallReadback? _readbackOf(
  FirmwareManagedInstallClient client,
) => (client as FirmwareManagedInstallReadbackSource).readback;

Future<void> _observe(FirmwareManagedInstallClient client) =>
    (client as FirmwareManagedInstallReadbackSource).observe();

FirmwareActivationTarget _targetFor(String serial) => FirmwareActivationTarget(
  family: FirmwareReleaseFamily.bengle,
  model: benglePilotModel,
  durableMachineId: serial,
);

FirmwareActivationLookup _recordFor(
  FirmwareActivationStore store,
  String serial,
) => store.readForTarget(_targetFor(serial));

Future<FirmwareOnlinePrepareResult> _prepareFirstCandidate(
  FirmwareManagedInstallClient client, {
  FirmwareReleaseCandidate? published,
}) async {
  final checked = await client.check();
  final candidate = checked.candidate ?? published;
  if (candidate == null) {
    throw StateError('the check published no candidate and none was supplied');
  }
  return client.prepare(candidate: _identityOf(candidate));
}

Future<FirmwareOnlineConfirmResult> _confirmPrepared(
  FirmwareManagedInstallClient client,
  FirmwareOnlinePrepareResult prepared, {
  void Function(double progress)? onProgress,
  bool userConfirmed = true,
}) {
  final preview = prepared.preview!;
  return client.confirm(
    confirmation: FirmwareOnlineConfirmation(
      operationId: preview.operationId,
      candidate: _identityOf(preview.candidate),
      warningCodes: preview.warningCodes,
      userConfirmed: userConfirmed,
    ),
    onProgress: onProgress,
  );
}

void main() {
  setUp(() async {
    _devices = DeviceController([MockDeviceDiscoveryService()]);
    await _devices.initialize();
    _controller = De1Controller(
      controller: _devices,
      maxPendingDeviceWrites: 3,
    );
  });

  tearDown(() async {
    await _controller.dispose();
    _devices.dispose();
  });

  group('binding', () {
    test('is refused for a machine that is not a Bengle', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = TestDe1();
      addTearDown(machine.dispose);

      expect(harness.installer.bind(machine), isNull);
    });

    test('is refused for a simulated Bengle', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = MockBengle();
      addTearDown(machine.dispose);

      expect(harness.installer.bind(machine), isNull);
    });

    test('is refused off the BLE path', () async {
      final reader = _FakeReader()..supported = false;
      final harness = _harness(reader: reader);
      addTearDown(harness.close);
      final machine = _FakeBengle();
      addTearDown(machine.dispose);
      await _connect(machine);

      expect(
        harness.installer.bind(machine),
        isNull,
        reason: 'this tester only runs on the BLE path',
      );
    });

    test(
      'is refused for a machine the controller is not connected to',
      () async {
        final harness = _harness();
        addTearDown(harness.close);
        final connected = _FakeBengle(serialNumber: '42');
        addTearDown(connected.dispose);
        final other = _FakeBengle(serialNumber: '43');
        addTearDown(other.dispose);
        await _connect(connected);

        expect(harness.installer.bind(other), isNull);
      },
    );

    test('is offered before the machine identified itself', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle();
      addTearDown(machine.dispose);
      machine.model = 'Unknown';
      await _connect(machine);

      final binding = harness.installer.bind(machine);
      expect(binding, isNotNull, reason: 'the route can open early');
      expect(binding!.client.target, isNull);
      expect(
        managedInstallClientFor(binding, machine),
        isNotNull,
        reason: 'an early client keeps the entry available',
      );
      expect(
        managedInstallClientFor(binding, _FakeBengle()),
        isNull,
        reason: 'the entry belongs to one machine only',
      );
    });
  });

  group('one install', () {
    test('stages exactly one guarded transfer and reports progress', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle(serialNumber: '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence();
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      expect(client.target?.serial, '42');
      expect(client.target?.family, FirmwareReleaseFamily.bengle);
      expect(harness.checks, isEmpty);

      final prepared = await _prepareFirstCandidate(client);
      expect(prepared.status, FirmwareOnlinePreviewStatus.prepared);
      final preview = prepared.preview!;
      expect(preview.expectedBuild, _candidateBuild);
      expect(preview.model, benglePilotModel);
      expect(
        machine.managedUploads,
        0,
        reason: 'nothing written before consent',
      );
      expect(harness.counter.acquires, 1);

      final progress = <double>[];
      final outcome = await _confirmPrepared(
        client,
        prepared,
        onProgress: progress.add,
      );

      expect(outcome.status, FirmwareOnlineConfirmStatus.staged);
      expect(machine.managedUploads, 1);
      expect(machine.guardApprovals, 1);
      expect(machine.legacyUploads, 0);
      expect(progress, [0.4, 1]);
      expect(
        _readbackOf(client)?.verified,
        isNull,
        reason: 'a staged transfer is not a verified running firmware',
      );
      final record = _recordFor(harness.store, '42');
      expect(record, isA<FirmwareActivationFound>());
      expect(
        (record as FirmwareActivationFound).record.state,
        FirmwareActivationState.staged,
      );
    });

    test('refuses a confirmation without an explicit affirmation', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle();
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence();
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      final prepared = await _prepareFirstCandidate(client);
      final outcome = await _confirmPrepared(
        client,
        prepared,
        userConfirmed: false,
      );

      expect(outcome.status, FirmwareOnlineConfirmStatus.refused);
      expect(outcome.reason, BenglePilotRefusal.consentRequired);
      expect(machine.managedUploads, 0);
      expect(_recordFor(harness.store, '42'), isA<FirmwareActivationMissing>());
    });

    test('cannot replay a confirmation after it was submitted', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle();
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence();
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      final prepared = await _prepareFirstCandidate(client);
      final first = await _confirmPrepared(client, prepared);
      expect(first.status, FirmwareOnlineConfirmStatus.staged);

      final replay = await _confirmPrepared(client, prepared);
      expect(replay.status, FirmwareOnlineConfirmStatus.refused);
      expect(machine.managedUploads, 1, reason: 'no second transfer');
    });

    test(
      'refuses a second attempt while the staged record is pending',
      () async {
        final harness = _harness();
        addTearDown(harness.close);
        final machine = _FakeBengle();
        addTearDown(machine.dispose);
        harness.reader.byMachine[machine] = _evidence();
        await _connect(machine);

        final client = await _clientFor(harness.installer, machine);
        final prepared = await _prepareFirstCandidate(client);
        expect(
          (await _confirmPrepared(client, prepared)).status,
          FirmwareOnlineConfirmStatus.staged,
        );

        final again = await _prepareFirstCandidate(client);
        expect(again.status, FirmwareOnlinePreviewStatus.refused);
        expect(again.reason, BenglePilotRefusal.pendingOperation);
        expect(harness.counter.acquires, 1, reason: 'not downloaded again');
        expect(machine.managedUploads, 1);
      },
    );
  });

  group('guards', () {
    Future<void> expectRefused({
      required BenglePilotEvidence evidence,
      required String reason,
      bool afterCheck = false,
    }) async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle(serialNumber: evidence.serial ?? '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = evidence;
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      if (afterCheck) await client.check();
      final prepared = await _prepareFirstCandidate(
        client,
        published: harness.package.candidate,
      );

      expect(prepared.status, FirmwareOnlinePreviewStatus.refused);
      expect(prepared.reason, reason);
      expect(machine.managedUploads, 0);
      expect(_recordFor(harness.store, '42'), isA<FirmwareActivationMissing>());
    }

    test('refuses a published build that is not newer', () async {
      await expectRefused(
        evidence: _evidence(build: _candidateBuild),
        reason: BenglePilotRefusal.releaseNotNewer,
      );
    });

    test('refuses a published build older than the installed one', () async {
      await expectRefused(
        evidence: _evidence(build: _candidateBuild + 1),
        reason: BenglePilotRefusal.releaseNotNewer,
      );
    });

    test('refuses when the installed build is unknown', () async {
      await expectRefused(
        evidence: _evidence(build: null),
        reason: BenglePilotRefusal.installedBuildUnknown,
      );
    });

    test('refuses while the machine is not idle', () async {
      await expectRefused(
        evidence: _evidence(state: MachineState.espresso),
        reason: BenglePilotRefusal.machineNotQuiescent,
      );
    });

    test('refuses while the operating state is unknown', () async {
      await expectRefused(
        evidence: _evidence(state: null),
        reason: BenglePilotRefusal.machineNotQuiescent,
      );
    });

    test('refuses a machine that reports no serial', () async {
      await expectRefused(
        evidence: _evidence(serial: null),
        reason: BenglePilotRefusal.targetUnavailable,
      );
    });

    test('refuses a fresh serial that is not the connected one', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle(serialNumber: '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence(serial: '99');
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      final prepared = await _prepareFirstCandidate(
        client,
        published: harness.package.candidate,
      );

      expect(prepared.status, FirmwareOnlinePreviewStatus.refused);
      expect(prepared.reason, BenglePilotRefusal.serialMismatch);
      expect(_readbackOf(client)?.boundSerial, '42');
      expect(machine.managedUploads, 0);
    });

    test('refuses a machine that is not identified as a Bengle', () async {
      await expectRefused(
        evidence: _evidence(model: 'DE1Pro'),
        reason: BenglePilotRefusal.targetUnavailable,
      );
    });
  });

  test('a connection replaced during a live read is refused', () async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = _FakeBengle();
    addTearDown(machine.dispose);
    harness.reader.byMachine[machine] = _evidence();
    await _connect(machine);
    final client = await _clientFor(harness.installer, machine);
    harness.reader.beforeReturn = () => machine.generation++;

    final check = await client.check();

    expect(check.detail, BenglePilotRefusal.targetChanged);
    expect(check.candidate, isNull);
    expect(harness.checks, isEmpty);
    expect(machine.managedUploads, 0);
  });

  test('can prepare after the initially unknown model is read', () async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = _FakeBengle()..model = 'Unknown';
    addTearDown(machine.dispose);
    harness.reader.byMachine[machine] = _evidence();
    await _connect(machine);
    final client = await _clientFor(harness.installer, machine);
    expect(client.target, isNull);

    final prepared = await _prepareFirstCandidate(client);

    expect(prepared.status, FirmwareOnlinePreviewStatus.prepared);
    expect(machine.managedUploads, 0);
  });

  group('sequential machines', () {
    test('installs on two compatible machines one after the other', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final first = _FakeBengle(serialNumber: '42');
      addTearDown(first.dispose);
      final second = _FakeBengle(serialNumber: '43', sessionId: 'session-b');
      addTearDown(second.dispose);
      harness.reader.byMachine[first] = _evidence(serial: '42');
      harness.reader.byMachine[second] = _evidence(serial: '43');
      await _connect(first);

      final firstClient = await _clientFor(harness.installer, first);
      final firstPrepared = await _prepareFirstCandidate(firstClient);
      expect(
        (await _confirmPrepared(firstClient, firstPrepared)).status,
        FirmwareOnlineConfirmStatus.staged,
      );

      await _controller.connectToDe1(second);
      second.emitShotSettings(_shotSettings());
      await _controller.initSettled.firstWhere(
        (generation) => generation != null,
      );

      final secondClient = await _clientFor(harness.installer, second);
      expect(secondClient.target?.serial, '43');
      expect(secondClient, isNot(same(firstClient)));

      final staleConsent = await _confirmPrepared(firstClient, firstPrepared);
      expect(staleConsent.status, FirmwareOnlineConfirmStatus.refused);
      expect(staleConsent.reason, BenglePilotRefusal.consentStale);
      expect(second.managedUploads, 0, reason: 'no consent from elsewhere');

      final secondPrepared = await _prepareFirstCandidate(secondClient);
      expect(secondPrepared.status, FirmwareOnlinePreviewStatus.prepared);
      expect(
        (await _confirmPrepared(secondClient, secondPrepared)).status,
        FirmwareOnlineConfirmStatus.staged,
      );

      expect(first.managedUploads, 1);
      expect(second.managedUploads, 1);
      final firstRecord = _recordFor(harness.store, '42');
      final secondRecord = _recordFor(harness.store, '43');
      expect(firstRecord, isA<FirmwareActivationFound>());
      expect(secondRecord, isA<FirmwareActivationFound>());
      expect(
        (firstRecord as FirmwareActivationFound).record.target.durableMachineId,
        '42',
      );
      expect(
        (secondRecord as FirmwareActivationFound)
            .record
            .target
            .durableMachineId,
        '43',
      );
    });

    test('a reconnect cannot carry an earlier consent', () async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = _FakeBengle(serialNumber: '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence();
      await _connect(machine);

      final client = await _clientFor(harness.installer, machine);
      final prepared = await _prepareFirstCandidate(client);
      expect(prepared.status, FirmwareOnlinePreviewStatus.prepared);

      machine.sessionId = 'session-after-reconnect';
      machine.generation = 2;

      final outcome = await _confirmPrepared(client, prepared);
      expect(outcome.status, FirmwareOnlineConfirmStatus.refused);
      expect(outcome.reason, BenglePilotRefusal.targetChanged);
      expect(machine.managedUploads, 0);
      expect(machine.guardApprovals, 0);
      expect(_recordFor(harness.store, '42'), isA<FirmwareActivationMissing>());
    });
  });

  group('after a restart', () {
    Future<_Harness> stageOnFirstAttempt() async {
      final harness = _harness();
      final machine = _FakeBengle(serialNumber: '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence();
      await _connect(machine);
      final client = await _clientFor(harness.installer, machine);
      final prepared = await _prepareFirstCandidate(client);
      final outcome = await _confirmPrepared(client, prepared);
      expect(outcome.status, FirmwareOnlineConfirmStatus.staged);
      harness.clock.advance(const Duration(hours: 1));
      return harness;
    }

    Future<FirmwareManagedInstallClient> restartedClient(
      _Harness harness,
      _FakeBengle machine,
    ) async {
      final restarted = BenglePilotInstaller(
        controller: _controller,
        store: harness.store,
        checkRelease: ({required family, required channel}) async =>
            FirmwareReleaseCheck(
              family: family,
              channel: channel,
              status: FirmwareReleaseCheckStatus.available,
              candidate: harness.package.candidate,
            ),
        packageAcquirer: _Acquirer(
          counter: harness.counter,
          package: harness.package,
        ),
        evidenceReader: harness.reader,
        clock: harness.clock.call,
      );
      return _clientFor(restarted, machine);
    }

    test(
      'verifies the pinned build and clean source after a restart',
      () async {
        final harness = await stageOnFirstAttempt();
        addTearDown(harness.close);
        final machine = _FakeBengle(serialNumber: '42');
        addTearDown(machine.dispose);
        harness.reader.byMachine[machine] = _evidence(
          build: _candidateBuild,
          commit: _pinnedPrefix,
          dirty: false,
        );
        await _connect(machine);

        final client = await restartedClient(harness, machine);
        await _observe(client);

        final verified = _readbackOf(client)?.verified;
        expect(verified, isNotNull);
        expect(verified!.build, _candidateBuild);
        expect(verified.sourceCommit, _pinnedPrefix);
        expect(verified.sourceClean, isTrue);
        expect(verified.afterRestart, isTrue);
        final record = _recordFor(harness.store, '42');
        expect(record, isA<FirmwareActivationFound>());
        expect(
          (record as FirmwareActivationFound).record.state,
          FirmwareActivationState.verifiedActive,
        );
      },
    );

    test(
      'historical verification is not proof of a different current build',
      () async {
        final harness = await stageOnFirstAttempt();
        addTearDown(harness.close);
        final machine = _FakeBengle(serialNumber: '42');
        addTearDown(machine.dispose);
        harness.reader.byMachine[machine] = _evidence(build: _candidateBuild);
        await _connect(machine);
        final client = await restartedClient(harness, machine);
        await _observe(client);
        expect(_readbackOf(client)?.verified, isNotNull);

        harness.reader.byMachine[machine] = _evidence(build: _installedBuild);
        await _observe(client);

        expect(_readbackOf(client)?.installedBuild, _installedBuild);
        expect(_readbackOf(client)?.verified, isNull);
        expect(
          (_recordFor(
            harness.store,
            '42',
          ) as FirmwareActivationFound).record.state,
          FirmwareActivationState.verifiedActive,
        );
      },
    );

    test('does not verify a dirty or older readback', () async {
      final harness = await stageOnFirstAttempt();
      addTearDown(harness.close);
      final machine = _FakeBengle(serialNumber: '42');
      addTearDown(machine.dispose);
      harness.reader.byMachine[machine] = _evidence(
        build: _candidateBuild,
        commit: _pinnedPrefix,
        dirty: true,
      );
      await _connect(machine);

      final client = await restartedClient(harness, machine);
      await _observe(client);

      expect(_readbackOf(client)?.verified, isNull);
      final record = _recordFor(harness.store, '42');
      expect(
        (record as FirmwareActivationFound).record.state,
        FirmwareActivationState.staged,
        reason: 'the staged record stays staged, never verified',
      );
    });
  });

  group('source word', () {
    test('decodes a clean pinned source', () {
      final readback = benglePilotSourceReadback(0xFEDCBA90);

      expect(readback.commitPrefix, _pinnedPrefix);
      expect(readback.dirty, isFalse);
    });

    test('decodes a dirty source', () {
      final readback = benglePilotSourceReadback(0xFEDCBA91);

      expect(readback.commitPrefix, _pinnedPrefix);
      expect(readback.dirty, isTrue);
    });

    test('keeps an unrecognized flag unknown', () {
      final readback = benglePilotSourceReadback(0xFEDCBA9A);

      expect(readback.commitPrefix, _pinnedPrefix);
      expect(readback.dirty, isNull, reason: 'never read as clean');
    });

    test('treats an absent word as absent evidence', () {
      final readback = benglePilotSourceReadback(0);

      expect(readback.commitPrefix, isNull);
      expect(readback.dirty, isNull);
    });
  });
}
