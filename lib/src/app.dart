import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/main.dart';
import 'package:reaprime/src/controllers/account_tokens_controller.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/de1_state_manager.dart';
import 'package:reaprime/src/controllers/display_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/controllers/presence_navigator_observer.dart';
import 'package:reaprime/src/controllers/shot_sequencer.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/history_feature/history_feature.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:reaprime/src/onboarding_feature/startup_navigation_guard.dart';
import 'package:reaprime/src/onboarding_feature/steps/android_warning_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/import_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/initialization_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/permissions_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/scan_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/welcome_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/login_step.dart';
import 'package:reaprime/src/onboarding_feature/steps/shot_upload_step.dart';
import 'package:reaprime/src/onboarding_feature/widgets/startup_discovery_recovery.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/realtime_shot_feature/realtime_shot_feature.dart';
import 'package:reaprime/src/realtime_steam_feature/realtime_steam_feature.dart';
import 'package:reaprime/src/skin_feature/skin_switch_coordinator.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:reaprime/src/skin_feature/skin_camera_permission.dart';
import 'package:reaprime/src/theme/theme.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/services/installed_components.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart' hide Scale;
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/launcher/launcher_scan_page.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/notifications/account_migration_notifications.dart';
import 'package:reaprime/src/notifications/de1_firmware_notifications.dart';
import 'package:reaprime/src/notifications/machine_control_review_dialog.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/update_notifications.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/feedback_feature/translation_report_dialog.dart';
import 'package:reaprime/src/feedback_feature/translation_report_guard.dart';
import 'package:reaprime/src/feedback_feature/translation_report_overlay.dart';
import 'package:reaprime/src/services/feedback_service.dart';
import 'package:reaprime/src/util/rot13.dart';
import 'package:reaprime/src/debug_feature/scale_debug_view.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/services/macos_updater.dart';
import 'package:reaprime/src/services/update_check_service.dart';
import 'package:reaprime/src/services/webview_log_service.dart';
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/settings/data_management_page.dart';
import 'package:reaprime/src/settings/device_management_page.dart';
import 'package:reaprime/src/settings/advanced_page.dart';
import 'package:reaprime/src/settings/firmware_release_check_section.dart';
import 'package:reaprime/src/settings/plugin_surface_sheet.dart';
import 'package:reaprime/src/settings/plugins_settings_view.dart';
import 'package:reaprime/src/skin_selector/skin_selector_page.dart';

import 'debug_feature/debug_item_details_view.dart';
import 'debug_feature/firmware_managed_install.dart';
import 'services/firmware/firmware_release_manifest.dart';

import 'debug_feature/debug_item_list_view.dart';
import 'settings/feature_flags.dart';
import 'settings/gateway_mode.dart';
import 'settings/settings_controller.dart';
import 'settings/settings_view.dart';

import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/app_log_upload_service.dart';
import 'package:reaprime/src/services/app_startup_coordinator.dart';
import 'package:reaprime/src/services/listener_recovery_coordinator.dart';

Future<void> openStartupSkin({
  required WebUIService service,
  required WebUIStorage storage,
  required bool Function() isCurrent,
  required StartupNavigationGuard navigationGuard,
  required VoidCallback openSkin,
}) async {
  final log = Logger('MyApp');
  if (!isCurrent()) return;
  final lease = navigationGuard.lease();
  bool owned() => isCurrent() && navigationGuard.owns(lease);
  if (!service.isServing) {
    log.info('WebUI not serving, attempting to start...');
    final defaultSkin = storage.defaultSkin;
    if (defaultSkin == null) {
      log.warning('No default skin available — staying on launcher.');
      return;
    }
    try {
      await service.serveFolderAtPath(defaultSkin.path);
      log.info('WebUI service started successfully');
    } catch (error) {
      log.severe(
        'Failed to start WebUI service: $error — staying on launcher.',
      );
      return;
    }
  }
  if (!owned()) return;
  log.info('Navigating to SkinView');
  openSkin();
}

class NavigationService {
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  static BuildContext? get context => navigatorKey.currentContext;
  static String? get currentRoute => ModalRoute.of(context!)?.settings.name;
}

List<OnboardingStep> buildOnboardingSteps({
  required SettingsController settingsController,
  required AppStartupCoordinator startupCoordinator,
  ConnectionManager? connectionManager,
  DeviceController? deviceController,
  ScanStateGuardian? scanStateGuardian,
  ProfileStorageService? profileStorageService,
  BeanStorageService? beanStorageService,
  GrinderStorageService? grinderStorageService,
  PersistenceController? persistenceController,
  WorkflowController? workflowController,
  DecentAccountService? decentAccountService,
  AccountConsentStore? accountConsentStore,
  AppLogUploadService? appLogUploadService,
  bool directConnect = false,
  VoidCallback? onSkipDeviceSetup,
}) {
  OnboardingStep presentation(
    OnboardingStep step,
    int stage, {
    OnboardingStepCompletion completion = OnboardingStepCompletion.once,
  }) => step.copyWith(
    stage: stage,
    navigation: OnboardingStepNavigation.revisitSafe,
    completion: completion,
    isRequired: true,
  );

  OnboardingStep sideEffect(
    OnboardingStep step,
    int stage, {
    required OnboardingStepCompletion completion,
    bool isRequired = true,
  }) => step.copyWith(
    stage: stage,
    navigation: OnboardingStepNavigation.sideEffectOnly,
    completion: completion,
    isRequired: isRequired,
  );

  return [
    presentation(
      createAndroidWarningStep(settingsController: settingsController),
      0,
    ),
    presentation(
      OnboardingStep(
        id: 'welcome',
        shouldShow: () async => !settingsController.onboardingCompleted,
        builder: createWelcomeStep().builder,
      ),
      1,
    ),
    if (decentAccountService != null)
      presentation(
        createLoginStep(
          accountService: decentAccountService,
          settingsController: settingsController,
          appLogUploadService: appLogUploadService,
        ),
        2,
        completion: OnboardingStepCompletion.always,
      ),
    if (decentAccountService != null && accountConsentStore != null)
      presentation(
        createShotUploadStep(
          accountService: decentAccountService,
          settingsController: settingsController,
        ),
        3,
      ),
    sideEffect(
      createPermissionsStep(),
      4,
      completion: OnboardingStepCompletion.always,
    ),
    sideEffect(
      createInitializationStep(startupCoordinator: startupCoordinator).copyWith(
        grants: const {OnboardingReadiness.appStartup},
        prerequisites: const {'permissions'},
      ),
      5,
      completion: OnboardingStepCompletion.always,
    ),
    if (profileStorageService != null &&
        beanStorageService != null &&
        grinderStorageService != null &&
        persistenceController != null)
      sideEffect(
        OnboardingStep(
          id: 'import',
          shouldShow: () async => !settingsController.onboardingCompleted,
          builder: createImportStep(
            profileStorageService: profileStorageService,
            beanStorageService: beanStorageService,
            grinderStorageService: grinderStorageService,
            settingsController: settingsController,
            persistenceController: persistenceController,
            workflowController: workflowController,
          ).builder,
        ).copyWith(
          readiness: const {OnboardingReadiness.appStartup},
          prerequisites: const {'initialization'},
        ),
        6,
        completion: OnboardingStepCompletion.once,
        isRequired: false,
      ),
    if (connectionManager != null &&
        deviceController != null &&
        scanStateGuardian != null)
      sideEffect(
        createScanStep(
          connectionManager: connectionManager,
          deviceController: deviceController,
          settingsController: settingsController,
          scanStateGuardian: scanStateGuardian,
          directConnect: directConnect,
          onSkipToDashboard: onSkipDeviceSetup,
        ).copyWith(
          readiness: const {OnboardingReadiness.appStartup},
          prerequisites: const {'initialization'},
        ),
        7,
        completion: OnboardingStepCompletion.always,
        isRequired: false,
      ),
  ];
}

class MyApp extends StatefulWidget {
  const MyApp({
    super.key,
    this.directConnect = false,
    required this.settingsController,
    required this.deviceController,
    required this.de1Controller,
    required this.scaleController,
    required this.workflowController,
    required this.persistenceController,
    required this.pluginLoaderService,
    required this.pluginSourceService,
    required this.webUIService,
    required this.webUIStorage,
    required this.webViewLogService,
    required this.presenceController,
    required this.displayController,
    required this.connectionManager,
    required this.scanStateGuardian,
    this.updateCheckService,
    this.firmwareReleaseCheck,
    this.firmwareInstallBinding,
    this.macosUpdater,
    this.beanStorage,
    this.grinderStorage,
    this.profileStorageService,
    this.decentAccountService,
    this.accountTokensController,
    this.appLogUploadService,
    this.batteryController,
    this.accountConsentStore,
    this.shotPublicationGrants,
    this.shotPublicationHost,
    required this.credentials,
    this.listenerRecoveryCoordinator,
    required this.startupCoordinator,
  });

  final bool directConnect;
  final SettingsController settingsController;
  final DeviceController deviceController;
  final De1Controller de1Controller;
  final ScaleController scaleController;
  final WorkflowController workflowController;
  final PersistenceController persistenceController;
  final PluginLoaderService pluginLoaderService;
  final PluginSourceService pluginSourceService;
  final WebUIService webUIService;
  final WebUIStorage webUIStorage;
  final WebViewLogService webViewLogService;
  final PresenceController presenceController;
  final DisplayController displayController;
  final ConnectionManager connectionManager;
  final ScanStateGuardian scanStateGuardian;
  final UpdateCheckService? updateCheckService;
  final FirmwareReleaseCheckRequest? firmwareReleaseCheck;
  final FirmwareManagedInstallBindingBuilder? firmwareInstallBinding;
  final MacOSUpdater? macosUpdater;
  final BeanStorageService? beanStorage;
  final GrinderStorageService? grinderStorage;
  final ProfileStorageService? profileStorageService;
  final DecentAccountService? decentAccountService;
  final AccountTokensController? accountTokensController;
  final AppLogUploadService? appLogUploadService;
  final BatteryController? batteryController;
  final AccountConsentStore? accountConsentStore;
  final ShotPublicationGrantStore? shotPublicationGrants;
  final SkinPublicationHostEndpoint? shotPublicationHost;
  final GithubCredentialProvider credentials;
  final ListenerRecoveryCoordinator? listenerRecoveryCoordinator;
  final AppStartupCoordinator startupCoordinator;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  static final Logger _log = Logger('MyApp');
  De1StateManager? _de1StateManager;
  Timer? _restartTimer;
  late final OnboardingController _onboardingController;
  late final NotificationActions _notificationActions;
  AccountMigrationNotifications? _accountMigrationNotifications;
  De1FirmwareNotifications? _de1FirmwareNotifications;
  UpdateNotifications? _updateNotifications;

  bool _degradedAndroid = false;

  bool _deviceSetupSkipped = false;

  final _startupNavigationGuard = StartupNavigationGuard();
  late final _translationReportGuard = TranslationReportGuard(
    widget.de1Controller.de1,
  );

  @override
  void initState() {
    super.initState();
    widget.pluginLoaderService.applyPendingSettings = () =>
        applyShotUploadIntent(
          widget.settingsController,
          widget.pluginLoaderService,
          consentStore: widget.accountConsentStore,
        );
    _notificationActions = NotificationActions(
      center: widget.pluginLoaderService.pluginManager.notifications,
      updateCheckService: widget.updateCheckService,
      onOpenAccount: () => NavigationService.navigatorKey.currentState
          ?.pushNamed(AccountPage.routeName),
      onOpenPluginSurface: (notice, href, {isStillValid}) async {
        final context = NavigationService.navigatorKey.currentContext;
        if (context == null || !context.mounted) {
          return PluginSurfaceLaunchOutcome.failed;
        }
        return openPluginSurface(
          context,
          Uri.parse(pluginSurfaceOrigin).resolve(href),
          title: notice.sourceName,
          isStillValid: isStillValid,
        );
      },
      onReviewMachineControl: (notice) async {
        final context = NavigationService.navigatorKey.currentContext;
        if (context == null || !context.mounted) return;
        final reviewed = widget.pluginLoaderService.getPluginManifest(
          notice.sourceId,
        );
        if (reviewed == null) return;
        if (await showMachineControlReview(
          context,
          pluginName: machineControlReviewPluginName(
            notice: notice,
            reviewedManifest: reviewed,
          ),
        )) {
          await widget.pluginLoaderService.setMachineControlGrant(
            notice.sourceId,
            true,
            reviewedManifest: reviewed,
          );
        }
      },
    );
    if (widget.decentAccountService case final account?) {
      _accountMigrationNotifications = AccountMigrationNotifications(
        center: widget.pluginLoaderService.pluginManager.notifications,
        account: account,
      );
    }
    if (widget.updateCheckService case final service?) {
      _updateNotifications = UpdateNotifications(
        center: widget.pluginLoaderService.pluginManager.notifications,
        service: service,
        onView: _openAppUpdate,
      );
    }
    _de1FirmwareNotifications = De1FirmwareNotifications(
      center: widget.pluginLoaderService.pluginManager.notifications,
      de1Controller: widget.de1Controller,
    );
    _initializeDe1StateManager();
    _onboardingController = createStartupOnboardingController(
      startupCoordinator: widget.startupCoordinator,
      progressStore: widget.settingsController.onboardingProgressStore,
      onComplete: _persistOnboardingCompletion,
      steps: buildOnboardingSteps(
        settingsController: widget.settingsController,
        startupCoordinator: widget.startupCoordinator,
        connectionManager: widget.connectionManager,
        deviceController: widget.deviceController,
        scanStateGuardian: widget.scanStateGuardian,
        profileStorageService: widget.profileStorageService,
        beanStorageService: widget.beanStorage,
        grinderStorageService: widget.grinderStorage,
        persistenceController: widget.persistenceController,
        workflowController: widget.workflowController,
        decentAccountService: widget.decentAccountService,
        accountConsentStore: widget.accountConsentStore,
        appLogUploadService: widget.appLogUploadService,
        directConnect: widget.directConnect,
        onSkipDeviceSetup: () {
          _deviceSetupSkipped = true;
        },
      ),
    );
    _onboardingController.initialize();
    _resolveDegradedAndroid();
  }

  Future<void> _persistOnboardingCompletion() async {
    await widget.settingsController.setOnboardingCompleted(true);
  }

  Future<void> _resolveDegradedAndroid() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      if (mounted && info.version.sdkInt < 31) {
        setState(() => _degradedAndroid = true);
      }
    } catch (e) {
      _log.warning('Failed to resolve Android SDK for degraded check: $e');
    }
  }

  Future<void> _openAppUpdate(UpdateInfo update) async {
    final navigator = NavigationService.navigatorKey.currentState;
    if (navigator == null) return;
    await SettingsView.openUpdate(navigator, update.version);
  }

  @override
  void didUpdateWidget(MyApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsController != widget.settingsController ||
        oldWidget.de1Controller != widget.de1Controller ||
        oldWidget.connectionManager != widget.connectionManager ||
        oldWidget.scaleController != widget.scaleController ||
        oldWidget.workflowController != widget.workflowController ||
        oldWidget.persistenceController != widget.persistenceController) {
      _de1StateManager?.dispose();
      _de1StateManager = null;
      _initializeDe1StateManager();
    }
    if (oldWidget.de1Controller != widget.de1Controller) {
      final previous = _de1FirmwareNotifications;
      _de1FirmwareNotifications = De1FirmwareNotifications(
        center: widget.pluginLoaderService.pluginManager.notifications,
        de1Controller: widget.de1Controller,
      );
      unawaited(previous?.dispose());
      _translationReportGuard.watch(widget.de1Controller.de1);
    }
  }

  void _initializeDe1StateManager() {
    _de1StateManager = De1StateManager(
      de1Controller: widget.de1Controller,
      scaleController: widget.scaleController,
      workflowController: widget.workflowController,
      persistenceController: widget.persistenceController,
      settingsController: widget.settingsController,
      connectionManager: widget.connectionManager,
      accountService: widget.decentAccountService,
      navigatorKey: NavigationService.navigatorKey,
    );
  }

  late final _skinSwitchCoordinator = SkinSwitchCoordinator(
    service: widget.webUIService,
    skinPath: (skinId) => widget.webUIStorage.getSkin(skinId)?.path,
    setDefaultSkin: widget.webUIStorage.setDefaultSkin,
  );

  Future<void> _navigateAfterOnboarding() async {
    final navigator = NavigationService.navigatorKey.currentState;
    if (navigator == null) return;

    navigator.pushNamedAndRemoveUntil(LauncherView.routeName, (_) => false);

    final supportedPlatforms =
        Platform.isIOS ||
        Platform.isAndroid ||
        Platform.isMacOS ||
        Platform.isWindows;
    if (!supportedPlatforms || _degradedAndroid || _deviceSetupSkipped) {
      _log.info(
        'Skin not auto-opened (unsupported platform, degraded Android or '
        'skipped device setup) — launcher shows the browser hero card.',
      );
      return;
    }

    await openStartupSkin(
      service: widget.webUIService,
      storage: widget.webUIStorage,
      isCurrent: () =>
          mounted &&
          navigator.mounted &&
          identical(navigator, NavigationService.navigatorKey.currentState),
      navigationGuard: _startupNavigationGuard,
      openSkin: () => SkinView.open(navigator),
    );
  }

  @override
  void dispose() {
    _translationReportGuard.dispose();
    _de1StateManager?.dispose();
    _onboardingController.dispose();
    _restartTimer?.cancel();
    _notificationActions.dispose();
    unawaited(_accountMigrationNotifications?.dispose());
    unawaited(_de1FirmwareNotifications?.dispose());
    unawaited(_updateNotifications?.dispose());
    super.dispose();
  }

  Future<bool> _reportTranslation(String shownText) async {
    final context = NavigationService.context;
    if (context == null) return false;
    return showTranslationReportDialog(
      context,
      shownText: shownText,
      service: FeedbackService(
        githubToken: rot13(
          const String.fromEnvironment('GITHUB_FEEDBACK_TOKEN'),
        ),
        currentSerialNumbers: () => widget.de1Controller.seenSerials,
        accountService: widget.decentAccountService,
        credentials: widget.credentials,
      ),
      allowed: _translationReportGuard.allowed,
    );
  }

  @override
  Widget build(BuildContext context) {
    _restartTimer?.cancel();
    _restartTimer = Timer.periodic(Duration(hours: 1), (_) {
      final now = DateTime.now();
      if (now.hour == 1) {
        AppRoot.restart(context);
      }
    });

    final body = ScaffoldMessenger(
      child: ListenableBuilder(
        listenable: widget.settingsController,
        builder: (BuildContext context, Widget? child) {
          return ShadApp(
            restorationScopeId: null,

            locale: widget.settingsController.language.locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            localeListResolutionCallback: resolveAppLocale,

            onGenerateTitle: (BuildContext context) => "Decaid",
            theme: ShadThemeData(
              colorScheme: DecentColorScheme.light(),
              brightness: Brightness.light,
            ),
            darkTheme: ShadThemeData(
              colorScheme: DecentColorScheme.dark(),
              brightness: Brightness.dark,
            ),
            themeMode: widget.settingsController.themeMode,

            builder: (context, child) => ValueListenableBuilder(
              valueListenable: _translationReportGuard.allowed,
              child: child,
              builder: (_, allowed, child) => TranslationReportOverlay(
                enabled: allowed && widget.settingsController.flagTranslations,
                onTextPicked: _reportTranslation,
                child: child!,
              ),
            ),

            navigatorKey: NavigationService.navigatorKey,
            navigatorObservers: [
              PresenceNavigatorObserver(
                presenceController: widget.presenceController,
              ),
              _startupNavigationGuard,
              _translationReportGuard,
            ],
            onGenerateRoute: (RouteSettings routeSettings) {
              return MaterialPageRoute<void>(
                settings: routeSettings,
                builder: (BuildContext context) {
                  switch (routeSettings.name) {
                    case SettingsView.routeName:
                      return SettingsView(
                        controller: widget.settingsController,
                        updateCheckService: widget.updateCheckService,
                        macosUpdater: widget.macosUpdater,
                        presenceController: widget.presenceController,
                        webUIStorage: widget.webUIStorage,
                        githubCredentials: widget.credentials,
                        updateVersion: routeSettings.arguments as String?,
                      );
                    case De1DebugView.routeName:
                      final args = routeSettings.arguments;
                      final String deviceId;
                      if (args is Map<String, dynamic>) {
                        deviceId = args['deviceId'] as String;
                      } else {
                        deviceId = args as String;
                      }
                      var device = widget.deviceController.devices.firstWhere(
                        (e) => e.deviceId == deviceId,
                      );
                      if (device is De1Interface) {
                        return De1DebugView(
                          machine: device,
                          de1Controller: widget.de1Controller,
                          managedInstall: widget.firmwareInstallBinding?.call(
                            device,
                            FirmwareReleaseChannel.stable,
                          ),
                          managedBetaInstall: widget.firmwareInstallBinding
                              ?.call(device, FirmwareReleaseChannel.nightly),
                        );
                      }
                      if (device is Scale) {
                        return ScaleDebugView(
                          scale: device,
                          scaleController: widget.scaleController,
                        );
                      }
                      return Scaffold(
                        body: ShadButton.link(
                          child: Text(context.l10n.noMappingFor(device.name)),
                          onPressed: () {
                            if (context.mounted) {
                              Navigator.of(context).pop();
                            }
                          },
                        ),
                      );
                    case DebugItemListView.routeName:
                      return DebugItemListView(
                        controller: widget.deviceController,
                        de1Controller: widget.de1Controller,
                        managedInstall: widget.firmwareInstallBinding,
                      );
                    case RealtimeShotFeature.routeName:
                      final args = routeSettings.arguments;
                      ShotSequencer shotSequencer;
                      if (args is ShotSequencer) {
                        shotSequencer = args;
                      } else {
                        final beverageType = widget
                            .workflowController
                            .currentWorkflow
                            .profile
                            .beverageType;
                        final scalelessBeverage =
                            beverageType == BeverageType.cleaning ||
                            beverageType == BeverageType.calibrate;
                        shotSequencer = ShotSequencer(
                          scaleController: widget.scaleController,
                          de1controller: widget.de1Controller,
                          persistenceController: widget.persistenceController,
                          targetProfile:
                              widget.workflowController.currentWorkflow.profile,
                          targetYield:
                              widget
                                  .workflowController
                                  .currentWorkflow
                                  .context
                                  ?.targetYield ??
                              0,
                          targetWaterVolume: widget
                              .workflowController
                              .currentWorkflow
                              .context
                              ?.targetWaterVolume,
                          bypassSAW:
                              widget.settingsController.gatewayMode ==
                              GatewayMode.full,
                          blockOnNoScale:
                              widget.settingsController.blockOnNoScale &&
                              !scalelessBeverage,
                          weightFlowMultiplier:
                              widget.settingsController.weightFlowMultiplier,
                          volumeFlowMultiplier:
                              widget.settingsController.volumeFlowMultiplier,
                          stepExitArbiterEnabled: widget.settingsController
                              .isFeatureFlagEnabled(
                                FeatureFlag.stepExitArbiter,
                              ),
                        );
                      }
                      return RealtimeShotFeature(
                        shotSequencer: shotSequencer,
                        workflowController: widget.workflowController,
                      );
                    case RealtimeSteamFeature.routeName:
                      final args =
                          routeSettings.arguments as Map<String, dynamic>;
                      De1Controller de1Controller = args['controller'];
                      SteamSettings steamSettings = args['data'];
                      return RealtimeSteamFeature(
                        de1Controller: de1Controller,
                        initialSteamSettings: steamSettings,
                        gatewayMode: widget.settingsController.gatewayMode,
                      );
                    case LauncherView.routeName:
                      return StartupDiscoveryRecovery(
                        startupCoordinator: widget.startupCoordinator,
                        child: LauncherView(
                          notificationCenter: widget
                              .pluginLoaderService
                              .pluginManager
                              .notifications,
                          notificationActions: _notificationActions,
                          de1Controller: widget.de1Controller,
                          scaleController: widget.scaleController,
                          webUIService: widget.webUIService,
                          batteryController: widget.batteryController,
                          decentAccountService: widget.decentAccountService,
                          isDegradedAndroid: _degradedAndroid,
                          connectionManager: widget.connectionManager,
                          deviceController: widget.deviceController,
                          settingsController: widget.settingsController,
                          scanStateGuardian: widget.scanStateGuardian,
                        ),
                      );
                    case HistoryFeature.routeName:
                      final possibleShot = routeSettings.arguments as String;
                      return HistoryFeature(
                        persistenceController: widget.persistenceController,
                        workflowController: widget.workflowController,
                        selectedShot: possibleShot,
                      );
                    case PluginsSettingsView.routeName:
                      return PluginsSettingsView(
                        pluginLoaderService: widget.pluginLoaderService,
                        pluginSourceService: widget.pluginSourceService,
                        decentAccountService: widget.decentAccountService,
                        notifications: widget
                            .pluginLoaderService
                            .pluginManager
                            .notifications,
                      );
                    case DeviceManagementPage.routeName:
                      return DeviceManagementPage(
                        settingsController: widget.settingsController,
                        deviceController: widget.deviceController,
                        isPluginRuntimeActive: widget
                            .pluginLoaderService
                            .pluginManager
                            .isPluginRuntimeActive,
                      );
                    case DataManagementPage.routeName:
                      return DataManagementPage(
                        controller: widget.settingsController,
                        persistenceController: widget.persistenceController,
                        de1Controller: widget.de1Controller,
                        decentAccountService: widget.decentAccountService,
                        githubCredentials: widget.credentials,
                        profileStorageService: widget.profileStorageService,
                        beanStorageService: widget.beanStorage,
                        grinderStorageService: widget.grinderStorage,
                        workflowController: widget.workflowController,
                        installedComponents: () => collectInstalledComponents(
                          webUIService: widget.webUIService,
                          webUIStorage: widget.webUIStorage,
                          pluginService: widget.pluginLoaderService,
                        ),
                      );
                    case SkinSelectorPage.routeName:
                      return SkinSelectorPage(
                        settingsController: widget.settingsController,
                        webUIService: widget.webUIService,
                        webUIStorage: widget.webUIStorage,
                      );
                    case AdvancedPage.routeName:
                      return AdvancedPage(
                        controller: widget.settingsController,
                        pluginManager: widget.pluginLoaderService.pluginManager,
                        credentials: widget.credentials,
                        firmwareReleaseCheck: widget.firmwareReleaseCheck,
                      );
                    case AccountPage.routeName:
                      if (widget.decentAccountService == null) {
                        return Scaffold(
                          body: Center(
                            child: Text(
                              context.l10n.accountServiceNotAvailable,
                            ),
                          ),
                        );
                      }
                      return AccountPage(
                        accountService: widget.decentAccountService!,
                        tokensController: widget.accountTokensController,
                        appLogUploadService: widget.appLogUploadService,
                        shotPublicationGrants: widget.shotPublicationGrants,
                      );
                    case LauncherScanPage.routeName:
                      return LauncherScanPage(
                        connectionManager: widget.connectionManager,
                        deviceController: widget.deviceController,
                        settingsController: widget.settingsController,
                        scanStateGuardian: widget.scanStateGuardian,
                      );
                    case SkinView.routeName:
                      return SkinViewHost(
                        serveGeneration: widget.webUIService.serveGeneration,
                        port: () => widget.webUIService.port,
                        failure: _skinSwitchCoordinator.failure,
                        onFailureShown: _skinSwitchCoordinator.clearFailure,
                        builder: (port) => SkinView(
                          notificationCenter: widget
                              .pluginLoaderService
                              .pluginManager
                              .notifications,
                          notificationActions: _notificationActions,
                          settingsController: widget.settingsController,
                          webViewLogService: widget.webViewLogService,
                          deviceIp: widget.webUIService.deviceIp(),
                          displayController: widget.displayController,
                          port: port,
                          onResumeListeners:
                              widget.listenerRecoveryCoordinator?.onResumed,
                          onRetryListeners:
                              widget.listenerRecoveryCoordinator?.retry,
                          onSwitchSkin: _skinSwitchCoordinator.switchTo,
                          publicationHost: widget.shotPublicationHost,
                          cameraTarget: () {
                            final service = widget.webUIService;
                            if (!service.isServing) return null;
                            final skin = widget.webUIStorage.installedSkins
                                .where(
                                  (skin) => skin.path == service.serverPath(),
                                )
                                .firstOrNull;
                            return skin == null
                                ? null
                                : SkinCameraTarget(
                                    id: skin.id,
                                    name: skin.name,
                                    port: service.port,
                                  );
                          },
                        ),
                      );
                    default:
                      return OnboardingView(
                        controller: _onboardingController,
                        onComplete: () => _navigateAfterOnboarding(),
                      );
                  }
                },
              );
            },
          );
        },
      ),
    );

    return body;
  }
}
