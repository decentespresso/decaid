import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/app.dart' show buildOnboardingSteps;
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/onboarding_feature/steps/permissions_step.dart';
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

class _Account extends Fake implements DecentAccountService {
  @override
  Future<bool> hasLinkedAccount() async => true;
}

class _Consent extends Fake implements AccountConsentStore {}

class _Profiles extends Fake implements ProfileStorageService {}

class _Beans extends Fake implements BeanStorageService {}

class _Grinders extends Fake implements GrinderStorageService {}

class _Persistence extends Fake implements PersistenceController {}

OnboardingStep _text(String id) => OnboardingStep(
  id: id,
  shouldShow: () async => true,
  builder: (_) => const SizedBox.shrink(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('production descriptor dependencies', () {
    late MockSettingsService service;
    late SettingsController settings;
    late AppStartupCoordinator coordinator;
    late ScanStateGuardian guardian;
    late MockBleDiscoveryService ble;
    late MockConnectionManager connectionManager;
    late DeviceController deviceController;
    late List<OnboardingStep> steps;

    setUp(() async {
      service = MockSettingsService();
      await service.setOnboardingCompleted(false);
      settings = SettingsController(service);
      await settings.loadSettings();
      coordinator = AppStartupCoordinator(
        initializeDevices: () async {},
        initializeWebUI: () async {},
        isAndroid: false,
      );
      ble = MockBleDiscoveryService();
      guardian = ScanStateGuardian(bleService: ble);
      deviceController = DeviceController([]);
      final scanner = MockDeviceScanner();
      addTearDown(scanner.dispose);
      connectionManager = MockConnectionManager(
        deviceScanner: scanner,
        de1Controller: MockDe1Controller(controller: DeviceController([])),
        scaleController: MockScaleController(),
        settingsController: settings,
      );
      steps = buildOnboardingSteps(
        settingsController: settings,
        startupCoordinator: coordinator,
        connectionManager: connectionManager,
        deviceController: deviceController,
        scanStateGuardian: guardian,
        profileStorageService: _Profiles(),
        beanStorageService: _Beans(),
        grinderStorageService: _Grinders(),
        persistenceController: _Persistence(),
        decentAccountService: _Account(),
        accountConsentStore: _Consent(),
      );
    });

    tearDown(() {
      connectionManager.dispose();
      deviceController.dispose();
      guardian.dispose();
      ble.dispose();
      coordinator.dispose();
    });

    test('startup declares permissions as a prerequisite', () {
      final byId = {for (final step in steps) step.id: step};

      expect(byId['initialization']!.prerequisites, contains('permissions'));
      expect(() => validateOnboardingFlow(steps), returnsNormally);
    });

    test('registering startup before permissions is rejected', () {
      final byId = {for (final step in steps) step.id: step};
      final reordered = <OnboardingStep>[
        byId['androidWarning']!,
        byId['welcome']!,
        byId['login']!,
        byId['shot-upload']!,
        byId['initialization']!,
        byId['permissions']!,
        byId['import']!,
        byId['scan']!,
      ];

      expect(
        () => validateOnboardingFlow(reordered),
        throwsA(
          isA<InvalidOnboardingFlowException>().having(
            (error) => error.reason,
            'reason',
            OnboardingFlowError.prerequisiteOrder,
          ),
        ),
      );
    });

    test('import keeps its once policy and optional stages are explicit', () {
      final byId = {for (final step in steps) step.id: step};

      expect(
        byId['import']!.completion,
        OnboardingStepCompletion.once,
        reason: 'a recorded import must not be redone after a restart',
      );
      expect(byId['import']!.isRequired, isFalse);
      expect(byId['scan']!.isRequired, isFalse);
      expect(byId['scan']!.completion, OnboardingStepCompletion.always);
      expect(byId['permissions']!.isRequired, isTrue);
      expect(byId['initialization']!.isRequired, isTrue);
    });
  });

  testWidgets('a delayed permission request holds the visit, then is not '
      're-entered by back navigation', (tester) async {
    final entered = <String>[];
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          builder: (_) => const Text('welcome step'),
        ),
        createPermissionsStep().copyWith(
          shouldShow: () async => true,
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
        ),
        _text('initialization'),
        _text('sentinel'),
      ],
      progressStore: null,
      onStepEntered: (step) => entered.add(step.id),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(ShadApp(home: SizedBox.shrink()));
    await controller.advance();
    await controller.whenIdle;
    expect(controller.currentStepId, 'permissions');

    await tester.pumpWidget(
      ShadApp(
        home: Builder(
          builder: (_) => controller.currentStep.builder(controller),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      controller.isActionPending,
      isTrue,
      reason: 'the permission conversation owns the visit while it runs',
    );
    expect(controller.canGoBack, isFalse);

    await controller.back();
    await controller.whenIdle;
    await tester.pump();

    expect(
      controller.currentStepId,
      'permissions',
      reason: 'back cannot supersede an unfinished permission request',
    );

    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.pump();

    expect(controller.currentStepId, 'initialization');
    expect(entered.where((id) => id == 'permissions'), hasLength(1));
    expect(controller.isActionPending, isFalse);

    await controller.back();
    await controller.whenIdle;
    expect(controller.currentStepId, 'welcome');

    await controller.advance();
    await controller.whenIdle;

    expect(
      controller.currentStepId,
      'initialization',
      reason: 'going back and forward must not re-request permissions',
    );
    expect(entered.where((id) => id == 'permissions'), hasLength(1));
  });

  test(
    'a side-effect visit that never resolved is entered again, not skipped',
    () async {
      var work = 0;
      final controller = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'welcome',
            shouldShow: () async => true,
            builder: (_) => const SizedBox.shrink(),
          ),
          OnboardingStep(
            id: 'permissions',
            shouldShow: () async => true,
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            builder: (controller) {
              work++;
              return const SizedBox.shrink();
            },
          ),
          OnboardingStep(
            id: 'initialization',
            shouldShow: () async => true,
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            prerequisites: const {'permissions'},
            builder: (_) => const SizedBox.shrink(),
          ),
          OnboardingStep(
            id: 'sentinel',
            shouldShow: () async => true,
            builder: (_) => const SizedBox.shrink(),
          ),
        ],
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      await controller.advance();
      await controller.whenIdle;
      expect(controller.currentStepId, 'permissions');
      expect(work, 0);
      controller.currentStep.builder(controller);
      expect(work, 1);

      expect(controller.canGoBack, isTrue);
      await controller.back();
      await controller.whenIdle;
      expect(controller.currentStepId, 'welcome');

      await controller.advance();
      await controller.whenIdle;

      expect(
        controller.currentStepId,
        'permissions',
        reason: 'an unfinished side-effect stage must be offered again',
      );
      controller.currentStep.builder(controller);
      expect(work, 2);
    },
  );

  test('an in-flight step action refuses a competing transition', () async {
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          builder: (_) => const SizedBox.shrink(),
        ),
        OnboardingStep(
          id: 'import',
          shouldShow: () async => true,
          navigation: OnboardingStepNavigation.sideEffectOnly,
          isRequired: false,
          builder: (_) => const SizedBox.shrink(),
        ),
        OnboardingStep(
          id: 'sentinel',
          shouldShow: () async => true,
          builder: (_) => const SizedBox.shrink(),
        ),
      ],
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.advance();
    await controller.whenIdle;
    expect(controller.currentStepId, 'import');

    final session = controller.currentVisit;
    expect(controller.beginStepAction(session), isTrue);

    expect(
      await controller.back(),
      OnboardingTransition.rejected,
      reason: 'system back cannot supersede the in-flight import writes',
    );
    expect(controller.currentStepId, 'import');

    expect(
      await controller.skipCurrent(visit: session),
      OnboardingTransition.accepted,
      reason: 'the owning visit may still resolve its own stage',
    );
    expect(controller.skippedStepIds, contains('import'));
    expect(controller.currentStepId, 'sentinel');
  });

  test('a skip side effect runs only when the skip is durable', () async {
    var accepted = 0;
    var failWrites = false;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'scan',
          shouldShow: () async => true,
          navigation: OnboardingStepNavigation.sideEffectOnly,
          isRequired: false,
          builder: (_) => const SizedBox.shrink(),
        ),
      ],
      progressStore: _FailingStore(() => failWrites),
      onCompleteHandler: () async {},
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    failWrites = true;
    expect(
      await controller.skipCurrent(onAccepted: () => accepted++),
      OnboardingTransition.rejected,
    );
    expect(accepted, 0, reason: 'a rejected skip applies no side effect');
    expect(controller.isCompleted, isFalse);

    failWrites = false;
    expect(
      await controller.skipCurrent(onAccepted: () => accepted++),
      OnboardingTransition.completed,
    );
    expect(accepted, 1);
    expect(controller.skippedStepIds, contains('scan'));
    expect(controller.completedStepIds, isNot(contains('scan')));
  });

  test('a stale visit cannot apply a skip side effect', () async {
    var accepted = 0;
    final controller = OnboardingController(
      steps: [
        OnboardingStep(
          id: 'welcome',
          shouldShow: () async => true,
          builder: (_) => const SizedBox.shrink(),
        ),
        OnboardingStep(
          id: 'scan',
          shouldShow: () async => true,
          navigation: OnboardingStepNavigation.sideEffectOnly,
          isRequired: false,
          builder: (_) => const SizedBox.shrink(),
        ),
      ],
      onCompleteHandler: () async {},
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    final stale = controller.currentVisit;
    await controller.advance();
    await controller.whenIdle;
    expect(controller.currentStepId, 'scan');

    expect(
      await controller.skipCurrent(visit: stale, onAccepted: () => accepted++),
      OnboardingTransition.rejected,
    );
    expect(accepted, 0);
    expect(controller.currentStepId, 'scan');
  });
}

class _FailingStore implements OnboardingProgressStore {
  _FailingStore(this.fails);

  final bool Function() fails;

  @override
  Future<OnboardingProgressRecord?> load() async => null;

  @override
  Future<void> save(OnboardingProgressRecord record) async {
    if (fails()) throw StateError('simulated progress write failure');
  }

  @override
  Future<void> clear() async {}
}
