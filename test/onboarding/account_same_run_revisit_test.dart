import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/app.dart' show buildOnboardingSteps;
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/app_startup_coordinator.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_connection_manager.dart';
import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';
import 'onboarding_progress_store_support.dart';

class _Account extends Fake implements DecentAccountService {
  bool linked = false;
  bool reachable = true;

  @override
  bool get oauthEnabled => false;

  @override
  Future<bool> hasLinkedAccount() async => linked;

  @override
  Future<DecentLegacySignInAvailability> legacySignInAvailability() async =>
      DecentLegacySignInAvailability.available;

  @override
  Future<bool> isBackendReachable({
    Duration timeout = const Duration(seconds: 5),
  }) async => reachable;
}

class _CountingSettingsService extends MockSettingsService {
  int accountSeenWrites = 0;

  @override
  Future<void> setAccountStepSeen(bool value) async {
    accountSeenWrites++;
    await super.setAccountStepSeen(value);
  }
}

class _Consent extends Fake implements AccountConsentStore {}

class _Profiles extends Fake implements ProfileStorageService {}

class _Beans extends Fake implements BeanStorageService {}

class _Grinders extends Fake implements GrinderStorageService {}

class _Persistence extends Fake implements PersistenceController {}

class _Stub extends StatefulWidget {
  const _Stub({super.key, required this.label, required this.onMount});

  final String label;
  final VoidCallback onMount;

  @override
  State<_Stub> createState() => _StubState();
}

class _StubState extends State<_Stub> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => Center(child: Text(widget.label));
}

class _Run {
  _Run({
    required this.controller,
    required this.settings,
    required this.service,
    required this.account,
    required this.mounts,
    required this.entered,
  });

  final OnboardingController controller;
  final SettingsController settings;
  final _CountingSettingsService service;
  final _Account account;
  final Map<String, int> mounts;
  final List<String> entered;

  int mountsOf(String id) => mounts[id] ?? 0;

  int entriesOf(String id) => entered.where((entry) => entry == id).length;

  OnboardingStep stepOf(String id) =>
      controller.allSteps.firstWhere((step) => step.id == id);
}

class _World {
  _World._({
    required this.service,
    required this.settings,
    required this.coordinator,
    required this.guardian,
    required this.ble,
    required this.scanner,
    required this.deviceController,
    required this.connectionManager,
    required this.account,
  });

  static Future<_World> create({
    bool linked = false,
    bool reachable = true,
    bool onboardingCompleted = false,
    bool accountStepSeen = false,
    bool androidWarningDismissed = true,
  }) async {
    final service = _CountingSettingsService();
    await service.setOnboardingCompleted(onboardingCompleted);
    await service.setAccountStepSeen(accountStepSeen);
    await service.setAndroidWarningDismissed(androidWarningDismissed);
    await service.setShotUploadStepSeen(false);
    final settings = SettingsController(service);
    await settings.loadSettings();
    service.accountSeenWrites = 0;
    final coordinator = AppStartupCoordinator(
      initializeDevices: () async {},
      initializeWebUI: () async {},
      isAndroid: false,
    );
    final ble = MockBleDiscoveryService();
    final guardian = ScanStateGuardian(bleService: ble);
    final scanner = MockDeviceScanner();
    final deviceController = DeviceController([]);
    final connectionManager = MockConnectionManager(
      deviceScanner: scanner,
      de1Controller: MockDe1Controller(controller: DeviceController([])),
      scaleController: MockScaleController(),
      settingsController: settings,
    );
    return _World._(
      service: service,
      settings: settings,
      coordinator: coordinator,
      guardian: guardian,
      ble: ble,
      scanner: scanner,
      deviceController: deviceController,
      connectionManager: connectionManager,
      account: _Account()
        ..linked = linked
        ..reachable = reachable,
    );
  }

  final _CountingSettingsService service;
  final SettingsController settings;
  final AppStartupCoordinator coordinator;
  final ScanStateGuardian guardian;
  final MockBleDiscoveryService ble;
  final MockDeviceScanner scanner;
  final DeviceController deviceController;
  final MockConnectionManager connectionManager;
  final _Account account;

  void dispose() {
    connectionManager.dispose();
    deviceController.dispose();
    guardian.dispose();
    ble.dispose();
    scanner.dispose();
    coordinator.dispose();
  }

  List<OnboardingStep> steps({
    required SettingsController settings,
    required Map<String, int> mounts,
  }) {
    final assembled = buildOnboardingSteps(
      settingsController: settings,
      startupCoordinator: coordinator,
      connectionManager: connectionManager,
      deviceController: deviceController,
      scanStateGuardian: guardian,
      profileStorageService: _Profiles(),
      beanStorageService: _Beans(),
      grinderStorageService: _Grinders(),
      persistenceController: _Persistence(),
      decentAccountService: account,
      accountConsentStore: _Consent(),
    );
    return [
      for (final step in assembled)
        if (step.id == 'login')
          step
        else
          step.copyWith(
            builder: (_) => _Stub(
              key: ValueKey('stub-${step.id}'),
              label: 'step ${step.id}',
              onMount: () => mounts[step.id] = (mounts[step.id] ?? 0) + 1,
            ),
          ),
    ];
  }
}

Future<_Run> _start(
  WidgetTester? tester,
  _World world, {
  OnboardingProgressStore? progressStore,
  SettingsController? settings,
}) async {
  final target = settings ?? world.settings;
  final mounts = <String, int>{};
  final entered = <String>[];
  final controller = OnboardingController(
    steps: world.steps(settings: target, mounts: mounts),
    progressStore: progressStore,
    onStepEntered: (step) => entered.add(step.id),
  );
  addTearDown(controller.dispose);
  if (tester != null) {
    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(key: UniqueKey(), controller: controller),
      ),
    );
  }
  await controller.initialize();
  await controller.whenIdle;
  if (tester != null) await tester.pumpAndSettle();
  return _Run(
    controller: controller,
    settings: target,
    service: world.service,
    account: world.account,
    mounts: mounts,
    entered: entered,
  );
}

Future<void> _forward(
  WidgetTester tester,
  OnboardingController controller,
) async {
  await controller.advance();
  await tester.pumpAndSettle();
}

Future<void> _visibleBack(WidgetTester tester) async {
  await tester.tap(find.byKey(OnboardingView.backButtonKey));
  await tester.pumpAndSettle();
}

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<List<String>> _reachImport(
  WidgetTester tester,
  _Run run, {
  required String skipLabel,
}) async {
  await _forward(tester, run.controller);
  expect(run.controller.currentStepId, 'login');
  await tester.tap(find.text(skipLabel));
  await tester.pumpAndSettle();
  final traversed = <String>[];
  while (run.controller.currentStepId != 'import') {
    traversed.add(run.controller.currentStepId!);
    expect(traversed, hasLength(lessThan(4)));
    await _forward(tester, run.controller);
  }
  return traversed;
}

Map<String, int> _stagedCounts(_Run run) => {
  for (final id in ['permissions', 'initialization']) id: run.mountsOf(id),
};

void main() {
  testWidgets('a skipped unlinked login is revisited before the account step '
      'is closed', (tester) async {
    final world = await _World.create();
    addTearDown(world.dispose);
    final run = await _start(tester, world);
    final controller = run.controller;

    expect(controller.currentStepId, 'welcome');

    final traversed = await _reachImport(
      tester,
      run,
      skipLabel: 'Skip for now',
    );
    expect(traversed, contains('initialization'));
    expect(run.mountsOf('initialization'), 1);
    expect(run.mountsOf('import'), 1);
    expect(run.settings.accountStepSeen, isTrue);
    final staged = _stagedCounts(run);

    await _visibleBack(tester);

    expect(
      controller.currentStepId,
      'login',
      reason: 'back from import returns the account step shown in this run',
    );
    expect(find.text('Skip for now'), findsOneWidget);

    await _visibleBack(tester);

    expect(
      controller.currentStepId,
      'welcome',
      reason: 'the second back reaches the first-run screen',
    );

    await _forward(tester, controller);

    expect(
      controller.currentStepId,
      'login',
      reason: 'forward offers the account step again in the same run',
    );

    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();

    expect(
      controller.currentStepId,
      'import',
      reason: 'forward after a repeated skip lands on import',
    );
    expect(
      _stagedCounts(run),
      staged,
      reason: 'back and forward do not repeat a side-effect stage',
    );
    expect(run.entriesOf('login'), 3);
    expect(run.service.accountSeenWrites, 1);
    expect(run.settings.accountStepSeen, isTrue);
    expect(run.settings.shotUploadStepSeen, isFalse);
    expect(run.account.linked, isFalse);
    expect(controller.isCompleted, isFalse);
  });

  testWidgets('system back follows the same account revisit owner', (
    tester,
  ) async {
    final world = await _World.create(reachable: false);
    addTearDown(world.dispose);
    final run = await _start(tester, world);
    final controller = run.controller;

    final traversed = await _reachImport(
      tester,
      run,
      skipLabel: 'Continue offline',
    );
    expect(traversed, contains('initialization'));
    final staged = _stagedCounts(run);

    await _systemBack(tester);

    expect(controller.currentStepId, 'login');
    expect(find.text('Continue offline'), findsOneWidget);

    await _systemBack(tester);

    expect(
      controller.currentStepId,
      'welcome',
      reason: 'system back walks the same visited account step as visible back',
    );

    await _forward(tester, controller);

    expect(controller.currentStepId, 'login');
    await tester.tap(find.text('Continue offline'));
    await tester.pumpAndSettle();

    expect(controller.currentStepId, 'import');
    expect(_stagedCounts(run), staged);
    expect(run.entriesOf('login'), 3);
  });

  testWidgets('a later controller still remembers the skipped account step', (
    tester,
  ) async {
    final world = await _World.create();
    addTearDown(world.dispose);
    final store = InMemoryOnboardingProgressStore();
    final first = await _start(tester, world, progressStore: store);
    await _reachImport(tester, first, skipLabel: 'Skip for now');

    final coldSettings = SettingsController(world.service);
    await coldSettings.loadSettings();
    final cold = await _start(
      tester,
      world,
      progressStore: store,
      settings: coldSettings,
    );

    expect(
      cold.controller.activeStepIds,
      isNot(contains('login')),
      reason: 'a new run never reoffers a stored skip decision',
    );
    expect(cold.controller.statusOf('login'), OnboardingStepStatus.hidden);
    expect(cold.controller.currentStepId, isNot('login'));
    expect(cold.entriesOf('login'), 0);
    expect(
      await cold.stepOf('import').shouldShow(),
      isTrue,
      reason: 'the remaining flow still evaluates its own predicates',
    );

    await cold.settings.requestOnboardingReplay();
    expect(await cold.settings.consumeOnboardingReplayRequest(), isTrue);

    final replay = await _start(null, world, settings: coldSettings);

    expect(
      replay.controller.activeStepIds,
      contains('login'),
      reason: 'only the explicit replay reset re-arms the account step',
    );
    expect(replay.controller.currentStepId, 'welcome');
  });

  test('a persisted viewed login is not current-run evidence', () async {
    final world = await _World.create(accountStepSeen: true);
    addTearDown(world.dispose);
    final store = InMemoryOnboardingProgressStore();
    await store.save(
      const OnboardingProgressRecord(
        currentStepId: 'import',
        completedStepIds: ['welcome'],
        skippedStepIds: ['login'],
        viewedStepIds: ['welcome', 'login', 'permissions', 'initialization'],
      ),
    );

    final run = await _start(null, world, progressStore: store);

    expect(
      run.controller.activeStepIds,
      isNot(contains('login')),
      reason: 'persisted history describes an earlier run, not this one',
    );
    expect(run.controller.statusOf('login'), OnboardingStepStatus.hidden);
  });

  testWidgets('a linked account hides the reopened presentation', (
    tester,
  ) async {
    final world = await _World.create();
    addTearDown(world.dispose);
    final run = await _start(tester, world);
    await _reachImport(tester, run, skipLabel: 'Skip for now');

    world.account.linked = true;
    await _visibleBack(tester);

    expect(
      run.controller.currentStepId,
      'welcome',
      reason: 'a linked account closes the account step in this run too',
    );
    expect(run.controller.activeStepIds, isNot(contains('login')));
    expect(run.controller.statusOf('login'), OnboardingStepStatus.hidden);
  });

  testWidgets('completing onboarding hides the reopened presentation', (
    tester,
  ) async {
    final world = await _World.create();
    addTearDown(world.dispose);
    final run = await _start(tester, world);
    await _reachImport(tester, run, skipLabel: 'Skip for now');

    await run.settings.setOnboardingCompleted(true);

    expect(
      await run.stepOf('login').shouldShow(),
      isFalse,
      reason: 'the completion gate is evaluated on every read',
    );
    expect(await run.stepOf('import').shouldShow(), isFalse);

    final completed = await _start(tester, world);

    expect(completed.controller.activeStepIds, isNot(contains('login')));
    expect(completed.controller.statusOf('login'), OnboardingStepStatus.hidden);
    expect(completed.entriesOf('login'), 0);
  });
}
