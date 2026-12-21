import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/debug_feature/debug_item_details_view.dart';
import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:reaprime/src/services/firmware/bengle_firmware_release.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_online_preview.dart';
import 'package:reaprime/src/services/firmware/firmware_package.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/test_de1.dart';
import '../unit/services/firmware/package_fixtures.dart';

final class _SessionMachine extends TestDe1 {
  int connectCalls = 0;

  @override
  Stream<bool> get ready => const Stream.empty();

  @override
  Future<void> onConnect() async => connectCalls++;
}

const String _sessionId = 'session-managed-install';
const int _connectionGeneration = 3;
const String _durableMachineId = 'DE1-0042-OPAQUE';
const String _otherSessionId = 'session-after-reconnect';
final DateTime _startedAt = DateTime.utc(2026, 4, 5, 6, 7, 8);

const FirmwareManagedInstallTarget _boundTarget = FirmwareManagedInstallTarget(
  family: FirmwareReleaseFamily.de1,
  model: 'DE1Pro',
  sessionId: _sessionId,
);

final class _Discovery {
  _Discovery(this.candidate);

  final FirmwareReleaseCandidate? candidate;
  int calls = 0;

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) async {
    calls++;
    final published = candidate;
    return FirmwareReleaseCheck(
      family: family,
      channel: channel,
      status: published == null
          ? FirmwareReleaseCheckStatus.nonePublished
          : FirmwareReleaseCheckStatus.available,
      candidate: published,
      checkedAt: _startedAt,
      age: Duration.zero,
    );
  }
}

final class _Session implements FirmwareManagedSessionReader {
  _Session({this.installedBuild = 1300});

  final int installedBuild;
  int reads = 0;
  Completer<void>? gate;

  @override
  Future<FirmwareManagedMachineEvidence> read() async {
    reads++;
    final pending = gate;
    if (pending != null) await pending.future;
    return FirmwareManagedMachineEvidence(
      family: FirmwareReleaseFamily.de1,
      model: 'DE1Pro',
      durableMachineId: _durableMachineId,
      sessionId: _sessionId,
      connectionGeneration: _connectionGeneration,
      installedBuild: installedBuild,
      installedSourceCommit: 'abc1234',
      installedSourceDirty: false,
    );
  }
}

/// Reports one unknown compatibility fact, so a preview always has exactly one
/// warning to acknowledge.
final class _Evaluator implements FirmwareManagedCompatibilityEvaluator {
  const _Evaluator(this.warningCode);

  final String warningCode;

  @override
  FirmwareManagedCompatibilityAssessment evaluate({
    required FirmwareReleaseArtifact artifact,
    required FirmwareManagedMachineEvidence machine,
  }) => FirmwareManagedCompatibilityAssessment(
    outcome: FirmwareManagedCompatibility.compatible,
    unknownCodes: [warningCode],
  );
}

final class _Acquirer implements FirmwareManagedPackageAcquirer {
  _Acquirer(this.package);

  final SyntheticPackage package;
  int calls = 0;

  @override
  Future<FirmwarePackageResult> acquire({
    required FirmwareReleaseCandidate candidate,
    Future<void>? cancellation,
  }) async {
    calls++;
    return syntheticAcquirer().verifyArchive(
      candidate: candidate,
      archiveBytes: package.archiveBytes,
    );
  }
}

final class _Uploader implements FirmwareManagedUploader {
  int transfers = 0;
  int erases = 0;
  bool indeterminate = false;
  Completer<void>? gate;

  @override
  Future<FirmwareManagedTransferOutcome> transfer({
    required FirmwareVerifiedPackage package,
    required FirmwareManagedPreEraseGuard guard,
    Future<void>? cancellation,
  }) async {
    transfers++;
    final pending = gate;
    if (pending != null) await pending.future;
    guard(
      const FirmwareManagedEraseBoundary(
        sessionId: _sessionId,
        connectionGeneration: _connectionGeneration,
        durableMachineId: _durableMachineId,
      ),
    );
    erases++;
    return indeterminate
        ? const FirmwareManagedTransferOutcome.indeterminate()
        : const FirmwareManagedTransferOutcome.succeeded();
  }
}

/// The narrow client the view is given, forwarding every managed call to the
/// real preview service and recording what the view asked for.
final class _Client implements FirmwareManagedInstallClient {
  _Client({required this.previews, required this.discovery});

  final FirmwareOnlinePreviewService previews;
  final _Discovery discovery;

  FirmwareManagedInstallTarget? bound = _boundTarget;
  int checks = 0;
  int prepares = 0;
  int confirms = 0;
  final List<String> abandoned = [];
  final List<FirmwareOnlineConfirmation> confirmations = [];
  FirmwareOnlinePreview? lastPreview;

  @override
  FirmwareManagedInstallTarget? get target => bound;

  @override
  Future<FirmwareReleaseCheck> check() {
    checks++;
    return discovery.check(
      family: FirmwareReleaseFamily.de1,
      channel: FirmwareReleaseChannel.stable,
    );
  }

  @override
  Future<FirmwareOnlinePrepareResult> prepare({
    required FirmwareOnlineCandidateIdentity candidate,
  }) async {
    prepares++;
    final result = await previews.prepare(candidate: candidate);
    final preview = result.preview;
    if (preview != null) lastPreview = preview;
    return result;
  }

  bool throwOnConfirm = false;
  void Function(double progress)? confirmProgress;

  @override
  Future<FirmwareOnlineConfirmResult> confirm({
    required FirmwareOnlineConfirmation confirmation,
    void Function(double progress)? onProgress,
  }) {
    confirms++;
    confirmations.add(confirmation);
    confirmProgress = onProgress;
    if (throwOnConfirm) throw StateError('scripted install command fault');
    return previews.confirm(confirmation: confirmation);
  }

  @override
  FirmwareOnlineAbandonResult abandon({required String operationId}) {
    abandoned.add(operationId);
    return previews.abandon(operationId: operationId);
  }
}

final class _Harness {
  _Harness({
    required this.supportRoot,
    required this.package,
    required this.discovery,
    required this.session,
    required this.acquirer,
    required this.uploader,
    required this.client,
  });

  final Directory supportRoot;
  final SyntheticPackage package;
  final _Discovery discovery;
  final _Session session;
  final _Acquirer acquirer;
  final _Uploader uploader;
  final _Client client;

  void close() {
    if (supportRoot.existsSync()) supportRoot.deleteSync(recursive: true);
  }
}

_Harness _harness({
  int installedBuild = 1300,
  String warningCode = 'compatibility_history_unknown',
}) {
  final supportRoot = Directory.systemTemp.createTempSync(
    'managed-install-ui-',
  );
  final package = SyntheticPackage();
  final discovery = _Discovery(package.candidate);
  final session = _Session(installedBuild: installedBuild);
  final acquirer = _Acquirer(package);
  final uploader = _Uploader();
  var minted = 0;
  final managed = FirmwareManagedApplyService(
    activationStore: FirmwareActivationStore(supportRoot: supportRoot.path),
    sessionReader: session,
    packageAcquirer: acquirer,
    compatibilityEvaluator: _Evaluator(warningCode),
    uploader: uploader,
    operationIdFactory: () => 'op-${++minted}',
  );
  return _Harness(
    supportRoot: supportRoot,
    package: package,
    discovery: discovery,
    session: session,
    acquirer: acquirer,
    uploader: uploader,
    client: _Client(
      previews: FirmwareOnlinePreviewService(
        discovery: discovery.check,
        delegate: managed,
        clock: () => _startedAt,
        lifetime: const Duration(minutes: 2),
      ),
      discovery: discovery,
    ),
  );
}

Future<void> _pumpView(
  WidgetTester tester, {
  required TestDe1 machine,
  De1Controller? controller,
  FirmwareManagedInstallBinding? binding,
  FirmwareManagedInstallBinding? betaBinding,
  bool tabletViewport = false,
}) async {
  if (tabletViewport) {
    tester.view.physicalSize = const Size(1340, 736);
    tester.view.devicePixelRatio = 213 / 160;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  } else {
    await tester.binding.setSurfaceSize(const Size(1200, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }
  await tester.pumpWidget(
    ScaffoldMessenger(
      child: ShadApp(
        home: De1DebugView(
          key: ValueKey(machine),
          machine: machine,
          de1Controller: controller,
          managedInstall: binding,
          managedBetaInstall: betaBinding,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(managedFirmwareEntryKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(managedFirmwareEntryKey));
  await tester.pumpAndSettle();
}

Future<void> _check(WidgetTester tester) async {
  await tester.tap(find.byKey(managedFirmwareCheckKey));
  await tester.pumpAndSettle();
}

Future<void> _selectPublished(WidgetTester tester) async {
  await tester.tap(find.byKey(managedFirmwareCandidateKey));
  await tester.pumpAndSettle();
}

Future<void> _prepare(WidgetTester tester) async {
  await tester.tap(find.byKey(managedFirmwarePrepareKey));
  await tester.pumpAndSettle();
}

Future<void> _acknowledge(WidgetTester tester) async {
  await tester.tap(find.byKey(managedFirmwareAcknowledgeKey));
  await tester.pump();
}

void registerManagedInstallPreviewTests() {
  testWidgets('checking an explicit beta does not check the stable stream', (
    tester,
  ) async {
    final stable = _harness();
    final beta = _harness();
    addTearDown(stable.close);
    addTearDown(beta.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: stable.client,
      ),
      betaBinding: FirmwareManagedInstallBinding(
        machine: machine,
        client: beta.client,
      ),
    );
    final betaEntry = find.text('Check beta firmware');
    await tester.ensureVisible(betaEntry);
    await tester.tap(betaEntry);
    await tester.pumpAndSettle();
    await _check(tester);

    expect(beta.discovery.calls, 1);
    expect(stable.discovery.calls, 0);
    expect(beta.uploader.transfers, 0);
  });

  testWidgets('opening a managed debug view preserves the current session', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    final controller = De1Controller(controller: DeviceController([]));
    addTearDown(controller.dispose);
    final machine = _SessionMachine();
    controller.adoptDevice(machine);

    await _pumpView(
      tester,
      machine: machine,
      controller: controller,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    expect(find.byKey(managedFirmwareEntryKey), findsOneWidget);
    expect(machine.connectCalls, 0, reason: 'must not renew the bound session');
  });

  testWidgets('offers the entry only for the exact bound machine', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);

    await _pumpView(tester, machine: machine);
    expect(find.byKey(managedFirmwareEntryKey), findsNothing);

    final other = TestDe1();
    addTearDown(other.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: other,
        client: harness.client,
      ),
    );
    expect(
      find.byKey(managedFirmwareEntryKey),
      findsNothing,
      reason: 'offered for a client bound to another machine',
    );

    harness.client.bound = null;
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );
    expect(
      find.byKey(managedFirmwareEntryKey),
      findsNothing,
      reason: 'offered without a supported active target',
    );

    harness.client.bound = _boundTarget;
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );
    expect(find.byKey(managedFirmwareEntryKey), findsOneWidget);
  });

  testWidgets('checks metadata, prepares the selection and reports staged', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);

    expect(harness.discovery.calls, 1);
    expect(find.text('Release 1.2.3'), findsOneWidget);
    expect(find.text('Firmware build 1358'), findsOneWidget);
    expect(harness.client.prepares, 0, reason: 'prepared by the check');
    expect(harness.client.confirms, 0, reason: 'confirmed by the check');
    expect(harness.acquirer.calls, 0, reason: 'downloaded by the check');
    expect(harness.uploader.transfers, 0, reason: 'installed by the check');
    expect(
      find.byKey(managedFirmwarePrepareKey),
      findsNothing,
      reason: 'prepared without a selected candidate',
    );

    await _selectPublished(tester);
    expect(find.byKey(managedFirmwarePrepareKey), findsOneWidget);
    expect(harness.client.prepares, 0, reason: 'prepared on selection alone');

    await _prepare(tester);
    expect(harness.client.prepares, 1);
    expect(harness.acquirer.calls, 1);
    expect(harness.client.confirms, 0, reason: 'confirmed by the prepare');
    expect(harness.uploader.transfers, 0, reason: 'installed by the prepare');
    expect(find.text('Build 1300 → 1358'), findsOneWidget);
    expect(find.text('DE1Pro'), findsOneWidget);
    expect(
      find.text('Warnings: Decaid could not verify compatibility.'),
      findsOneWidget,
    );
    expect(find.textContaining('valid until'), findsOneWidget);

    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pumpAndSettle();

    expect(harness.client.confirms, 1);
    final preview = harness.client.lastPreview!;
    final confirmation = harness.client.confirmations.single;
    expect(confirmation.operationId, preview.operationId);
    expect(confirmation.candidate.matches(preview.candidate), isTrue);
    expect(confirmation.warningCodes, preview.warningCodes);
    expect(confirmation.userConfirmed, isTrue);
    expect(harness.uploader.transfers, 1);
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('reconnect to check the running build'),
      findsOneWidget,
    );
    expect(find.textContaining('valid until'), findsNothing);
    expect(find.byKey(managedFirmwareAcknowledgeKey), findsNothing);
    expect(
      find.textContaining('Active'),
      findsNothing,
      reason: 'reported as active without readback',
    );
    expect(find.byKey(managedFirmwareConfirmKey), findsNothing);
  });

  testWidgets('shows the compatibility warning and requires acknowledgement', (
    tester,
  ) async {
    final harness = _harness(
      warningCode: bengleMs24BootloaderUnverifiedWarning,
    );
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);

    expect(
      find.text(
        'Warnings: Decaid could not verify all compatibility requirements for '
        'this update. If you are unsure, contact Decent support before continuing.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(managedFirmwareAcknowledgeKey), findsOneWidget);
    final install = tester.widget<ShadButton>(
      find.byKey(managedFirmwareConfirmKey),
    );
    expect(
      install.onPressed,
      isNull,
      reason: 'installable before the warnings were acknowledged',
    );
    await tester.tap(
      find.byKey(managedFirmwareConfirmKey),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(harness.client.confirms, 0);
    expect(harness.uploader.transfers, 0);

    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pumpAndSettle();
    expect(harness.client.confirms, 1);
    expect(harness.client.confirmations.single.warningCodes, [
      bengleMs24BootloaderUnverifiedWarning,
    ]);
  });

  testWidgets('abandons only this preview when the machine changes', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.session.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await tester.tap(find.byKey(managedFirmwarePrepareKey));
    await tester.pump();
    expect(harness.session.reads, 1, reason: 'the prepare did not start');

    harness.client.bound = const FirmwareManagedInstallTarget(
      family: FirmwareReleaseFamily.de1,
      model: 'DE1Pro',
      sessionId: _otherSessionId,
    );
    harness.session.gate!.complete();
    await tester.pump();
    await tester.pump();

    expect(harness.client.confirms, 0, reason: 'retargeted the new session');
    expect(harness.uploader.transfers, 0);
    expect(harness.client.abandoned, [harness.client.lastPreview!.operationId]);
    expect(find.byKey(managedFirmwareConfirmKey), findsNothing);
    expect(
      find.text(
        'The machine changed. Nothing was prepared or installed on it.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('abandons a preview that completes after the dialog closed', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.session.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await tester.tap(find.byKey(managedFirmwarePrepareKey));
    await tester.pump();
    expect(harness.session.reads, 1, reason: 'the prepare did not start');

    await tester.tap(find.byKey(managedFirmwareCloseKey));
    await tester.pump();
    expect(harness.client.abandoned, isEmpty, reason: 'no preview existed yet');

    harness.session.gate!.complete();
    await tester.pump();
    await tester.pump();

    expect(harness.client.confirms, 0);
    expect(harness.uploader.transfers, 0);
    expect(harness.client.abandoned, [harness.client.lastPreview!.operationId]);
  });

  testWidgets('abandons nothing when the dialog closes without a preview', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await tester.tap(find.byKey(managedFirmwareCloseKey));
    await tester.pump();

    expect(harness.client.abandoned, isEmpty);
    expect(harness.client.prepares, 0);
    expect(harness.acquirer.calls, 0);
  });

  testWidgets('abandons this unconfirmed preview when the dialog closes', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await tester.tap(find.byKey(managedFirmwareCloseKey));
    await tester.pumpAndSettle();

    expect(harness.client.confirms, 0);
    expect(harness.client.abandoned, [harness.client.lastPreview!.operationId]);
  });

  testWidgets(
    'does not prepare after the machine changed following the check',
    (tester) async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = TestDe1();
      addTearDown(machine.dispose);
      await _pumpView(
        tester,
        machine: machine,
        binding: FirmwareManagedInstallBinding(
          machine: machine,
          client: harness.client,
        ),
      );

      await _openDialog(tester);
      await _check(tester);
      await _selectPublished(tester);

      harness.client.bound = const FirmwareManagedInstallTarget(
        family: FirmwareReleaseFamily.de1,
        model: 'DE1Pro',
        sessionId: _otherSessionId,
      );
      await tester.tap(find.byKey(managedFirmwarePrepareKey));
      await tester.pumpAndSettle();

      expect(
        harness.client.prepares,
        0,
        reason: 'prepared for another session',
      );
      expect(
        harness.acquirer.calls,
        0,
        reason: 'downloaded for another session',
      );
      expect(find.byKey(managedFirmwarePrepareKey), findsNothing);
      expect(
        find.text(
          'The machine changed. Nothing was prepared or installed on it.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'does not install after the machine changed following the preview',
    (tester) async {
      final harness = _harness();
      addTearDown(harness.close);
      final machine = TestDe1();
      addTearDown(machine.dispose);
      await _pumpView(
        tester,
        machine: machine,
        binding: FirmwareManagedInstallBinding(
          machine: machine,
          client: harness.client,
        ),
      );

      await _openDialog(tester);
      await _check(tester);
      await _selectPublished(tester);
      await _prepare(tester);
      await _acknowledge(tester);

      harness.client.bound = const FirmwareManagedInstallTarget(
        family: FirmwareReleaseFamily.de1,
        model: 'DE1Pro',
        sessionId: _otherSessionId,
      );
      await tester.tap(find.byKey(managedFirmwareConfirmKey));
      await tester.pumpAndSettle();

      expect(
        harness.client.confirms,
        0,
        reason: 'confirmed for another session',
      );
      expect(
        harness.uploader.transfers,
        0,
        reason: 'transferred to another session',
      );
      expect(harness.client.abandoned, [
        harness.client.lastPreview!.operationId,
      ]);
      expect(find.byKey(managedFirmwareConfirmKey), findsNothing);
      expect(
        find.text(
          'The machine changed. Nothing was prepared or installed on it.',
        ),
        findsOneWidget,
      );
    },
  );
}

void registerManagedInstallOutcomeTests() {
  testWidgets('reports a same-build reinstall as staged without running', (
    tester,
  ) async {
    final harness = _harness(installedBuild: 1358);
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    expect(find.text('Build 1358 → 1358'), findsOneWidget);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pumpAndSettle();

    expect(harness.uploader.transfers, 1);
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
    expect(find.textContaining('not running yet'), findsNothing);
    expect(find.textContaining('Active'), findsNothing);
  });

  testWidgets('names a same-build reinstall warning in words', (tester) async {
    final harness = _harness(installedBuild: 1358);
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);

    expect(
      harness.client.lastPreview!.warningCodes,
      contains(FirmwareManagedWarningCode.reinstallSameBuild),
    );
    expect(
      find.textContaining(
        'This release is the build the machine already runs.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('reinstall_same_build'), findsNothing);
  });

  testWidgets('names an older-build warning in words', (tester) async {
    final harness = _harness(installedBuild: 1400);
    addTearDown(harness.close);
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);

    expect(
      harness.client.lastPreview!.warningCodes,
      contains(FirmwareManagedWarningCode.downswitchLowerBuild),
    );
    expect(
      find.textContaining(
        'This release is older than the build the machine runs.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('downswitch_lower_build'), findsNothing);
  });

  for (final throwOnConfirm in [false, true]) {
    testWidgets(
      'warns about erased or partial firmware when ${throwOnConfirm ? 'confirm throws' : 'transfer is indeterminate'}',
      (tester) async {
        final harness = _harness();
        addTearDown(harness.close);
        final machine = TestDe1();
        addTearDown(machine.dispose);
        await _pumpView(
          tester,
          machine: machine,
          binding: FirmwareManagedInstallBinding(
            machine: machine,
            client: harness.client,
          ),
        );

        await _openDialog(tester);
        await _check(tester);
        await _selectPublished(tester);
        await _prepare(tester);
        await _acknowledge(tester);
        harness.client.throwOnConfirm = throwOnConfirm;
        harness.uploader.indeterminate = !throwOnConfirm;
        await tester.tap(find.byKey(managedFirmwareConfirmKey));
        await tester.pumpAndSettle();

        expect(harness.client.confirms, 1);
        expect(harness.uploader.erases, throwOnConfirm ? 0 : 1);
        expect(find.textContaining('outcome is unknown'), findsOneWidget);
        expect(
          find.textContaining(
            'Firmware may have been erased or only partially written.',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Do not retry until you check'),
          findsOneWidget,
        );
        expect(find.textContaining('Nothing was written'), findsNothing);
        expect(find.textContaining('Firmware staged'), findsNothing);
      },
    );
  }

  testWidgets('does not abandon an admitted install when the dialog closes', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.uploader.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pump();
    expect(harness.uploader.transfers, 1, reason: 'the install did not start');

    await tester.tap(find.byKey(managedFirmwareCloseKey));
    await tester.pumpAndSettle();
    expect(
      harness.client.abandoned,
      isEmpty,
      reason: 'abandoned an admitted install',
    );

    harness.uploader.gate!.complete();
    await tester.pump();
    await tester.pump();
    expect(harness.uploader.transfers, 1);
    expect(harness.uploader.erases, 1);
    expect(harness.client.abandoned, isEmpty);
  });

  testWidgets('reports real upload progress before the staged outcome', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.uploader.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pump();

    expect(find.byKey(firmwareUploadProgressKey), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
    expect(_estimateLabel(tester), 'Waiting for the upload to start…');
    final report = harness.client.confirmProgress;
    expect(report, isNotNull, reason: 'the dialog asked for no progress');

    report!(double.nan);
    await tester.pump();
    expect(
      find.text('0%'),
      findsOneWidget,
      reason: 'an invalid fraction changed the progress bar',
    );

    report(-0.4);
    await tester.pump();
    expect(
      find.text('0%'),
      findsOneWidget,
      reason: 'a negative fraction changed the progress bar',
    );

    report(0.4);
    await tester.pump();
    expect(find.text('40%'), findsOneWidget);
    expect(
      _estimateLabel(tester),
      'Estimating…',
      reason: 'estimated a remaining time before any transfer time passed',
    );
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsNothing,
      reason: 'claimed a staged install before the outcome',
    );

    report(0.6);
    await tester.pump();
    expect(find.text('60%'), findsOneWidget);
    expect(
      _estimateLabel(tester),
      isNot('Waiting for the upload to start…'),
      reason: 'a reported fraction did not start the upload',
    );
    expect(
      _estimateLabel(tester),
      isNot('Upload sent. Waiting for the machine to verify it.'),
      reason: 'a partial fraction claimed a completed upload',
    );

    report(1);
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    expect(
      _estimateLabel(tester),
      'Upload sent. Waiting for the machine to verify it.',
    );
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsNothing,
      reason: 'claimed a staged install on a completed upload',
    );
    expect(find.textContaining('Active'), findsNothing);

    report(0.6);
    await tester.pump();
    expect(
      find.text('100%'),
      findsOneWidget,
      reason: 'a late fraction moved the progress bar backwards',
    );

    harness.uploader.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
  });

  testWidgets('keeps upload progress on the tablet screen before the outcome', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.uploader.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      tabletViewport: true,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pump();

    _expectUploadProgressOnScreen(tester, 'waiting');
    expect(_estimateLabel(tester), 'Waiting for the upload to start…');
    final report = harness.client.confirmProgress;
    expect(report, isNotNull, reason: 'the dialog asked for no progress');

    report!(0.4);
    await tester.pump();
    const estimateThreshold = Duration(milliseconds: 1100);
    // real-time-test: the dialog estimates from a real Stopwatch
    await tester.runAsync(() => Future<void>.delayed(estimateThreshold));
    report(0.6);
    await tester.pump();
    expect(find.text('60%'), findsOneWidget);
    expect(
      _estimateLabel(tester),
      endsWith('remaining'),
      reason: 'measured transfer time did not produce a numeric estimate',
    );
    _expectUploadProgressOnScreen(tester, 'measured estimate');

    report(1);
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    expect(
      _estimateLabel(tester),
      'Upload sent. Waiting for the machine to verify it.',
    );
    _expectUploadProgressOnScreen(tester, 'verification');
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsNothing,
      reason: 'reported the terminal outcome before the transfer finished',
    );

    harness.uploader.gate!.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);
  });

  testWidgets('ignores progress reported after the dialog closed', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.uploader.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pump();
    final report = harness.client.confirmProgress!;
    report(0.5);
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);

    await tester.tap(find.byKey(managedFirmwareCloseKey));
    await tester.pumpAndSettle();

    report(0.9);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);

    harness.uploader.gate!.complete();
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      harness.client.abandoned,
      isEmpty,
      reason: 'abandoned an admitted install',
    );
  });
  testWidgets('ignores progress reported after the outcome settled', (
    tester,
  ) async {
    final harness = _harness();
    addTearDown(harness.close);
    harness.uploader.gate = Completer<void>();
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await _pumpView(
      tester,
      machine: machine,
      binding: FirmwareManagedInstallBinding(
        machine: machine,
        client: harness.client,
      ),
    );

    await _openDialog(tester);
    await _check(tester);
    await _selectPublished(tester);
    await _prepare(tester);
    await _acknowledge(tester);
    await tester.tap(find.byKey(managedFirmwareConfirmKey));
    await tester.pump();
    final progress = tester
        .widget<FirmwareUploadProgressView>(
          find.byType(FirmwareUploadProgressView),
        )
        .progress;
    final report = harness.client.confirmProgress!;
    report(0.4);
    await tester.pump();
    final inFlight = progress.value;
    expect(inFlight.fraction, 0.4);

    harness.uploader.gate!.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);

    report(0.9);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);
    expect(
      progress.value,
      same(inFlight),
      reason: 'the settled upload view received a late progress value',
    );
    expect(progress.value.fraction, 0.4);
    expect(
      find.text('Firmware staged. Restart the machine to finish.'),
      findsOneWidget,
    );
    expect(find.textContaining('Active'), findsNothing);
  });
}

String _estimateLabel(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(firmwareUploadEstimateKey)).data!;

void _expectUploadProgressOnScreen(WidgetTester tester, String phase) {
  final screen = MediaQuery.sizeOf(
    tester.element(find.byKey(firmwareUploadPercentKey)),
  );
  final screenRect = Offset.zero & screen;
  final scrollerRect = tester.getRect(
    find
        .ancestor(
          of: find.byKey(firmwareUploadProgressKey),
          matching: find.byType(SingleChildScrollView),
        )
        .first,
  );
  final bar = tester.getRect(find.byKey(firmwareUploadProgressKey));
  final percent = tester.getRect(find.byKey(firmwareUploadPercentKey));
  final estimate = tester.getRect(find.byKey(firmwareUploadEstimateKey));
  debugPrint(
    '$phase: bar=$bar percent=$percent estimate=$estimate '
    'scroller=$scrollerRect screen=$screenRect',
  );
  _expectInside(bar, screenRect, '$phase bar');
  _expectInside(percent, screenRect, '$phase percent label');
  _expectInside(estimate, screenRect, '$phase estimate label');
  _expectInside(bar, scrollerRect, '$phase bar in the scroller');
  _expectInside(percent, scrollerRect, '$phase percent label in the scroller');
  _expectInside(
    estimate,
    scrollerRect,
    '$phase estimate label in the scroller',
  );
}

void _expectInside(Rect rect, Rect bounds, String what) {
  expect(
    rect.left,
    greaterThanOrEqualTo(bounds.left),
    reason: '$what left edge ${rect.left} is outside $bounds',
  );
  expect(
    rect.top,
    greaterThanOrEqualTo(bounds.top),
    reason: '$what top edge ${rect.top} is outside $bounds',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(bounds.right),
    reason: '$what right edge ${rect.right} is outside $bounds',
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(bounds.bottom),
    reason: '$what bottom edge ${rect.bottom} is outside $bounds',
  );
}
