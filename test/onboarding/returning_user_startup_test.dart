import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/app.dart' show buildOnboardingSteps;
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/onboarding_feature/steps/initialization_step.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/app_startup_coordinator.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/mock_connection_manager.dart';
import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/mock_device_scanner.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';
import 'onboarding_progress_store_support.dart';

class _Account extends Fake implements DecentAccountService {
  bool linked = true;

  @override
  Future<bool> hasLinkedAccount() async => linked;
}

class _Consent extends Fake implements AccountConsentStore {}

class _Profiles extends Fake implements ProfileStorageService {}

class _Beans extends Fake implements BeanStorageService {}

class _Grinders extends Fake implements GrinderStorageService {}

class _Persistence extends Fake implements PersistenceController {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockSettingsService service;
  late SettingsController settings;
  MockConnectionManager? connectionManager;
  late ScanStateGuardian guardian;
  late MockBleDiscoveryService ble;
  late AppStartupCoordinator coordinator;
  late int deviceInitializations;

  setUp(() async {
    service = MockSettingsService();
    await service.setOnboardingCompleted(true);
    await service.setAccountStepSeen(true);
    await service.setAndroidWarningDismissed(true);
    await service.setShotUploadStepSeen(true);
    settings = SettingsController(service);
    await settings.loadSettings();
    deviceInitializations = 0;
    coordinator = AppStartupCoordinator(
      initializeDevices: () async => deviceInitializations++,
      initializeWebUI: () async {},
      isAndroid: false,
    );
    ble = MockBleDiscoveryService();
    guardian = ScanStateGuardian(bleService: ble);
  });

  tearDown(() {
    if (connectionManager case final manager?) manager.dispose();
    guardian.dispose();
    ble.dispose();
    coordinator.dispose();
  });

  List<OnboardingStep> productionFlow({_Account? account}) {
    final deviceController = DeviceController([]);
    addTearDown(deviceController.dispose);
    final de1 = MockDe1Controller(controller: DeviceController([]));
    final scale = MockScaleController();
    final scanner = MockDeviceScanner();
    addTearDown(scanner.dispose);
    connectionManager = MockConnectionManager(
      deviceScanner: scanner,
      de1Controller: de1,
      scaleController: scale,
      settingsController: settings,
    );
    return buildOnboardingSteps(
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
      accountConsentStore: account == null ? null : _Consent(),
    );
  }

  test('the descriptor list owns order, policy and conditional visibility', () {
    final steps = productionFlow(account: _Account());
    final ids = steps.map((step) => step.id).toList();

    expect(ids, [
      'welcome',
      'login',
      'shot-upload',
      'permissions',
      'initialization',
      'import',
      'scan',
    ]);
    expect(ids, isNot(contains('androidWarning')));
    expect(() => validateOnboardingFlow(steps), returnsNormally);

    final byId = {for (final step in steps) step.id: step};
    expect(
      byId['initialization']!.grants,
      contains(OnboardingReadiness.appStartup),
    );
    for (final id in ['import', 'scan']) {
      expect(
        byId[id]!.readiness,
        contains(OnboardingReadiness.appStartup),
        reason: '$id needs the startup boundary in its typed contract',
      );
      expect(
        byId[id]!.navigation,
        OnboardingStepNavigation.sideEffectOnly,
        reason: '$id must not be re-entered by back navigation',
      );
      expect(byId[id]!.prerequisites, contains('initialization'));
      expect(
        byId[id]!.isRequired,
        isFalse,
        reason: '$id offers a skip that is not completing the stage',
      );
    }
    expect(
      byId['import']!.completion,
      OnboardingStepCompletion.once,
      reason: 'a recorded import must not be redone after a restart',
    );
    expect(
      byId['scan']!.completion,
      OnboardingStepCompletion.always,
      reason: 'device setup is offered again until the flow completes',
    );
    expect(byId['initialization']!.prerequisites, contains('permissions'));
    for (final id in ['welcome', 'shot-upload']) {
      expect(byId[id]!.navigation, OnboardingStepNavigation.revisitSafe);
      expect(byId[id]!.completion, OnboardingStepCompletion.once);
    }
    expect(byId['login']!.navigation, OnboardingStepNavigation.revisitSafe);
    expect(
      byId['login']!.completion,
      OnboardingStepCompletion.always,
      reason: 'the account step reopens while its run is still presenting',
    );
    expect(
      steps.map((step) => step.stage).toList(),
      orderedEquals(List<int>.generate(steps.length, (index) => index)),
    );
  });

  test(
    'a migrated completed installation resumes the device stage, not first-run',
    () async {
      final progressStore = InMemoryOnboardingProgressStore();
      await progressStore.save(
        const OnboardingProgressRecord(
          currentStepId: 'scan',
          completedStepIds: [
            'welcome',
            'login',
            'shot-upload',
            'permissions',
            'initialization',
            'import',
            'scan',
          ],
          flowCompleted: true,
        ),
      );
      final steps = productionFlow(account: _Account());
      final controller = createStartupOnboardingController(
        startupCoordinator: coordinator,
        progressStore: progressStore,
        onComplete: () async => settings.setOnboardingCompleted(true),
        steps: steps,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.whenIdle;

      expect(
        controller.currentStep.id,
        'initialization',
        reason: 'the readiness stage runs before the device stage',
      );
      expect(controller.activeStepIds, ['initialization', 'scan']);
      expect(
        deviceInitializations,
        greaterThan(0),
        reason: 'required startup work still runs for a returning user',
      );
      expect(
        settings.onboardingCompleted,
        isTrue,
        reason: 'no first-run completion is undone by resuming',
      );
      expect(controller.isCompleted, isFalse);

      await coordinator.initializationFuture;
      controller.advance();
      await controller.whenIdle;

      expect(controller.currentStep.id, 'scan');
      expect(controller.isCompleted, isFalse);
    },
  );

  test('progress alone never authorises a first-run choice', () async {
    final progressStore = InMemoryOnboardingProgressStore();
    await progressStore.save(
      const OnboardingProgressRecord(
        currentStepId: 'welcome',
        viewedStepIds: ['welcome'],
      ),
    );
    final steps = productionFlow(account: _Account());
    final controller = createStartupOnboardingController(
      startupCoordinator: coordinator,
      progressStore: progressStore,
      steps: steps,
    );
    addTearDown(controller.dispose);

    await controller.initialize();
    await controller.whenIdle;

    expect(
      controller.currentStep.id,
      'initialization',
      reason: 'welcome is closed for a completed installation',
    );
    expect(controller.activeStepIds, isNot(contains('welcome')));
    expect(controller.statusOf('login'), OnboardingStepStatus.hidden);
  });

  group('legacy completed installation without any seen flags', () {
    setUp(() async {
      service = MockSettingsService();
      await service.setOnboardingCompleted(true);
      await service.setAccountStepSeen(false);
      await service.setShotUploadStepSeen(false);
      await service.setAndroidWarningDismissed(false);
      settings = SettingsController(service);
      await settings.loadSettings();
    });

    Future<OnboardingController> start({required bool linked}) async {
      final progressStore = InMemoryOnboardingProgressStore();
      final steps = productionFlow(account: _Account()..linked = linked);
      final controller = createStartupOnboardingController(
        startupCoordinator: coordinator,
        progressStore: progressStore,
        onComplete: () async => settings.setOnboardingCompleted(true),
        steps: steps,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.whenIdle;
      return controller;
    }

    test(
      'an unlinked account is not sent back through first-run login',
      () async {
        final controller = await start(linked: false);

        expect(controller.activeStepIds, ['initialization', 'scan']);
        expect(controller.statusOf('login'), OnboardingStepStatus.hidden);
        expect(controller.statusOf('shot-upload'), OnboardingStepStatus.hidden);
        expect(
          deviceInitializations,
          greaterThan(0),
          reason: 'required startup work still runs',
        );
        expect(settings.accountStepSeen, isFalse);
        expect(await service.accountStepSeen(), isFalse);
        expect(await service.shotUploadStepSeen(), isFalse);
        expect(
          settings.onboardingCompleted,
          isTrue,
          reason: 'the legacy completion is not rewritten',
        );
      },
    );

    test('a linked account also skips the first-run choices', () async {
      final controller = await start(linked: true);

      expect(controller.activeStepIds, ['initialization', 'scan']);
      expect(controller.statusOf('login'), OnboardingStepStatus.hidden);
      expect(await service.accountStepSeen(), isFalse);
      expect(await service.shotUploadStepSeen(), isFalse);
    });

    test('replay re-arms the first-run choices', () async {
      await service.setOnboardingCompleted(false);
      settings = SettingsController(service);
      await settings.loadSettings();

      final controller = await start(linked: false);

      expect(controller.activeStepIds, contains('welcome'));
      expect(controller.activeStepIds, contains('login'));
      expect(controller.currentStep.id, 'welcome');
    });
  });

  test(
    'a recorded import is not reopened after the position moved on',
    () async {
      await service.setOnboardingCompleted(false);
      settings = SettingsController(service);
      await settings.loadSettings();
      final progressStore = InMemoryOnboardingProgressStore();
      await progressStore.save(
        const OnboardingProgressRecord(
          currentStepId: 'scan',
          completedStepIds: [
            'welcome',
            'login',
            'shot-upload',
            'permissions',
            'initialization',
          ],
          skippedStepIds: ['import'],
        ),
      );
      final steps = productionFlow(account: _Account());
      final controller = createStartupOnboardingController(
        startupCoordinator: coordinator,
        progressStore: progressStore,
        steps: steps,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.whenIdle;

      expect(controller.statusOf('import'), OnboardingStepStatus.skipped);
      expect(controller.currentStep.id, 'initialization');

      await coordinator.initializationFuture;
      controller.advance();
      await controller.whenIdle;

      expect(
        controller.currentStep.id,
        'scan',
        reason: 'the recorded import is done and must not be reoffered',
      );
    },
  );
}
