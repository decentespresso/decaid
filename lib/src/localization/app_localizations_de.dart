// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for German (`de`).
class AppLocalizationsDe extends AppLocalizations {
  AppLocalizationsDe([String locale = 'de']) : super(locale);

  @override
  String get appTitle => 'Decaid';

  @override
  String get settings => 'Einstellungen';

  @override
  String get devices => 'Geräte';

  @override
  String get data => 'Daten';

  @override
  String get skins => 'Oberflächen';

  @override
  String get account => 'Konto';

  @override
  String get plugins => 'Plugins';

  @override
  String get advanced => 'Erweitert';

  @override
  String get notifications => 'Benachrichtigungen';

  @override
  String get cancel => 'Abbrechen';

  @override
  String get close => 'Schließen';

  @override
  String get later => 'Später';

  @override
  String get returnToSkin => 'Zurück zur Oberfläche';

  @override
  String get openInYourBrowser => 'Im Browser öffnen';

  @override
  String get browserHeroDescription =>
      'Die integrierte Webansicht dieses Geräts ist unzuverlässig, daher wird die Oberfläche nicht in der App angezeigt. Öffnen Sie sie stattdessen in einem Browser: Tippen Sie unten auf „Browser öffnen“ oder scannen Sie den Code mit einem Smartphone oder Laptop.';

  @override
  String webUiQrLabel(String url) {
    return 'QR-Code zum Öffnen der WebUI unter $url';
  }

  @override
  String get copyUrl => 'URL kopieren';

  @override
  String get urlCopied => 'URL kopiert';

  @override
  String get openBrowser => 'Browser öffnen';

  @override
  String get connectYourMachine => 'Maschine verbinden';

  @override
  String get noMachineConnected =>
      'Keine Maschine verbunden. Suchen Sie nach Ihrer Decent-Maschine, um sie zu verbinden.';

  @override
  String get scanForDevices => 'Nach Geräten suchen';

  @override
  String get pickASkin => 'Oberfläche auswählen';

  @override
  String get exportLogs => 'Protokolle exportieren';

  @override
  String get sendFeedback => 'Feedback senden';

  @override
  String get webUiNotRunning => 'WebUI läuft nicht';

  @override
  String get webViewNotAvailable => 'WebView nicht verfügbar';

  @override
  String get skinFailedToLoad => 'Oberfläche konnte nicht geladen werden';

  @override
  String get webUiNotRunningDescription =>
      'Derzeit wird keine Oberfläche bereitgestellt. Wählen Sie eine Oberfläche aus oder verbinden Sie sich über einen Browser.';

  @override
  String get webViewNotAvailableDescription =>
      'Diese Plattform unterstützt keine WebView in der App. Verwenden Sie einen Browser auf einem anderen Gerät, um die vollständige Oberfläche zu nutzen.';

  @override
  String get skinFailedToLoadDescription =>
      'Beim Laden der Oberfläche ist ein Fehler aufgetreten. Wählen Sie eine andere Oberfläche oder exportieren Sie die Protokolle zur Fehlersuche.';

  @override
  String get noMachine => 'Keine Maschine';

  @override
  String get noScale => 'Keine Waage';

  @override
  String get connected => 'Verbunden';

  @override
  String get connecting => 'Verbindungsaufbau';

  @override
  String get machineStateConnecting => 'verbindet';

  @override
  String get machineStateIdle => 'bereit';

  @override
  String get machineStateHeating => 'heizt auf';

  @override
  String get machineStateSleep => 'Standby';

  @override
  String get machineStateEspresso => 'espresso';

  @override
  String get machineStateHotWater => 'Heißwasser';

  @override
  String get machineStateFlush => 'Spülen';

  @override
  String get machineStateSteam => 'Dampf';

  @override
  String get machineStateSteamRinse => 'Dampfspülung';

  @override
  String get machineStateNeedsWater => 'Wasser nachfüllen';

  @override
  String get machineStateError => 'Fehler';

  @override
  String get machineStatePumpZeroing => 'Pumpe wird genullt';

  @override
  String get machineStateNoAc => 'kein Netzstrom';

  @override
  String get machineStateFrontSwitchOff => 'Frontschalter aus';

  @override
  String get showWebUiQr => 'QR-Code für die WebUI anzeigen';

  @override
  String get scanToConnect => 'Zum Verbinden scannen';

  @override
  String get general => 'Allgemein';

  @override
  String get language => 'Sprache';

  @override
  String get systemDefault => 'Systemstandard';

  @override
  String get appearance => 'Darstellung';

  @override
  String get skinNavigationGuide => 'Navigationshilfe für Oberflächen';

  @override
  String get skinNavigationGuideDescription =>
      'Beim Öffnen einer Oberfläche anzeigen, wie man zum Dashboard zurückkehrt';

  @override
  String get updates => 'Updates';

  @override
  String get updateChannel => 'Update-Kanal';

  @override
  String get automaticContentUpdates =>
      'Automatische Updates für Oberflächen und Plugins';

  @override
  String get automaticUpdateChecks => 'Automatische Updatesuche';

  @override
  String get automaticContentUpdatesDescription =>
      'Alle 12 Stunden nach Updates für Oberflächen und Plugins suchen';

  @override
  String get automaticUpdateChecksDescription =>
      'Alle 12 Stunden nach Updates suchen';

  @override
  String get checkForUpdates => 'Nach Updates suchen';

  @override
  String get power => 'Energie';

  @override
  String get batteryAndCharging => 'Akku & Laden';

  @override
  String get sleepAndWake => 'Ruhemodus & Aufwachen';

  @override
  String get keepScreenAwake => 'Bildschirm eingeschaltet lassen';

  @override
  String get keepScreenAwakeDescription =>
      'Verhindern, dass sich der Tablet-Bildschirm ausschaltet, während die App läuft';

  @override
  String get security => 'Sicherheit';

  @override
  String get about => 'Info';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Hell';

  @override
  String get themeDark => 'Dunkel';

  @override
  String get systemTheme => 'Systemdesign';

  @override
  String get lightTheme => 'Helles Design';

  @override
  String get darkTheme => 'Dunkles Design';

  @override
  String get stable => 'Stabil';

  @override
  String get beta => 'Beta';

  @override
  String get stableDescription => 'Nur endgültige Versionen';

  @override
  String get betaDescription => 'Endgültige Versionen und Vorabversionen';

  @override
  String get chargingAlways => 'Immer laden';

  @override
  String get chargingLifespan => 'Lebensdauer';

  @override
  String get chargingBalanced => 'Ausgewogen';

  @override
  String get chargingAlwaysReady => 'Immer bereit';

  @override
  String get disabled => 'Deaktiviert';

  @override
  String sleepAfterMinutes(int minutes) {
    return 'Ruhemodus nach $minutes Min.';
  }

  @override
  String get noSleepTimeout => 'Aktiviert, kein Ruhemodus-Timer';

  @override
  String get version => 'Version';

  @override
  String get build => 'Build';

  @override
  String get commit => 'Commit';

  @override
  String get branch => 'Branch';

  @override
  String get license => 'Lizenz';

  @override
  String get licensedUnderGpl =>
      'Lizenziert unter der GNU General Public License v3.0';

  @override
  String get viewGplLicense => 'GPL-v3-Lizenz anzeigen';

  @override
  String get autoUpdateUnavailable => 'Automatisches Update nicht verfügbar';

  @override
  String get autoUpdateUnavailableDescription =>
      'Die integrierte Updatefunktion konnte auf diesem Mac nicht konfiguriert werden. Laden Sie die neueste Decaid-Version von GitHub Releases herunter.';

  @override
  String get openReleasesButton => 'Releases öffnen';

  @override
  String get openReleases => 'Releases öffnen';

  @override
  String get checkingForUpdates => 'Suche nach Updates...';

  @override
  String get onLatestVersion => 'Sie verwenden die neueste Version';

  @override
  String get rateLimitedTryLater =>
      'GitHub-Anfragelimit erreicht. Versuchen Sie es später erneut oder laden Sie das Update von der Release-Seite herunter.';

  @override
  String rateLimitedResumesAt(String time) {
    return 'GitHub-Anfragelimit erreicht. Die Updatesuche ist ab $time wieder möglich, oder laden Sie das Update von der Release-Seite herunter.';
  }

  @override
  String noMappingFor(Object device) {
    return 'No mapping for $device';
  }

  @override
  String get accountServiceNotAvailable => 'Account service not available';

  @override
  String get recoveryPackageSaved => 'Recovery package saved.';

  @override
  String couldNotSaveTheRecoveryPackage(Object error) {
    return 'Could not save the recovery package: $error';
  }

  @override
  String get resetLocalDatabase => 'Reset local database?';

  @override
  String get thisWillRemoveTheLocalDatabaseIts =>
      'This will remove the local database, its WAL and SHM files, and the local Hive store.';

  @override
  String get noRecoveryPackageHasBeenSavedThis =>
      'No recovery package has been saved this session. This data may not be recoverable.';

  @override
  String get resetLocalDatabase2 => 'Reset local database';

  @override
  String get resetWithoutASavedCopy => 'Reset without a saved copy';

  @override
  String get dataClearedCloseAndReopenDecaid =>
      'Data cleared. Close and reopen Decaid.';

  @override
  String couldNotResetTheLocalDatabase(Object error) {
    return 'Could not reset the local database: $error';
  }

  @override
  String couldNotRename(Object renameFailures) {
    return 'could not rename: $renameFailures';
  }

  @override
  String couldNotDelete(Object leftovers) {
    return 'could not delete: $leftovers';
  }

  @override
  String couldNotClearAllData(Object details) {
    return 'Could not clear all data: $details';
  }

  @override
  String get theLocalDatabaseCouldNotBeSafely =>
      'The local database could not be safely opened or updated';

  @override
  String get decaidStoppedBecauseItsLocalDatabaseCould =>
      'Decaid stopped because its local database could not be opened or updated. Your existing data has been left in place.';

  @override
  String diagnostic(Object detail) {
    return 'Diagnostic: $detail';
  }

  @override
  String logFile(Object logFilePath) {
    return 'Log file: $logFilePath';
  }

  @override
  String get pleasePreserveYourDataAndShareYour =>
      'Please preserve your data and share your logs (and a data package if one is available) with Decent support, then use an updated Decaid build or assisted repair before trying again.';

  @override
  String get saveRecoveryPackage => 'Save recovery package';

  @override
  String get decaidCouldNotStart => 'Decaid could not start';

  @override
  String get decaidStoppedBeforeStartingItsNormalServices =>
      'Decaid stopped before starting its normal services and did not fall back to a reduced start.';

  @override
  String get decaidHasNotStartedItsNormalServices =>
      'Decaid has not started its normal services.';

  @override
  String get doNotClearAppDataOrReinstall =>
      'Do not clear app data or reinstall Decaid while this message is shown. The recovery record is stored with the app and clearing app data removes it.';

  @override
  String get recoveryStatus => 'Recovery status';

  @override
  String get preparingThisDecaidForANewOwner =>
      'Preparing this Decaid for a new owner';

  @override
  String get preparedForANewOwner => 'Prepared for a new owner';

  @override
  String get readyToStartForItsNewOwner => 'Ready to start for its new owner';

  @override
  String get decaidRecoveryStateCouldNotBeRead =>
      'Decaid recovery state could not be read';

  @override
  String get aResetToHandThisDeviceTo =>
      'A reset to hand this device to a new owner started and did not finish. Decaid only continues once that reset is resumed and verified, so no mixed-owner state is shown.';

  @override
  String get theResetFinishedNormalStartupStaysBlocked =>
      'The reset finished. Normal startup stays blocked until the handoff is acknowledged.';

  @override
  String get closeDecaidThisProcessMustNotConsume =>
      'Close Decaid. This process must not consume its own handoff.';

  @override
  String get anEarlierProcessPreparedThisDeviceSo =>
      'An earlier process prepared this device, so it is eligible for guarded customer startup. Decaid will not start the customer setup by itself, because the marker alone does not prove the previous owner data was erased.';

  @override
  String get theNewOwnerRecoveryRecordIsUnreadable =>
      'The new-owner recovery record is unreadable or ambiguous. Decaid fails closed rather than starting with unknown ownership.';

  @override
  String get flow => 'Durchfluss';

  @override
  String get pressure => 'Druck';

  @override
  String get targetFlow => 'Target flow';

  @override
  String get targetPressure => 'Target pressure';

  @override
  String get groupTemp => 'Group temp';

  @override
  String get mixTemp => 'Mix temp';

  @override
  String get targetGroupTemp => 'Target group temp';

  @override
  String get targetMixTemp => 'Target mix temp';

  @override
  String get steamTemp => 'Steam temp';

  @override
  String get weight => 'Gewicht';

  @override
  String get weightFlow => 'Weight flow';

  @override
  String get aSecureConnectionCouldNotBeEstablished =>
      'A secure connection could not be established. Try again later.';

  @override
  String get theConnectionTookTooLongTryAgain =>
      'The connection took too long. Try again.';

  @override
  String get checkYourInternetConnectionAndTryAgain =>
      'Check your internet connection and try again.';

  @override
  String couldnt(Object action) {
    return 'Couldn\'t $action.';
  }

  @override
  String get someUpdatesCouldntBeCompleted =>
      'Some updates couldn\'t be completed.';

  @override
  String get checkTheAffectedItemsAndTryAgain =>
      'Check the affected items and try again.';

  @override
  String get theDownloadedDataOrPackageIsInvalid =>
      'The downloaded data or package is invalid. Check the source and try again.';

  @override
  String get checkStorageSpaceAndFilePermissionsThen =>
      'Check storage space and file permissions, then try again.';

  @override
  String get tryAgain => 'Try again.';

  @override
  String get bugReport => 'Bug Report';

  @override
  String get featureRequest => 'Feature Request';

  @override
  String get question => 'Question';

  @override
  String get other => 'Other';

  @override
  String get decaidCouldNotStartItsServices =>
      'Decaid could not start its services';

  @override
  String get theNativePluginsThisAppRunsOn =>
      'The native plugins this app runs on were not registered, so Decaid stopped instead of starting in a reduced state. Restart Decaid; if this repeats, send the log file below.';

  @override
  String get aboutDecaid => 'About Decaid';

  @override
  String get quitDecaid => 'Quit Decaid';

  @override
  String get view => 'View';

  @override
  String get backToDashboard => 'Back to Dashboard';

  @override
  String get useNativeMacosWebview => 'Use Native macOS WebView';

  @override
  String get androidSetup => 'Android setup';

  @override
  String get welcome => 'Welcome';

  @override
  String get welcomeScreen => 'Welcome screen';

  @override
  String get welcomeToDecaid => 'Welcome to Decaid';

  @override
  String get controlYourDecentEspressoMachineManageProfiles =>
      'Control your Decent espresso machine, manage profiles, and track your shots — right here or from any device on your network.';

  @override
  String get comingFromDe1appYouCanImportYour =>
      'Coming from De1App? You can import your data next.';

  @override
  String get getStarted => 'Get Started';

  @override
  String get whiteDe1OnASunlitWoodenTable =>
      'White DE1 on a sunlit wooden table';

  @override
  String get decentAccount => 'Decent account';

  @override
  String get shotUpload => 'Shot upload';

  @override
  String get permissions => 'Permissions';

  @override
  String get importData => 'Import data';

  @override
  String get connectDevices => 'Connect devices';

  @override
  String get hidden => 'Ausgeblendet';

  @override
  String get notStarted => 'Not started';

  @override
  String get viewed => 'Viewed';

  @override
  String get completed => 'Completed';

  @override
  String get skipped => 'Skipped';

  @override
  String get blocked => 'Blocked';

  @override
  String get needsAttention => 'Needs attention';

  @override
  String get setupStep => 'Setup step';

  @override
  String get back => 'Back';

  @override
  String get setupCouldNotContinueTryAgain =>
      'Setup could not continue. Try again.';

  @override
  String get retry => 'Erneut versuchen';

  @override
  String get storingShots => 'storing shots';

  @override
  String get storageError => 'Storage error';

  @override
  String get profileImportError => 'Profile import error';

  @override
  String get settingsImportError => 'Settings import error';

  @override
  String get parseError => 'Parse error';

  @override
  String storageError2(Object entity) {
    return '$entity storage error';
  }

  @override
  String get scanQrCodeToVisitWithYour =>
      'Scan QR code to visit with your device';

  @override
  String get thisWillOpenWebuiInTheBrowser =>
      'This will open WebUI in the browser on your device';

  @override
  String get quickGlance => 'Quick Glance';

  @override
  String get quickSettings => 'Quick settings';

  @override
  String get ipAddress => 'IP Address:';

  @override
  String get webuiError => 'WebUI Error:';

  @override
  String get dismiss => 'Dismiss';

  @override
  String get startingWebui => 'Starting WebUI';

  @override
  String get starting => 'Starting...';

  @override
  String get open => 'Open';

  @override
  String get startWebui => 'Start WebUI';

  @override
  String noFound(Object label) {
    return 'No $label found.';
  }

  @override
  String id(Object deviceId) {
    return 'ID: $deviceId';
  }

  @override
  String get selectAMachineFromTheList => 'Select a machine from the list';

  @override
  String get skipDeviceSetup => 'Skip device setup';

  @override
  String get youCanConnectYourMachineLaterFrom =>
      'You can connect your machine later from the dashboard.';

  @override
  String get headsUp => 'Heads up';

  @override
  String get androidCompatibilityWarning => 'Android compatibility warning';

  @override
  String get yourAndroidVersionMayHaveReducedPerformance =>
      'Your Android version may have reduced performance and WebView issues. The full experience works best on Android 12 and newer.';

  @override
  String get youCanKeepGoingSomeScreensMay =>
      'You can keep going — some screens may just feel slower.';

  @override
  String get continueLabel => 'Continue';

  @override
  String get startingDecaid => 'Starting Decaid';

  @override
  String error(Object error) {
    return 'Error: $error';
  }

  @override
  String get decaidIsStarting => 'Decaid is starting...';

  @override
  String get checkingInternetConnection => 'Checking internet connection';

  @override
  String get linkYourDecentAccount => 'Link Your Decent Account';

  @override
  String get linkYourDecentAccount2 => 'Link your Decent account';

  @override
  String get syncYourProfilesBeansAndShotsAcross =>
      'Sync your profiles, beans, and shots across devices.';

  @override
  String get skipForNow => 'Skip for now';

  @override
  String get connectToTheInternet => 'Connect to the internet';

  @override
  String get internetConnectionUnavailable => 'Internet connection unavailable';

  @override
  String get accountLoginCloudSyncAndSkinDownloads =>
      'Account login, cloud sync, and skin downloads need an internet connection. Machine control and installed skins remain available offline.';

  @override
  String get checkAgain => 'Check again';

  @override
  String get continueOffline => 'Continue offline';

  @override
  String get noDe1appDataFound => 'No De1App data found';

  @override
  String get zipImportFailed => 'ZIP import failed';

  @override
  String get fatalError => 'Fatal error';

  @override
  String get copyingFilesFromSelectedFolder =>
      'Copying files from selected folder';

  @override
  String get preparingImport => 'Preparing import';

  @override
  String copyingFiles(Object filesCopied, Object filesToCopy) {
    return 'Copying files... $filesCopied / $filesToCopy';
  }

  @override
  String get preparingImport2 => 'Preparing import...';

  @override
  String get scanningFolder => 'Scanning folder';

  @override
  String get scanningFolder2 => 'Scanning folder...';

  @override
  String get requestingPermissions => 'Requesting permissions';

  @override
  String get requestingPermissions2 => 'Requesting permissions...';

  @override
  String get uploadYourShotHistoryToYourAccount =>
      'Upload your shot history to your account at decentespresso.com. Look back, compare and share them with ease.';

  @override
  String get youCanChangeThisLaterInSettings =>
      'You can change this later in Settings.';

  @override
  String get couldNotCheckYourAccountTryAgain =>
      'Could not check your account. Try again.';

  @override
  String get couldNotLoadYourShotUploadSetting =>
      'Could not load your shot upload setting. Try again.';

  @override
  String get couldNotSaveYourChoiceTryAgain =>
      'Could not save your choice. Try again.';

  @override
  String get notNow => 'Not now';

  @override
  String get uploadMyShots => 'Upload my shots';

  @override
  String get photoUnavailable => 'Photo unavailable';

  @override
  String get isYourMachinePoweredOn => 'Is your machine powered on?';

  @override
  String get makeSureYourDecentEspressoMachineIs =>
      'Make sure your Decent Espresso machine is turned on and has finished its startup sequence.';

  @override
  String get yesItsOn => 'Yes, it\'s on';

  @override
  String get bluetoothPermissionRequired => 'Bluetooth Permission Required';

  @override
  String get isBluetoothEnabled => 'Is Bluetooth enabled?';

  @override
  String get decaidNeedsBluetoothPermissionToDiscoverYour =>
      'Decaid needs Bluetooth permission to discover your espresso machine. Go to Settings > Privacy & Security > Bluetooth and enable it for Decaid.';

  @override
  String bluetoothAdapterState(Object adapterState) {
    return 'Bluetooth adapter state: $adapterState';
  }

  @override
  String get openSettings => 'Open Settings';

  @override
  String get isAnotherAppConnected => 'Is another app connected?';

  @override
  String get onlyOneAppCanConnectToYour =>
      'Only one app can connect to your machine via Bluetooth at a time. Close any other apps connected to the machine (e.g., De1App) and try again.';

  @override
  String get iveClosedOtherApps => 'I\'ve closed other apps';

  @override
  String get checkSystemBluetoothSettings => 'Check System Bluetooth Settings';

  @override
  String get onMacosIfYourDe1AppearsAs =>
      'On macOS, if your DE1 appears as \"Connected\" in System Settings > Bluetooth, the system may hide it from app-level scans. Disconnect it there, then try scanning again.';

  @override
  String get iveChecked => 'I\'ve checked';

  @override
  String get continueToDashboard => 'Continue to Dashboard';

  @override
  String get scanAgain => 'Scan Again';

  @override
  String get tryDemoMode => 'Try Demo Mode';

  @override
  String get troubleshoot => 'Troubleshoot';

  @override
  String get exportLogs2 => 'Export Logs';

  @override
  String get noBluetoothDevicesFound => 'No Bluetooth Devices Found';

  @override
  String get noBluetoothDevicesWereDetectedAtAll =>
      'No Bluetooth devices were detected at all';

  @override
  String get connectionFailed => 'Connection Failed';

  @override
  String foundButConnectionFailed(Object deviceName, Object error) {
    return 'Found $deviceName but connection failed: $error';
  }

  @override
  String get preferredMachineNotFound => 'Preferred Machine Not Found';

  @override
  String get yourPreferredMachineWasntFoundDuringThe =>
      'Your preferred machine wasn\'t found during the scan';

  @override
  String get noDecentMachinesFound => 'No Decent Machines Found';

  @override
  String bleDevicesFoundButNoneMatchedA(Object totalBleDevicesSeen) {
    return '$totalBleDevicesSeen BLE devices found, but none matched a Decent machine';
  }

  @override
  String steps(Object count) {
    return '$count steps';
  }

  @override
  String stepOf(Object index, Object count) {
    return 'Step $index of $count';
  }

  @override
  String get setupProgress => 'Setup progress';

  @override
  String get current => 'Current';

  @override
  String get controlYourDecentEspressoMachineManageProfiles2 =>
      'Control your Decent espresso machine, manage profiles, and track your shots.';

  @override
  String get someDeviceServicesDidNotStart =>
      'Some device services did not start.';

  @override
  String get androidForegroundServiceDidNotStart =>
      'Android foreground service did not start.';

  @override
  String get retryForegroundService => 'Retry foreground service';

  @override
  String get readyToImport => 'Ready to Import';

  @override
  String get foundInYourDe1appFolder => 'Found in your De1App folder:';

  @override
  String shots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count shots',
      one: '$count shot',
    );
    return '$_temp0';
  }

  @override
  String profiles(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count profiles',
      one: '$count profile',
    );
    return '$_temp0';
  }

  @override
  String get grinderSpecsDye => 'Grinder specs (DYE)';

  @override
  String get appSettings => 'App settings';

  @override
  String get importAll => 'Import All';

  @override
  String get importingYourData => 'Importing Your Data...';

  @override
  String get importProgress => 'Import progress';

  @override
  String ofLabel(Object current, Object total, Object phase) {
    return '$current of $total $phase';
  }

  @override
  String shotsProcessed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count shots processed',
      one: '$count shot processed',
    );
    return '$_temp0';
  }

  @override
  String profilesImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count profiles imported',
      one: '$count profile imported',
    );
    return '$_temp0';
  }

  @override
  String coffeesAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count coffees added',
      one: '$count coffee added',
    );
    return '$_temp0';
  }

  @override
  String grindersAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count grinders added',
      one: '$count grinder added',
    );
    return '$_temp0';
  }

  @override
  String get selectYourDe1plusFolder => 'Select your de1plus folder';

  @override
  String get selectAZipBackupFile => 'Select a .zip backup file';

  @override
  String get importYourData => 'Import Your Data';

  @override
  String get bringYourDataFromDe1appOrRestore =>
      'Bring your data from De1App or restore a Decaid backup.';

  @override
  String get importFromDe1app => 'Import from De1App';

  @override
  String get importDecaidBackup => 'Import Decaid backup';

  @override
  String get importCompleteWithIssues => 'Import Complete (with issues)';

  @override
  String get importComplete => 'Import Complete';

  @override
  String shotsImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count shots imported',
      one: '$count shot imported',
    );
    return '$_temp0';
  }

  @override
  String shotsSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count shots skipped',
      one: '$count shot skipped',
    );
    return '$_temp0';
  }

  @override
  String profilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count profiles skipped',
      one: '$count profile skipped',
    );
    return '$_temp0';
  }

  @override
  String coffeesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count coffees skipped',
      one: '$count coffee skipped',
    );
    return '$_temp0';
  }

  @override
  String grindersSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count grinders skipped',
      one: '$count grinder skipped',
    );
    return '$_temp0';
  }

  @override
  String get settingsApplied => 'Settings applied';

  @override
  String errors(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count errors',
      one: '$count error',
    );
    return '$_temp0';
  }

  @override
  String get hideDetails => 'Hide details';

  @override
  String get showDetails => 'Show details';

  @override
  String get shareReport => 'Share Report';

  @override
  String get saveImportReport => 'Save Import Report';

  @override
  String failedToShareReport(Object error) {
    return 'Failed to share report: $error';
  }

  @override
  String get githubRelease => 'GitHub Release';

  @override
  String get githubBranch => 'GitHub Branch';

  @override
  String get zipFile => 'ZIP file';

  @override
  String get folderSnapshot => 'Folder snapshot';

  @override
  String get anotherDecaidAppIsRunning => 'Another Decaid app is running';

  @override
  String portIsAlreadyInUseOnlyOne(Object port) {
    return 'Port $port is already in use. Only one Decaid app can run at a time, because they share the same port.';
  }

  @override
  String get closeTheOtherDecaidAppThenOpen =>
      'Close the other Decaid app, then open this one again.';

  @override
  String portIsFreeNowCloseThisApp(Object port) {
    return 'Port $port is free now. Close this app and open it again.';
  }

  @override
  String portIsStillInUse(Object port) {
    return 'Port $port is still in use.';
  }

  @override
  String get checking => 'Checking…';

  @override
  String get closeThisApp => 'Close this app';

  @override
  String get bengleDetails => 'Bengle Details';

  @override
  String get de1Details => 'DE1 Details';

  @override
  String get setState => 'Set State';

  @override
  String get machineControllerUnavailable => 'Machine controller unavailable';

  @override
  String get calibration => 'Calibration';

  @override
  String get machineConnectionFailed => 'Machine connection failed';

  @override
  String get shotSnapshot => 'Shot Snapshot';

  @override
  String get connecting2 => 'Connecting…';

  @override
  String get waitingForData => 'Waiting for data';

  @override
  String get state => 'State';

  @override
  String get targetMix => 'Target mix';

  @override
  String get targetHead => 'Target head';

  @override
  String get targetPress => 'Target press.';

  @override
  String get updateFreq => 'Update freq';

  @override
  String get shotSettings => 'Shot Settings';

  @override
  String get steamSetting => 'Steam setting';

  @override
  String get targetGroup => 'Target group';

  @override
  String get waterLevels => 'Water Levels';

  @override
  String get waterLevel => 'Water level';

  @override
  String get threshold => 'Threshold';

  @override
  String get machineInfo => 'Machine Info';

  @override
  String firmware(Object version) {
    return 'Firmware: $version';
  }

  @override
  String get updateFromFile => 'Update from file';

  @override
  String get checkStableFirmware => 'Check stable firmware';

  @override
  String get checkBetaFirmware => 'Check beta firmware';

  @override
  String get updatingFirmware => 'Updating firmware…';

  @override
  String get aFirmwareUpdateIsAlreadyInProgress =>
      'A firmware update is already in progress';

  @override
  String get firmwareUpdateFailed => 'Firmware update failed';

  @override
  String get ok => 'OK';

  @override
  String get sendRawCommand => 'Send raw command:';

  @override
  String get characteristicForBle => 'Characteristic (for BLE):';

  @override
  String get eG0000ff01 => 'e.g. 0000ff01-...';

  @override
  String get payload => 'Payload:';

  @override
  String get hexOrAscii => 'hex or ascii';

  @override
  String get send => 'Send';

  @override
  String get theInstallCouldNotBePrepared =>
      'The install could not be prepared.';

  @override
  String get couldNotPrepareThisUpdateNothingWas =>
      'Could not prepare this update. Nothing was written.';

  @override
  String get noInstallWasStartedThePreparedRelease =>
      'No install was started. The prepared release did not match this machine.';

  @override
  String get betaFirmware => 'Beta firmware';

  @override
  String get stableFirmware => 'Stable firmware';

  @override
  String get installNow => 'Install now';

  @override
  String releaseBuild(
    Object releaseVersion,
    Object expectedBuild,
    Object model,
    Object wireName,
  ) {
    return 'Release $releaseVersion · build $expectedBuild · $model ($wireName)';
  }

  @override
  String get closingThisDoesNotCancelTheUpload =>
      'Closing this does not cancel the upload.';

  @override
  String get theMachineChangedNothingWasPreparedOr =>
      'The machine changed. Nothing was prepared or installed on it.';

  @override
  String get closeThisAndOpenItAgainOn =>
      'Close this and open it again on the machine you mean.';

  @override
  String get thisMachineHasNotReportedWhichMachine =>
      'This machine has not reported which machine it is yet. Nothing was prepared or installed on it.';

  @override
  String get reconnectItThenOpenThisAgain =>
      'Reconnect it, then open this again.';

  @override
  String get checkForFirmware => 'Check for firmware';

  @override
  String get checksForAReleaseWithoutDownloadingIt =>
      'Checks for a release without downloading it.';

  @override
  String get checkingForPublishedFirmware => 'Checking for published firmware…';

  @override
  String get theFirmwareCheckCouldNotRun => 'The firmware check could not run.';

  @override
  String get downloadingAndCheckingTheFirmware =>
      'Downloading and checking the firmware…';

  @override
  String get cancelPreparation => 'Cancel preparation';

  @override
  String thisScreenIsBoundToSerialBut(Object bound, Object serial) {
    return 'This screen is bound to serial $bound, but the machine reports serial $serial.';
  }

  @override
  String verifiedRunningBuildSource(
    Object releaseTag,
    Object build,
    Object sourceCommit,
    Object sourceClean,
    Object value,
  ) {
    return 'Verified running: $releaseTag · build $build · source $sourceCommit ($sourceClean) $value';
  }

  @override
  String get theFirmwareSourceReturnedAnUnreadableAnswer =>
      'The firmware source returned an unreadable answer.';

  @override
  String get prepareInstall => 'Prepare install';

  @override
  String get downloadsAndVerifiesTheUpdateInstallationComes =>
      'Downloads and verifies the update. Installation comes next.';

  @override
  String get noFirmwareIsPublishedForThisMachine =>
      'No firmware is published for this machine.';

  @override
  String get theCheckDidNotFinish => 'The check did not finish.';

  @override
  String get theFirmwareSourceIsUnavailable =>
      'The firmware source is unavailable.';

  @override
  String get theNewestPublishedReleaseCouldNotBe =>
      'The newest published release could not be read.';

  @override
  String release(Object releaseVersion) {
    return 'Release $releaseVersion';
  }

  @override
  String firmwareBuildPrerelease(Object build) {
    return 'Firmware build $build · prerelease';
  }

  @override
  String firmwareBuild(Object build) {
    return 'Firmware build $build';
  }

  @override
  String build2(Object installed, Object expectedBuild) {
    return 'Build $installed → $expectedBuild';
  }

  @override
  String get warningsNoneReported => 'Warnings: none reported';

  @override
  String warnings(Object warnings) {
    return 'Warnings: $warnings';
  }

  @override
  String previewValidUntil(Object expiresAt) {
    return 'Preview valid until $expiresAt.';
  }

  @override
  String get iUnderstandTheseWarningsAndWantTo =>
      'I understand these warnings and want to install this release.';

  @override
  String get restartTheMachineAfterTheTransferFinishes =>
      'Restart the machine after the transfer finishes.';

  @override
  String get couldNotStartTheInstall => 'Could not start the install.';

  @override
  String get nothingWasWrittenToTheMachine =>
      'Nothing was written to the machine.';

  @override
  String get theTransferDidNotStart => 'The transfer did not start.';

  @override
  String get firmwareStagedRestartTheMachineToFinish =>
      'Firmware staged. Restart the machine to finish.';

  @override
  String stagedBuild(Object expectedBuild) {
    return 'Staged build: $expectedBuild';
  }

  @override
  String get afterRestartingReconnectToCheckTheRunning =>
      'After restarting, reconnect to check the running build.';

  @override
  String get theInstallOutcomeIsUnknown => 'The install outcome is unknown.';

  @override
  String get firmwareMayHaveBeenErasedOrOnly =>
      'Firmware may have been erased or only partially written. Do not retry until you check the machine.';

  @override
  String get managedFirmwareInstallInProgress =>
      'Managed firmware install in progress';

  @override
  String get decaidCouldNotVerifyAllCompatibilityRequirements =>
      'Decaid could not verify all compatibility requirements for this update. If you are unsure, contact Decent support before continuing.';

  @override
  String get thisReleaseIsTheBuildTheMachine =>
      'This release is the build the machine already runs.';

  @override
  String get thisReleaseIsOlderThanTheBuild =>
      'This release is older than the build the machine runs.';

  @override
  String get decaidCouldNotReadTheInstalledBuild =>
      'Decaid could not read the installed build.';

  @override
  String get decaidCouldNotReadTheInstalledSource =>
      'Decaid could not read the installed source revision.';

  @override
  String get decaidCouldNotReadTheMachineSerial =>
      'Decaid could not read the machine serial.';

  @override
  String get decaidCouldNotVerifyCompatibility =>
      'Decaid could not verify compatibility.';

  @override
  String get waitingForTheUploadToStart => 'Waiting for the upload to start…';

  @override
  String get estimating => 'Estimating…';

  @override
  String sRemaining(Object remaining) {
    return '${remaining}s remaining';
  }

  @override
  String mSRemaining(Object inMinutes, Object remaining) {
    return '${inMinutes}m ${remaining}s remaining';
  }

  @override
  String get uploadSentWaitingForTheMachineTo =>
      'Upload sent. Waiting for the machine to verify it.';

  @override
  String get thisScreenIsNotConnectedToThe =>
      'This screen is not connected to the machine it was opened for.';

  @override
  String get theMachineHasNoActiveConnectionTo =>
      'The machine has no active connection to install over.';

  @override
  String get theMachineDidNotAnswerItsOwn =>
      'The machine did not answer its own identity read.';

  @override
  String get theConnectionChangedDuringTheMachineIdentity =>
      'The connection changed during the machine identity check.';

  @override
  String get theMachineDidNotReportItsSerial =>
      'The machine did not report its serial number.';

  @override
  String get theMachineDidNotReportThatIt =>
      'The machine did not report that it is a Bengle.';

  @override
  String thisConnectionReportedSerialWhenItConnected(
    Object cachedSerial,
    Object serial,
  ) {
    return 'This connection reported serial $cachedSerial when it connected but serial $serial now. Nothing was written.';
  }

  @override
  String get theConnectionWasReplacedSinceThisScreen =>
      'The connection was replaced since this screen was opened. Nothing was written.';

  @override
  String thisScreenWasOpenedForSerialBut(
    Object boundSerial,
    Object boundModel,
    Object serial,
    Object model,
  ) {
    return 'This screen was opened for serial $boundSerial ($boundModel), but the machine reports serial $serial ($model). Nothing was written.';
  }

  @override
  String get theMachineDidNotReportWhichFirmware =>
      'The machine did not report which firmware build it runs, so the change this attempt would make cannot be named. Nothing was written.';

  @override
  String get theMachineDidNotReportWhatIt =>
      'The machine did not report what it is doing, so it is not known to be idle. Nothing was written.';

  @override
  String theMachineReportsSoItIsNot(Object state) {
    return 'The machine reports $state, so it is not idle. Let it settle and try again; nothing was written.';
  }

  @override
  String get whatThisAppRecordedForThisMachine =>
      'What this app recorded for this machine could not be read.';

  @override
  String anEarlierInstallOnSerialIsRecorded(Object serial, Object wireName) {
    return 'An earlier install on serial $serial is recorded as $wireName. Restart the machine and open this again before starting another install.';
  }

  @override
  String get debugDevices => 'Debug Devices';

  @override
  String get scanning => 'Scanning…';

  @override
  String get scan => 'Scan';

  @override
  String get noDevicesDiscovered => 'No devices discovered';

  @override
  String get tapScanToSearchForNearbyDevices =>
      'Tap Scan to search for nearby devices';

  @override
  String get machines => 'Machines';

  @override
  String get scales => 'Scales';

  @override
  String get sensors => 'Sensors';

  @override
  String get connect => 'Verbinden';

  @override
  String get scaleDebug => 'Scale Debug';

  @override
  String get disconnect => 'Trennen';

  @override
  String get unableToConnectToScale => 'Unable to connect to scale';

  @override
  String battery(Object batteryLevel) {
    return 'Battery: $batteryLevel%';
  }

  @override
  String msAgo(Object inMilliseconds) {
    return '${inMilliseconds}ms ago';
  }

  @override
  String get tare => 'Tare';

  @override
  String get wake => 'Wake';

  @override
  String get sleep => 'Ruhemodus';

  @override
  String get timer => 'Timer';

  @override
  String get start => 'Start';

  @override
  String get stop => 'Stop';

  @override
  String get reset => 'Reset';

  @override
  String get refreshCalibration => 'Refresh calibration';

  @override
  String get factoryLabel => 'Factory';

  @override
  String get reported => 'Reported';

  @override
  String get measured => 'Measured';

  @override
  String writeCalibration(Object toLowerCase) {
    return 'Write $toLowerCase calibration';
  }

  @override
  String get calibrationReadFailed => 'Calibration read failed';

  @override
  String get enterValidReportedAndMeasuredValues =>
      'Enter valid reported and measured values';

  @override
  String get calibrationWriteFailed => 'Calibration write failed';

  @override
  String calibrationUpdated(Object target) {
    return '$target calibration updated';
  }

  @override
  String get calibrationRefreshFailed => 'Calibration refresh failed';

  @override
  String unavailable(Object source) {
    return '$source: unavailable';
  }

  @override
  String reportedMeasured(
    Object source,
    Object de1ReportedValue,
    Object measuredValue,
  ) {
    return '$source: reported $de1ReportedValue, measured $measuredValue';
  }

  @override
  String get temperature => 'Temperature';

  @override
  String get machine => 'Maschine';

  @override
  String get scale => 'Waage';

  @override
  String get decentMachine => 'Decent machine';

  @override
  String get decentScale => 'Decent scale';

  @override
  String get scanningIsTakingLongerThanUsualCheck =>
      'Scanning is taking longer than usual. Check that your devices are powered on and in range.';

  @override
  String get scanningForYourDecentMachineAndScale =>
      'Scanning for your Decent machine and scale...';

  @override
  String foundDevicesStillScanning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Found $count devices. Still scanning...',
      one: 'Found $count device. Still scanning...',
    );
    return '$_temp0';
  }

  @override
  String get scanningForDevices => 'Scanning for devices';

  @override
  String devicesFoundButNotYourPreferredOne(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count devices found, but not your preferred one.',
      one: '$count device found, but not your preferred one.',
    );
    return '$_temp0';
  }

  @override
  String get stillScanning => 'Still scanning...';

  @override
  String get viewFoundDevices => 'View found devices';

  @override
  String get thisIsTakingAWhile => 'This is taking a while...';

  @override
  String get connectingToYourMachine => 'Connecting to your machine...';

  @override
  String get connectingToYourScale => 'Connecting to your scale...';

  @override
  String get connectingToDevice => 'Connecting to device';

  @override
  String get yourPreferredMachineWasntFoundButWe =>
      'Your preferred machine wasn\'t found, but we discovered these:';

  @override
  String get yourPreferredScaleWasntFoundButWe =>
      'Your preferred scale wasn\'t found, but we discovered these:';

  @override
  String get rescan => 'ReScan';

  @override
  String get selectAMachine => 'Select a machine';

  @override
  String get connecting3 => 'Connecting...';

  @override
  String get connectionError => 'Connection Error';

  @override
  String get anUnknownErrorOccurred => 'An unknown error occurred.';

  @override
  String get bluetoothUnavailable => 'Bluetooth unavailable';

  @override
  String get bluetoothIsUnavailableUsbDevicesRemainAvailable =>
      'Bluetooth is unavailable. USB devices remain available.';

  @override
  String get bluetoothUnavailable2 => 'Bluetooth Unavailable';

  @override
  String get tryAgain2 => 'Try Again';

  @override
  String viewFoundDevices2(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'View $count found devices',
      one: 'View $count found device',
    );
    return '$_temp0';
  }

  @override
  String get reStartScan => 'Re-start scan';

  @override
  String get noLogsFound => 'No Logs Found';

  @override
  String get logFileDoesNotExistYet => 'Log file does not exist yet.';

  @override
  String get chooseWhereToSaveLogs => 'Choose where to save logs';

  @override
  String get logsExported => 'Logs Exported';

  @override
  String logsHaveBeenSuccessfullyExportedTo(Object outputFile) {
    return 'Logs have been successfully exported to:\n$outputFile';
  }

  @override
  String get exportFailed => 'Export Failed';

  @override
  String failedToExportLogs(Object error) {
    return 'Failed to export logs: $error';
  }

  @override
  String get theSkinDidNotFinishLoadingWithin =>
      'The skin did not finish loading within 30 seconds.';

  @override
  String get theEmbeddedBrowserDidNotStartWithin =>
      'The embedded browser did not start within 30 seconds.';

  @override
  String get webviewError => 'WebView Error';

  @override
  String get openInBrowser => 'Open in Browser';

  @override
  String get goToDashboard => 'Go to Dashboard';

  @override
  String get dashboardContainsAppSettingsAndSkinSelection =>
      'Dashboard contains app settings and skin selection.';

  @override
  String get swipeInwardFromEitherScreenEdgeTo =>
      'Swipe inward from either screen edge to open it. With button navigation, reveal the navigation bar and tap Back.';

  @override
  String get swipeRightFromTheLeftScreenEdge =>
      'Swipe right from the left screen edge to open it.';

  @override
  String get pressDOrUseViewBackTo =>
      'Press ⌘D or use View → Back to Dashboard to open it.';

  @override
  String get openTheWindowsSystemMenuFromThe =>
      'Open the Windows system menu from the window icon or by right-clicking the title bar, then choose Back to Dashboard.';

  @override
  String get useSystemBackNavigationToOpenIt =>
      'Use system back navigation to open it.';

  @override
  String get aSkinSwitchIsAlreadyInProgress =>
      'A skin switch is already in progress';

  @override
  String skinNotInstalled(Object skinId) {
    return 'Skin not installed: $skinId';
  }

  @override
  String couldNotSwitchToKeptThePrevious(Object skinId) {
    return 'Could not switch to $skinId — kept the previous skin';
  }

  @override
  String couldNotSwitchToAndCouldNot(Object skinId) {
    return 'Could not switch to $skinId and could not restore the previous skin';
  }

  @override
  String switchedToForNowSavingItAs(Object skinId) {
    return 'Switched to $skinId for now — saving it as the default skin failed';
  }

  @override
  String get cameraAccess => 'Camera access';

  @override
  String allowToReceiveImagesFromYourCamera(Object skinName) {
    return 'Allow \"$skinName\" to receive images from your camera?';
  }

  @override
  String get deny => 'Deny';

  @override
  String get allow => 'Allow';

  @override
  String get cameraPermissionCouldNotBeSaved =>
      'Camera permission could not be saved.';

  @override
  String get liveCameraAccess => 'Live camera access';

  @override
  String get ask => 'Ask';

  @override
  String get cameraPermissionCouldNotBeLoaded =>
      'Camera permission could not be loaded.';

  @override
  String failedToRecoverSkinServer(Object error) {
    return 'Failed to recover skin server: $error';
  }

  @override
  String failedToReloadSkin(Object error) {
    return 'Failed to reload skin: $error';
  }

  @override
  String get dontShowAgain => 'Don\'t show again';

  @override
  String failedToLoadSkin(Object error) {
    return 'Failed to load skin: $error';
  }

  @override
  String get webviewNotSupported => 'WebView Not Supported';

  @override
  String yourDeviceHasKnownCompatibilityIssuesWith(Object reason) {
    return 'Your device has known compatibility issues with the embedded web view.\n\n$reason';
  }

  @override
  String get androidVersionTooOld => 'Android Version Too Old';

  @override
  String yourAndroidVersionDoesNotSupportThe(Object reason) {
    return 'Your Android version does not support the required WebView features.\n\n$reason';
  }

  @override
  String get webviewTestFailed => 'WebView Test Failed';

  @override
  String theWebviewCompatibilityTestFailedOnYour(Object reason) {
    return 'The WebView compatibility test failed on your device.\n\n$reason';
  }

  @override
  String get webviewNotAvailable => 'WebView Not Available';

  @override
  String unableToInitializeWebviewOnYourDevice(Object reason) {
    return 'Unable to initialize WebView on your device.\n\n$reason';
  }

  @override
  String get webview2RuntimeMissing => 'WebView2 Runtime Missing';

  @override
  String get microsoftEdgeWebview2RuntimeIsRequiredTo =>
      'Microsoft Edge WebView2 Runtime is required to display the skin on Windows. Install it and restart the app.';

  @override
  String get compatibilityIssue => 'Compatibility Issue';

  @override
  String get youCanUseAnExternalBrowserInstead =>
      'You can use an external browser instead:';

  @override
  String get dashboard => 'Dashboard';

  @override
  String get showAddress => 'Show address';

  @override
  String get installWebview2 => 'Install WebView2';

  @override
  String get retryCompatibilityCheck => 'Retry Compatibility Check';

  @override
  String get ignoreAndLoadAnyway => 'Ignore and load anyway';

  @override
  String unableToOpenBrowserPleaseOpenManually(Object url) {
    return 'Unable to open browser. Please open $url manually.';
  }

  @override
  String errorOpeningBrowser(Object error) {
    return 'Error opening browser: $error';
  }

  @override
  String get checkingDeviceCompatibility => 'Checking device compatibility...';

  @override
  String get reloadingSkin => 'Reloading skin...';

  @override
  String get webInterface => 'Web Interface';

  @override
  String get skinActions => 'Skin actions';

  @override
  String get checkingForSkinUpdates => 'Checking for skin updates';

  @override
  String get installSkin => 'Install skin';

  @override
  String get goToSkin => 'Go to skin';

  @override
  String get activeSkin => 'Aktive Oberfläche';

  @override
  String get chooseAndManageYourSkins => 'Choose and manage your skins';

  @override
  String get skinServerRunning => 'Skin server running';

  @override
  String get skinServerStopped => 'Skin server stopped';

  @override
  String get openInBrowser2 => 'Open in browser';

  @override
  String get stopServer => 'Stop server';

  @override
  String get startServer => 'Start server';

  @override
  String remove(Object skin) {
    return 'Remove $skin';
  }

  @override
  String get liveEditFromFolder => 'Live-edit from folder...';

  @override
  String get saveTheSelectedSkin => 'save the selected skin';

  @override
  String get removeSkin => 'Remove skin?';

  @override
  String removeThisCannotBeUndone(Object skin) {
    return 'Remove \"$skin\"? This cannot be undone.';
  }

  @override
  String get remove2 => 'Entfernen';

  @override
  String get skinRemovedButTheSkinServerCould =>
      'Skin removed, but the skin server could not restart';

  @override
  String failedToRemoveSkin(Object error) {
    return 'Failed to remove skin: $error';
  }

  @override
  String get fullStorageAccessGranted => 'Full storage access granted';

  @override
  String get grantFullStorageAccessToLiveEdit =>
      'Grant full storage access to live-edit skins from external folders without copying.';

  @override
  String get grantStorageAccess => 'Grant Storage Access';

  @override
  String get noDefaultSkinIsSaved => 'no default skin is saved';

  @override
  String isStillTheSavedDefault(Object savedDefault) {
    return '$savedDefault is still the saved default';
  }

  @override
  String butSavingItAsTheDefaultSkin(Object servedMessage, Object savedState) {
    return '$servedMessage, but saving it as the default skin failed; $savedState';
  }

  @override
  String skinServerRestartedWith(Object skin) {
    return 'Skin server restarted with $skin';
  }

  @override
  String failedToRestartSkinServer(Object error) {
    return 'Failed to restart skin server: $error';
  }

  @override
  String get pleaseSelectASkinFirst => 'Please select a skin first';

  @override
  String skinServerStartedWith(Object skin) {
    return 'Skin server started with $skin';
  }

  @override
  String failedToStartSkinServer(Object error) {
    return 'Failed to start skin server: $error';
  }

  @override
  String get customSkinInstalled => 'Custom skin installed';

  @override
  String get customSkinInstalledAndLoaded => 'Custom skin installed and loaded';

  @override
  String get installTheSkin => 'install the skin';

  @override
  String get installFromGithubRelease => 'Install from GitHub Release';

  @override
  String get installFromGithubBranch => 'Install from GitHub Branch';

  @override
  String get repository => 'Repository';

  @override
  String get assetNameOptional => 'Asset name (optional)';

  @override
  String get installationTarget => 'Installation target';

  @override
  String get installAsANewCopy => 'Install as a new copy';

  @override
  String adopt(Object skin, Object id) {
    return 'Adopt $skin ($id)';
  }

  @override
  String get install => 'Install';

  @override
  String get skinInstalledFromGithub => 'Skin installed from GitHub';

  @override
  String liveEditingFrom(Object selectedDirectory) {
    return 'Live-editing from $selectedDirectory';
  }

  @override
  String get indexHtmlNotFoundInSelectedFolder =>
      'index.html not found in selected folder';

  @override
  String get skinUpdatesCompleted => 'Skin updates completed';

  @override
  String get checkForSkinUpdates => 'check for skin updates';

  @override
  String get local => 'Local';

  @override
  String githubRelease2(Object group, Object group2) {
    return 'GitHub release $group/$group2';
  }

  @override
  String githubBranch2(Object group, Object group2, Object group3) {
    return 'GitHub branch $group/$group2@$group3';
  }

  @override
  String url(Object redacted) {
    return 'URL $redacted';
  }

  @override
  String get bundled => 'Bundled';

  @override
  String get userInstalled => 'User-installed';

  @override
  String get shotPublishing => 'Shot publishing';

  @override
  String get noSkinCanPublishShotsWithoutAsking =>
      'No skin can publish shots without asking. Each publication asks for confirmation.';

  @override
  String get theseSkinsCanMakeYourShotsPublic =>
      'These skins can make your shots public on decentespresso.com without asking.';

  @override
  String get revoke => 'Revoke';

  @override
  String get passwordSignInIsNoLongerAvailable =>
      'Password sign-in is no longer available for this account.';

  @override
  String get signInIsTemporarilyUnavailableRestartDecaid =>
      'Sign-in is temporarily unavailable. Restart Decaid and try again.';

  @override
  String get email => 'Email';

  @override
  String get password => 'Passwort';

  @override
  String get login => 'Login';

  @override
  String get signInWithDecent => 'Sign in with Decent';

  @override
  String get decaidCouldNotSecurelySaveYourSign =>
      'Decaid could not securely save your sign-in. Check the app installation.';

  @override
  String get signedInSomePreviousAccountCredentialsCould =>
      'Signed in. Some previous account credentials could not be removed yet, so Decaid retries this the next time it starts.';

  @override
  String get noWebBrowserIsAvailableInstallOr =>
      'No web browser is available. Install or open a browser, then try again.';

  @override
  String get port8721IsUsedByAnotherApp =>
      'Port 8721 is used by another app. Close it, then try again.';

  @override
  String get signInTimedOutTryAgain => 'Sign-in timed out. Try again.';

  @override
  String get signInMayNotHaveCompletedCheck =>
      'Sign-in may not have completed. Check your account before trying again.';

  @override
  String get signInWasCancelledTryAgain => 'Sign-in was cancelled. Try again.';

  @override
  String get signInCouldNotBeCompletedTry =>
      'Sign-in could not be completed. Try again.';

  @override
  String get anotherDecentAccountIsLinkedUnlinkIt =>
      'Another Decent account is linked. Unlink it before signing in again.';

  @override
  String get yourLinkedAccountCouldNotBeVerified =>
      'Your linked account could not be verified, so nothing changed. Try again or unlink the account.';

  @override
  String get loginFailedCheckYourEmailAndPassword =>
      'Login failed. Check your email and password.';

  @override
  String get networkErrorCheckYourConnectionAndTry =>
      'Network error. Check your connection and try again.';

  @override
  String get thisTokenCanInstallReplaceConfigureAnd =>
      'This token can install, replace, configure and remove plugins and skins, and approve new plugin permissions. Anyone who holds it can run code on this device. It is sent unencrypted over HTTP, so use it only on a network you trust.';

  @override
  String get pluginAndSkinManagement => 'plugin and skin management';

  @override
  String get readWrite => 'read + write';

  @override
  String get newApiToken => 'New API token';

  @override
  String get name => 'Name';

  @override
  String get eGMyLaptop => 'e.g. my-laptop';

  @override
  String get managePluginsAndSkins => 'Manage plugins and skins';

  @override
  String get insteadOfAccountProxyAccessExtensionsManage =>
      'Instead of account proxy access (extensions:manage).';

  @override
  String get allowWriteAccess => 'Allow write access';

  @override
  String get permitPostPutThroughTheProxy =>
      'Permit POST/PUT through the proxy.';

  @override
  String get create => 'Create';

  @override
  String get copyYourTokenNow => 'Copy your token now';

  @override
  String get thisIsTheOnlyTimeTheToken =>
      'This is the only time the token is shown. Store it securely.';

  @override
  String get copy => 'Copy';

  @override
  String get done => 'Fertig';

  @override
  String revoke2(Object label) {
    return 'Revoke \"$label\"?';
  }

  @override
  String get clientsUsingThisTokenWillStopWorking =>
      'Clients using this token will stop working.';

  @override
  String get apiAccessTokens => 'API access tokens';

  @override
  String get namedTokensLetScriptsAndExternalTools =>
      'Named tokens let scripts and external tools call the account proxy without seeing your credentials, or manage plugins and skins.';

  @override
  String get noTokensYet => 'No tokens yet.';

  @override
  String get decaidCouldNotConfirmThisAccountWas =>
      'Decaid could not confirm this account was removed from the device. Try again before linking an account.';

  @override
  String get accountUnlinkedFromDecaidSignOutOf =>
      'Account unlinked from Decaid. Sign out of the Decent website in the browser Decaid opened, then return here. Decaid cannot confirm the website sign-out.';

  @override
  String get accountUnlinkedFromDecaidButNoBrowser =>
      'Account unlinked from Decaid, but no browser opened the Decent website sign-out page, so the website may still be signed in.';

  @override
  String get accountUnlinkedFromDecaidYourDecentWebsite =>
      'Account unlinked from Decaid. Your Decent website session has not been changed. You can sign out of the website separately. Your next Decaid sign-in will require fresh authentication.';

  @override
  String get accountUnlinkedFromDecaid => 'Account unlinked from Decaid.';

  @override
  String get retryUnlink => 'Retry unlink';

  @override
  String get signOutOfDecentWebsite => 'Sign out of Decent website';

  @override
  String get accountNeedsSigningInAgain => 'Account needs signing in again';

  @override
  String get unlinkAccount => 'Unlink Account';

  @override
  String get browserSignIn => 'Browser sign-in';

  @override
  String get moveThisAccountToBrowserSignIn =>
      'Move this account to browser sign-in. Signing in for the same account keeps your registered machines. Until then your existing session keeps working.';

  @override
  String get decentAccount2 => 'Decent Account';

  @override
  String get loggedIn => 'Logged In';

  @override
  String get linkYourAccount => 'Link Your Account';

  @override
  String get linkYourDecentEspressoAccountToVerify =>
      'Link your Decent Espresso account to verify your machine serial number and access additional features.';

  @override
  String get shareAppLogsWithDecentSupport =>
      'Share app logs with Decent Support';

  @override
  String get sendsAppLogsFromThePrevious24 =>
      'Sends app logs from the previous 24 hours, then hourly, to help us fix problems and improve our machines. Includes your machine\'s serial number, model, voltage setting, and warm-up times. Sharing stops automatically after 7 days.';

  @override
  String get supportLogs => 'Support logs';

  @override
  String get uploading => 'Uploading';

  @override
  String get uploadNow => 'Upload now';

  @override
  String get publishShot => 'Publish shot?';

  @override
  String wantsToMakeAShotPublicOn(Object skinLabel) {
    return '$skinLabel wants to make a shot public on decentespresso.com.';
  }

  @override
  String get alwaysAllow => 'Always allow';

  @override
  String get publish => 'Publish';

  @override
  String machineShot(Object serial, Object shotId) {
    return 'Machine $serial, shot $shotId';
  }

  @override
  String get anyoneWithTheLinkWillBeAble =>
      'Anyone with the link will be able to view this shot.';

  @override
  String alwaysAllowLetsPublishFutureShotsWithout(Object skinLabel) {
    return '\"Always allow\" lets $skinLabel publish future shots without asking. You can revoke this on the Account page.';
  }

  @override
  String get decentAccountAccess => 'Decent account access';

  @override
  String wantsToUseYourLinkedDecentAccount(Object callerLabel) {
    return '$callerLabel wants to use your linked Decent account.';
  }

  @override
  String get thisRequestMayComeFromAnotherDevice =>
      'This request may come from another device on your local network.';

  @override
  String get logLevel => 'Protokollierungsstufe';

  @override
  String get warning => 'Warning';

  @override
  String get info => 'Info';

  @override
  String get fine => 'Fine';

  @override
  String get finest => 'Finest';

  @override
  String get pluginDispatchTiming => 'Plugin dispatch timing';

  @override
  String get sharesTimingStatisticsViaTheLocalApi =>
      'Shares timing statistics via the local API until disabled or restarted.';

  @override
  String get gatewayMode => 'Gateway-Modus';

  @override
  String get skinCompositionDiagnostic => 'Skin composition (diagnostic)';

  @override
  String get hcDefault => 'HC (default)';

  @override
  String get tlhcHcFallback => 'TLHC (HC fallback)';

  @override
  String get compositionSettingCouldNotBeSaved =>
      'Composition setting could not be saved.';

  @override
  String get experimentalFeatures => 'Experimental Features';

  @override
  String get smartStepAdvance => 'Smart Step Advance';

  @override
  String get whenAProfileStepHasBothA =>
      'When a profile step has both a weight and firmware exit condition, defer the weight-based advance to avoid racing the DE1 and skipping a step. Disable if you experience unexpected step behavior.';

  @override
  String get useMtuValueOf517 => 'Use MTU value of 517';

  @override
  String get willTryToNegotiateALargerMtu =>
      'Will try to negotiate a larger MTU value for Bluetooth connections. ';

  @override
  String get firmware2 => 'Firmware';

  @override
  String get simulatedDevices => 'Simulated Devices';

  @override
  String get mockDe1GhcOn => 'Mock DE1: GHC on';

  @override
  String get simulatedWebviews => 'Simulated WebViews';

  @override
  String get simulatedDevice => 'Simulated Device';

  @override
  String get nativeWebview => 'Native WebView';

  @override
  String get debugView => 'Debug view';

  @override
  String get exitDecaid => 'Exit Decaid';

  @override
  String get resetOnboarding => 'Reset onboarding';

  @override
  String get runTheSetupScreensAgainOnThe =>
      'Run the setup screens again on the next cold launch. Your account, consent, plugins, devices, skins and data are kept.';

  @override
  String get resetOnboarding2 => 'Reset onboarding?';

  @override
  String get setupScreensWillRunOnTheNext =>
      'Setup screens will run on the next cold launch of Decaid. Your account, consent choices, plugins, devices, skins, profiles and data are kept, and this session keeps running until you close the app.';

  @override
  String get couldNotSaveTheOnboardingResetTry =>
      'Could not save the onboarding reset. Try again.';

  @override
  String get setupScreensWillRunOnTheNext2 =>
      'Setup screens will run on the next cold launch.';

  @override
  String get resizeTheWindowAndSpoofViewportTouch =>
      'Resize the window and spoof viewport/touch APIs to preview skins as they appear on Decent tablets.';

  @override
  String get useThisMachinesRealWebviewNoSpoofing =>
      'Use this machine\'s real WebView, no spoofing.';

  @override
  String get full => 'Full';

  @override
  String get tracking => 'Tracking';

  @override
  String get controlHowExternalSkinsInteractWithThe =>
      'Control how external skins interact with the machine';

  @override
  String get learnMore => 'Learn more';

  @override
  String get externalSkinsControlTheMachineThisApp =>
      'External skins control the machine. This app adds weight tracking and stops the shot at your target. (Used by most skins.)';

  @override
  String get externalSkinsFullyControlTheMachineIncluding =>
      'External skins fully control the machine, including stopping the shot. This app only displays status.';

  @override
  String get thisAppControlsTheMachineDirectlyExternal =>
      'This app controls the machine directly. External skins can\'t. (Legacy.)';

  @override
  String get dataManagement => 'Data Management';

  @override
  String get exportBackup => 'Export & Backup';

  @override
  String get createBackupsOfYourDataOrExport =>
      'Create backups of your data or export specific items';

  @override
  String get exportFullBackup => 'Export Full Backup';

  @override
  String get exportShots => 'Export Shots';

  @override
  String get importRestore => 'Import & Restore';

  @override
  String get restoreDataFromAPreviousBackup =>
      'Restore data from a previous backup';

  @override
  String get importFullBackup => 'Import Full Backup';

  @override
  String get importShotsJson => 'Import Shots (JSON)';

  @override
  String get useImportShotsJsonForLegacyShot =>
      'Use \"Import Shots (JSON)\" for legacy shot exports — single JSON files or arrays of shot records.';

  @override
  String get privacyFeedback => 'Privacy & Feedback';

  @override
  String get controlDataSharingAndSendFeedback =>
      'Control data sharing and send feedback';

  @override
  String get anonymousCrashReporting => 'Anonymous crash reporting';

  @override
  String get shareAnonymizedCrashReportsAndDiagnosticsTo =>
      'Share anonymized crash reports and diagnostics to help fix connectivity issues';

  @override
  String get preparingFullBackup => 'Preparing full backup...';

  @override
  String get backupShared => 'Backup shared';

  @override
  String get fullBackupExportedSuccessfully =>
      'Full backup exported successfully';

  @override
  String failedToExportFullBackup(Object value) {
    return 'Failed to export full backup: $value';
  }

  @override
  String get saveTheBackupToThisDeviceOr =>
      'Save the backup to this device or share it with another app';

  @override
  String get share => 'Share…';

  @override
  String get saveToDevice => 'Save to device';

  @override
  String get chooseWhereToSaveBackup => 'Choose where to save backup';

  @override
  String get preparingLogs => 'Preparing logs...';

  @override
  String get noLogFilesFound => 'No log files found';

  @override
  String get logsExportedSuccessfully => 'Logs exported successfully';

  @override
  String get preparingShotsExport => 'Preparing shots export...';

  @override
  String failedToExportShots(Object error) {
    return 'Failed to export shots: $error';
  }

  @override
  String get chooseWhereToSaveShots => 'Choose where to save shots';

  @override
  String get shotsExportedSuccessfully => 'Shots exported successfully';

  @override
  String get importBackup => 'Import Backup';

  @override
  String get chooseHowToHandleDataThatAlready =>
      'Choose how to handle data that already exists';

  @override
  String get skipExisting => 'Skip existing';

  @override
  String get overwriteExisting => 'Overwrite existing';

  @override
  String get importingBackup => 'Importing backup...';

  @override
  String failedToImportBackup(Object error) {
    return 'Failed to import backup: $error';
  }

  @override
  String get selectShotsJsonFile => 'Select shots JSON file';

  @override
  String get failedToAccessFile => 'Failed to access file';

  @override
  String get importingShots => 'Importing shots...';

  @override
  String successfullyImportedShots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Successfully imported $count shots',
      one: 'Successfully imported $count shot',
    );
    return '$_temp0';
  }

  @override
  String importFailed(Object error) {
    return 'Import failed: $error';
  }

  @override
  String get copyingFiles2 => 'Copying files...';

  @override
  String get selectTheDe1appFolder => 'Select the De1App folder';

  @override
  String scanFailed(Object error) {
    return 'Scan failed: $error';
  }

  @override
  String get noDe1appDataFoundInThisFolder =>
      'No De1App data found in this folder';

  @override
  String get importing => 'Importing...';

  @override
  String get pleaseWait => 'Please wait...';

  @override
  String importedSkipped(Object key, Object imported, Object skipped) {
    return '$key: $imported imported, $skipped skipped';
  }

  @override
  String error2(Object error) {
    return '  Error: $error';
  }

  @override
  String warning2(Object warning) {
    return '  Warning: $warning';
  }

  @override
  String get gotIt => 'Got it';

  @override
  String get useGatewayModeWhenYouDriveThe =>
      'Use gateway mode when you drive the machine from an external skin — a web dashboard, browser, or another tablet.';

  @override
  String get mon => 'Mon';

  @override
  String get tue => 'Tue';

  @override
  String get wed => 'Wed';

  @override
  String get thu => 'Thu';

  @override
  String get fri => 'Fri';

  @override
  String get sat => 'Sat';

  @override
  String get sun => 'Sun';

  @override
  String get enterANumberOfMinutes => 'Enter a number of minutes';

  @override
  String get autoSleepWake => 'Auto sleep & wake';

  @override
  String get letTheMachineSleepWhenIdleAnd =>
      'Let the machine sleep when idle and wake on a schedule.';

  @override
  String get putTheMachineToSleepAfterA =>
      'Put the machine to sleep after a period of inactivity (0 = disabled). The timer resets whenever the machine is used.';

  @override
  String get setLabel => 'Set';

  @override
  String get wakeSchedule => 'Wake schedule';

  @override
  String get scheduleTimesForTheMachineToAutomatically =>
      'Schedule times for the machine to automatically wake up. Useful for having the machine ready when you start your day.';

  @override
  String keepingAwakeUntil(Object context) {
    return 'Keeping awake until $context';
  }

  @override
  String get addSchedule => 'Zeitplan hinzufügen';

  @override
  String get everyDay => 'Every day';

  @override
  String get keepAwakeFor => 'Keep awake for';

  @override
  String get maximumIs720Minutes12Hours => 'Maximum is 720 minutes (12 hours)';

  @override
  String get howLongToKeepTheMachineOn =>
      'How long to keep the machine on after waking up, even if nobody uses it. After this time, the regular timeout decides when it goes to sleep.';

  @override
  String get tapToSelectSpecificDays => 'Tap to select specific days';

  @override
  String get displayOff => 'Bildschirm aus';

  @override
  String get manualControlOnlyNoAutomaticPowerManagement =>
      'Manual control only, no automatic power management';

  @override
  String get turnOffScaleDisplayWhenMachineSleeps =>
      'Turn off scale display when machine sleeps';

  @override
  String get disconnectScaleCompletelyWhenMachineSleeps =>
      'Disconnect scale completely when machine sleeps';

  @override
  String get theSelectedFileDoesNotAppearTo =>
      'The selected file does not appear to be a normal Decaid backup. If it is De1App data, extract the archive, use Import from De1App, and select the de1plus folder.';

  @override
  String theServerReturnedStatus(Object statusCode) {
    return 'The server returned status $statusCode.';
  }

  @override
  String get importPartiallyComplete => 'Import Partially Complete';

  @override
  String get importCompletedWithErrors => 'Import Completed with Errors';

  @override
  String get updateAvailable => 'Update Available';

  @override
  String version2(Object version) {
    return 'Version $version';
  }

  @override
  String currentVersion(Object currentVersion) {
    return 'Current version: $currentVersion';
  }

  @override
  String get preRelease => 'Pre-release';

  @override
  String get whatsNew => 'What\'s new';

  @override
  String get thisUpdateIsNoLongerAvailable =>
      'This update is no longer available.';

  @override
  String get installationIsNotAuthorizedAllowDecaidTo =>
      'Installation is not authorized. Allow Decaid to install apps, then retry.';

  @override
  String get downloadingUpdate => 'Downloading update…';

  @override
  String downloadingUpdate2(Object progress) {
    return 'Downloading update… $progress%';
  }

  @override
  String get installingUpdate => 'Installing update...';

  @override
  String get updateInstallationStartedFollowTheOnScreen =>
      'Update installation started. Follow the on-screen prompts.';

  @override
  String get download => 'Herunterladen';

  @override
  String get downloadTheAppUpdate => 'download the app update';

  @override
  String get updateInstallationStartedPleaseFollowTheOn =>
      'Update installation started. Please follow the on-screen prompts.';

  @override
  String get installTheAppUpdate => 'install the app update';

  @override
  String update(Object version) {
    return 'Update $version';
  }

  @override
  String get installingUpdate2 => 'Installing update…';

  @override
  String get copyright20252026DecentEspresso =>
      'Copyright © 2025-2026 Decent Espresso';

  @override
  String get checkForAppUpdates => 'check for app updates';

  @override
  String get downloadTheSkins => 'download the skins';

  @override
  String get chargingMode => 'Lademodus';

  @override
  String get smartChargingManagesTheBatteryLevelTo =>
      'Smart charging manages the battery level to extend its lifespan. Instead of always charging to 100%, it keeps the battery within a target range.';

  @override
  String get maximizeBatteryLifespan4555 =>
      'Maximize battery lifespan (45–55%)';

  @override
  String get balanced4080 => 'Balanced (40–80%)';

  @override
  String get alwaysReady8095 => 'Always ready (80–95%)';

  @override
  String get overnightCharging => 'Overnight charging';

  @override
  String get topUpBeforeBedtimeThenPauseCharging =>
      'Top up before bedtime, then pause charging overnight to reduce battery wear.';

  @override
  String get bedtime => 'Bedtime';

  @override
  String get wakeUpTime => 'Wake-up time';

  @override
  String get n2HoursBeforeSleepHoverAt80 =>
      '2 hours before sleep: hover at 80%. 30 minutes before sleep: charge to 95%. Sleep to morning: no charging.';

  @override
  String get lowBatteryProtection => 'Low battery protection';

  @override
  String get ifTheBatteryDropsTo15Or =>
      'If the battery drops to 15% or lower, charging turns on automatically — whatever the settings above say.';

  @override
  String theNoChargeWindowIsHoursThe(Object hours) {
    return 'The no-charge window is $hours hours. The tablet battery may drain significantly during this period.';
  }

  @override
  String get theTabletWillChargeNormallyWheneverConnected =>
      'The tablet will charge normally whenever connected to power. No battery management is applied.';

  @override
  String get bestForBatteryLifespanKeepsTheBattery =>
      'Best for battery lifespan. Keeps the battery between 45% and 55%, minimizing wear from deep cycles.';

  @override
  String get aGoodBalanceBetweenBatteryHealthAnd =>
      'A good balance between battery health and availability. Charges up to 80% and stops until it drops to 40%.';

  @override
  String get keepsTheBatteryToppedUpBetween80 =>
      'Keeps the battery topped up between 80% and 95%. Best when the tablet needs to be ready to unplug at any time.';

  @override
  String get enterAGithubPersonalAccessTokenBefore =>
      'Enter a GitHub personal access token before saving.';

  @override
  String get pastedTokenNotSaved => 'Pasted token (not saved)';

  @override
  String get savedToken => 'Saved token';

  @override
  String get couldNotTestTokenTryAgain => 'Could not test token. Try again.';

  @override
  String get checkingSecureStorage => 'Checking secure storage…';

  @override
  String get storedTokenCannotBeRead => 'Stored token cannot be read';

  @override
  String get unknownStorageUnavailable => 'Unknown (storage unavailable)';

  @override
  String get configured => 'Configured';

  @override
  String get notConfigured => 'Not configured';

  @override
  String get githubPersonalAccessToken => 'GitHub personal access token';

  @override
  String get optionalStoredSecurelyOnThisDeviceAnd =>
      'Optional. Stored securely on this device and used for all Decaid GitHub API requests. Feedback issues and attachment gists will be attributed to the token owner.';

  @override
  String status(Object status) {
    return 'Status: $status';
  }

  @override
  String get personalAccessToken => 'Personal access token';

  @override
  String get pasteATokenItWillNotBe =>
      'Paste a token; it will not be shown again';

  @override
  String get replace => 'Replace';

  @override
  String get save => 'Speichern';

  @override
  String get testingToken => 'Testing token...';

  @override
  String get testToken => 'Test token';

  @override
  String get forDecaidFeedbackCreateAPersonalAccess =>
      'For Decaid feedback, create a personal access token (classic) with public_repo for public issues, plus gist only for logs/screenshots. The broader repo scope also works but grants private-repository access and is not needed for Decaid. GitHub limits fine-grained token writes to public organization repositories when you are not a member. Such tokens can authenticate and read metadata, but are not generally suitable for external contributors creating Decaid issues. A token is optional for public app, skin and plugin update checks. Feedback is posted as your GitHub account. Set an expiry and keep your token private.';

  @override
  String get createClassicToken => 'Create classic token';

  @override
  String get tokenDocumentation => 'Token documentation';

  @override
  String versionIsAvailable(Object version) {
    return 'Version $version is available';
  }

  @override
  String get couldNotCheckForUpdates => 'Could not check for updates';

  @override
  String get pluginActions => 'Plugin actions';

  @override
  String get checkingForPluginUpdates => 'Checking for plugin updates';

  @override
  String get installPlugin => 'Install plugin';

  @override
  String get refreshPlugins => 'Refresh plugins';

  @override
  String get pluginsUnavailable => 'Plugins unavailable';

  @override
  String get noPluginsInstalled => 'No plugins installed';

  @override
  String byV(Object author, Object version) {
    return 'by $author • v$version';
  }

  @override
  String get unload => 'Unload';

  @override
  String get load => 'Load';

  @override
  String get reload => 'Reload';

  @override
  String get permissions2 => 'Permissions:';

  @override
  String get pluginWillAutoLoadOnStartup => 'Plugin will auto-load on startup';

  @override
  String get pluginWillNotAutoLoadOnStartup =>
      'Plugin will not auto-load on startup';

  @override
  String failedToSetAutoLoad(Object error) {
    return 'Failed to set auto-load: $error';
  }

  @override
  String get autoLoadOnStartup => 'Auto-load on startup';

  @override
  String mayNowControlTheMachine(Object plugin) {
    return '$plugin may now control the machine';
  }

  @override
  String canNoLongerControlTheMachine(Object plugin) {
    return '$plugin can no longer control the machine';
  }

  @override
  String failedToChangeMachineControl(Object error) {
    return 'Failed to change machine control: $error';
  }

  @override
  String get allowMachineControlStartStopShotsChange =>
      'Allow machine control (start/stop shots, change machine settings and calibration)';

  @override
  String get pluginLoadedSuccessfully => 'Plugin loaded successfully';

  @override
  String get pluginUnloaded => 'Plugin unloaded';

  @override
  String get pluginReloaded => 'Plugin reloaded';

  @override
  String failedToPlugin(Object action, Object error) {
    return 'Failed to $action plugin: $error';
  }

  @override
  String githubRelease3(Object repo, Object releaseTag) {
    return 'GitHub release $repo @ $releaseTag';
  }

  @override
  String githubBranch3(Object repo, Object branch, Object commit) {
    return 'GitHub branch $repo@$branch ($commit)';
  }

  @override
  String get localZipSnapshot => 'Local ZIP snapshot';

  @override
  String get localFolderSnapshot => 'Local folder snapshot';

  @override
  String get localSourceWrite => 'Local source write';

  @override
  String checked(Object checked) {
    return ' • checked $checked';
  }

  @override
  String lastUpdateFailed(Object lastError) {
    return 'Last update failed: $lastError';
  }

  @override
  String updateToIsUnavailable(Object version, Object value) {
    return 'Update to $version is unavailable: $value';
  }

  @override
  String bundledUpdateToIsUnavailable(Object bundledVersion, Object update) {
    return 'Bundled update to $bundledVersion is unavailable: $update';
  }

  @override
  String updateToNeedsApproval(Object version, Object pending) {
    return 'Update to $version needs approval: $pending';
  }

  @override
  String get review => 'Review';

  @override
  String updateTo(Object plugin, Object version) {
    return 'Update $plugin to $version?';
  }

  @override
  String get thisUpdateRequestsNewPermissions =>
      'This update requests new permissions:';

  @override
  String currentPermissions(Object wireName) {
    return 'Current permissions: $wireName';
  }

  @override
  String get approveAndUpdate => 'Approve and update';

  @override
  String get pluginUpdated => 'Plugin updated';

  @override
  String get updateThePlugin => 'update the plugin';

  @override
  String get pluginUpdateCheckDone => 'Plugin update check done';

  @override
  String get checkForPluginUpdates => 'check for plugin updates';

  @override
  String get pluginInstalled => 'Plugin installed';

  @override
  String get installThePlugin => 'install the plugin';

  @override
  String get pluginInstalledSuccessfully => 'Plugin installed successfully';

  @override
  String allowToManagePluginsAndSkins(Object candidate) {
    return 'Allow $candidate to manage plugins and skins?';
  }

  @override
  String get allowAndInstall => 'Allow and install';

  @override
  String removedSettings(Object removed) {
    return 'Removed settings: $removed';
  }

  @override
  String replaceWith(Object installed, Object version, Object version2) {
    return 'Replace $installed $version with $version2?';
  }

  @override
  String get thisVersionComesFromADifferentSource =>
      'This version comes from a different source than the installed one.';

  @override
  String get itRequestsNewPermissions => 'It requests new permissions:';

  @override
  String get theInstalledManifestCannotBeReadRepair =>
      'The installed manifest cannot be read. Repair it or clear all settings, including passwords, to replace this plugin.';

  @override
  String get replaceAndClearAllSettings => 'Replace and clear all settings';

  @override
  String clearPasswords(Object approve) {
    return '$approve, clear passwords';
  }

  @override
  String keepPasswords(Object approve) {
    return '$approve, keep passwords';
  }

  @override
  String get removePlugin => 'Remove Plugin';

  @override
  String areYouSureYouWantToRemove(Object pluginId) {
    return 'Are you sure you want to remove plugin \"$pluginId\"?';
  }

  @override
  String get pluginRemovedSuccessfully => 'Plugin removed successfully';

  @override
  String get removeThePlugin => 'remove the plugin';

  @override
  String get thisPluginHasNoConfigurableSettings =>
      'This plugin has no configurable settings';

  @override
  String settings2(Object manifest) {
    return '$manifest Settings';
  }

  @override
  String get valueSaved => 'Value saved';

  @override
  String get enterSecureValue => 'Enter secure value...';

  @override
  String get clearSavedValue => 'Clear saved value';

  @override
  String get enabled => 'Aktiviert';

  @override
  String get enterANumber => 'Enter a number...';

  @override
  String get selectAValue => 'Select a value...';

  @override
  String get enterValue => 'Enter value...';

  @override
  String defaultLabel(Object defaultValue) {
    return 'Default: $defaultValue';
  }

  @override
  String get settingsSaved => 'Settings saved';

  @override
  String failedToSaveSettings(Object error) {
    return 'Failed to save settings: $error';
  }

  @override
  String get checkingAccountStatus => 'Checking account status';

  @override
  String get accountStatusUnavailable => 'Account status unavailable';

  @override
  String get notLoggedIn => 'Not Logged In';

  @override
  String get accountSettings => 'Account settings';

  @override
  String get thePluginHoldsStoredPasswordsOrTokens =>
      'The plugin holds stored passwords or tokens. Keep them for the new version, or clear them and set the plugin up again.';

  @override
  String get manageExtensionsLetsThisPluginInstallReplace =>
      'manage.extensions lets this plugin install, replace, configure and remove plugins and skins on this device, including on instruction from a remote server, and approve new permissions for any plugin, itself included. Allow it only for a plugin you trust completely.';

  @override
  String get enterUpTo32HostNamesSuch =>
      'Enter up to 32 host names, such as decent.lan.';

  @override
  String get allowedHostNamesSaved => 'Allowed host names saved.';

  @override
  String get couldNotSaveTheHostNames => 'Could not save the host names.';

  @override
  String get couldNotSaveTheSecuritySettingTry =>
      'Could not save the security setting. Try again.';

  @override
  String get protectedModeOn => 'Protected mode (ON)';

  @override
  String get compatibilityModeOff => 'Compatibility mode (OFF)';

  @override
  String get requireAuthorizationForExtensionManagement =>
      'Require authorization for extension management';

  @override
  String get requireAnExtensionsManageApiTokenOr =>
      'Require an extensions:manage API token, or an approved plugin grant, before extensions and extension settings can be changed.';

  @override
  String get anyoneCanManageExtensions => 'Anyone can manage extensions';

  @override
  String get whileProtectionIsOffAnyoneWhoCan =>
      'While protection is off, anyone who can reach the management API on this device\'s network, or a plugin that is allowed to call it, can install, modify, approve and remove extensions, approve permission escalations and change extension settings.';

  @override
  String get compatibilityModeKeepsHomeAssistantMcpClients =>
      'Compatibility mode keeps Home Assistant, MCP clients, skins and other existing integrations working without tokens. It is a compatibility tradeoff, not a security guarantee.';

  @override
  String get upgradeNotice => 'Upgrade notice';

  @override
  String get decaid093RemovesTheAlways =>
      'Decaid 0.9.3 removes the always-on extension-management protection that shipped in 0.9.2, for both new and existing installations. Fleet and café operators should turn this setting on and apply network restrictions.';

  @override
  String get whatProtectedModeCovers => 'What protected mode covers';

  @override
  String get installingUpdatingRemovingApprovingPermissionEscalationsAnd =>
      'Installing, updating, removing, approving permission escalations and changing extension settings all require a valid extensions:manage API token or an approved plugin grant.';

  @override
  String get theSameTokenIsRequiredForRaw =>
      'The same token is required for raw machine access, firmware updates, calibration, advanced machine settings and machine settings reset over the API, so skins cannot use those screens while protection is on.';

  @override
  String get tokensAreBearerCredentialsSentOverPlain =>
      'Tokens are bearer credentials sent over plain HTTP on port 8080, so anyone on the same network can observe them; HTTPS for the web server is proposed in #925. Other REST and WebSocket APIs are not covered by this setting, and optional full API authentication is tracked in #1135.';

  @override
  String get allowedHostNames => 'Allowed host names';

  @override
  String get theApiAndSkinsAnswerTheDevice =>
      'The API and skins answer the device IP address, localhost, .local names and this device\'s own name. Add other names here, for example a router DNS name or a reverse proxy upstream name. Adding a name also trusts browser pages on the device’s skin, API and docs ports to call the API using the same host name. Only add names that you control.';

  @override
  String get saveHostNames => 'Save host names';

  @override
  String get apiTokens => 'API tokens';

  @override
  String get createAndRevokeExtensionsManageTokens =>
      'Create and revoke extensions:manage tokens';

  @override
  String get cafAndCommercialDeviceProvisioning =>
      'Café and commercial device provisioning';

  @override
  String get securingATabletOnASharedOr =>
      'Securing a tablet on a shared or commercial network';

  @override
  String get autoConnectMachine => 'Auto-connect Machine';

  @override
  String get autoConnectScale => 'Auto-connect Scale';

  @override
  String get unableToSaveScalePreference => 'Unable to save scale preference.';

  @override
  String get autoConnectGrinder => 'Auto-connect Grinder';

  @override
  String get otherDeviceSettings => 'Other device settings';

  @override
  String get noAutoConnect => 'No auto-connect';

  @override
  String get noUsbSerialNumber => 'No USB serial number';

  @override
  String noCurrentlyKnownConnectToDevicesFirst(Object emptyLabel) {
    return 'No $emptyLabel currently known. Connect to devices first, then return here to set a preference.';
  }

  @override
  String batteryDeviceReported(Object batteryLevel) {
    return 'Battery: $batteryLevel% (device-reported)';
  }

  @override
  String get deviceSettings => 'Device settings';

  @override
  String get unableToOpenDeviceSettings => 'Unable to open device settings.';

  @override
  String get preferenceSavedTakesEffectOnNextApp =>
      'Preference saved. Takes effect on next app start.';

  @override
  String get looksUpThePublishedDe1StableFirmware =>
      'Looks up the published DE1 stable firmware release. It does not read your machine and it cannot install firmware.';

  @override
  String get checkingForPublishedFirmware2 => 'Checking for published firmware';

  @override
  String get checkingForPublishedFirmware3 =>
      'Checking for published firmware...';

  @override
  String publishedRelease(Object releaseVersion) {
    return 'Published release $releaseVersion';
  }

  @override
  String get thisCheckDoesNotTellYouWhat =>
      'This check does not tell you what firmware is installed on your machine.';

  @override
  String get noFirmwarePublishedForDe1Stable =>
      'No firmware published for DE1 stable.';

  @override
  String get previouslyObservedNoFirmwarePublished =>
      'Previously observed: no firmware published';

  @override
  String previouslyObservedRelease(Object releaseVersion) {
    return 'Previously observed: release $releaseVersion';
  }

  @override
  String checked2(Object checkedAt) {
    return 'Checked $checkedAt';
  }

  @override
  String get thisEarlierResultIsNotCurrent =>
      'This earlier result is not current.';

  @override
  String utc(
    Object year,
    Object month,
    Object day,
    Object hour,
    Object minute,
  ) {
    return '$year-$month-$day $hour:$minute UTC';
  }

  @override
  String get yourDe1IsRunningFirmwareOlderThan =>
      'Your DE1 is running firmware older than 1337. Older firmware can occasionally skip the first profile step, and the bundled profiles no longer include the workaround. Update your DE1 to firmware 1358 or newer.';

  @override
  String get savedNotificationsCouldNotBeLoadedStored =>
      'Saved notifications could not be loaded. Stored data was preserved.';

  @override
  String get notificationsCouldNotBeSavedPleaseTry =>
      'Notifications could not be saved. Please try again.';

  @override
  String get couldNotOpenNotificationAction =>
      'Could not open notification action';

  @override
  String get yourDecentAccountUsesPasswordSignIn =>
      'Your Decent account uses password sign-in. Switch to browser sign-in with your preferred method on the Decent website, without keeping your password in Decaid. Your current login keeps working until you switch.';

  @override
  String get updateSignIn => 'Update sign-in';

  @override
  String updateAvailable2(Object version) {
    return 'Update available: $version';
  }

  @override
  String get couldNotCheckForUpdatesPleaseTry =>
      'Could not check for updates. Please try again.';

  @override
  String get checking2 => 'Checking...';

  @override
  String get closeNotificationList => 'Close notification list';

  @override
  String get goToNotificationCenter => 'Go to notification center';

  @override
  String get noNotifications => 'No notifications';

  @override
  String get awaitingConfirmation => 'Awaiting confirmation';

  @override
  String notificationsUnread(Object count) {
    return 'Notifications ($count unread)';
  }

  @override
  String get signInUnderDecentAccountToSend =>
      'Sign in under Decent Account to send feedback.';

  @override
  String get sendFeedback2 => 'Feedback senden';

  @override
  String get pleaseEnterADescription => 'Please enter a description.';

  @override
  String get saveFeedbackReport => 'Save Feedback Report';

  @override
  String reportSavedTo(Object result) {
    return 'Report saved to: $result';
  }

  @override
  String failedToExportReport(Object error) {
    return 'Failed to export report: $error';
  }

  @override
  String get youMustBeLoggedInToYour =>
      'You must be logged in to your Decent account to submit feedback. Sign in under Decent Account. Feedback will be submitted as a public GitHub issue. Decent Support receives the issue link. Only the support message ID, when available, is added to the public issue.';

  @override
  String get type => 'Art';

  @override
  String get selectType => 'Select type...';

  @override
  String get description => 'Beschreibung';

  @override
  String get describeYourFeedback => 'Describe your feedback...';

  @override
  String get includeApplicationLogs => 'Include application logs';

  @override
  String get logsWillBeUploadedAsAPrivate =>
      'Logs will be uploaded as a private Gist';

  @override
  String get includeSystemInformation => 'Include system information';

  @override
  String get appVersionPlatformAndOsVersion =>
      'App version, platform, and OS version';

  @override
  String screenshots(Object count, Object maxScreenshots) {
    return 'Screenshots ($count/$maxScreenshots)';
  }

  @override
  String get attach => 'Attach';

  @override
  String get exportAsHtmlInstead => 'Export as HTML instead';

  @override
  String get feedbackSubmitted => 'Feedback submitted!';

  @override
  String issue(Object issueNumber) {
    return 'Issue #$issueNumber';
  }

  @override
  String get viewOnGithub => 'View on GitHub';

  @override
  String get submit => 'Absenden';

  @override
  String unableToSkipStep(Object error) {
    return 'Unable to skip step: $error';
  }

  @override
  String timeS(Object shotStartTime) {
    return 'Time: ${shotStartTime}s';
  }

  @override
  String gt(Object groupTemperature) {
    return 'GT: $groupTemperature℃';
  }

  @override
  String wfGS(Object weightFlow) {
    return 'WF: ${weightFlow}g/s';
  }

  @override
  String get preheat => 'Preheat';

  @override
  String get unknown => 'Unknown';

  @override
  String step(Object lastFrame) {
    return 'Step $lastFrame';
  }

  @override
  String freqMs(Object difference) {
    return 'Freq: ${difference}ms';
  }

  @override
  String profile(Object title) {
    return 'Profile: $title';
  }

  @override
  String targetWeightG(Object targetYield) {
    return 'Target weight: ${targetYield}g';
  }

  @override
  String get stopShot => 'Stop Shot';

  @override
  String get skipStep => 'Skip Step';

  @override
  String step2(Object step) {
    return 'Step: $step';
  }

  @override
  String get failedToExtendSteamDuration => 'Failed to extend steam duration';

  @override
  String st(Object steamTemperature) {
    return 'ST: $steamTemperature℃';
  }

  @override
  String get stopSteam => 'Stop Steam';

  @override
  String remainingSeconds(Object remainingTime) {
    return 'Remaining: $remainingTime seconds';
  }

  @override
  String steamFlowMlS(Object steamFlow) {
    return 'Steam Flow: $steamFlow ml/s';
  }

  @override
  String failedToRetireStaleMachine(Object machine) {
    return 'Failed to retire stale machine $machine.';
  }

  @override
  String failedToRetireStaleScale(Object scale) {
    return 'Failed to retire stale scale $scale.';
  }

  @override
  String attachedMachineFailedToConnect(Object id) {
    return 'Attached machine $id failed to connect.';
  }

  @override
  String get makeSureTheMachineIsPoweredOn =>
      'Make sure the machine is powered on and the USB cable is seated, then try again.';

  @override
  String get bluetoothIsTurnedOff => 'Bluetooth is turned off.';

  @override
  String get turnBluetoothOnToScanForBluetooth =>
      'Turn Bluetooth on to scan for Bluetooth devices.';

  @override
  String get bluetoothPermissionWasDenied => 'Bluetooth permission was denied.';

  @override
  String get goToSettingsPrivacySecurityBluetoothAnd =>
      'Go to Settings > Privacy & Security > Bluetooth and enable permission for Decaid.';

  @override
  String machineDidNotRespondWithinS(Object machine, Object connectTimeout) {
    return 'Machine $machine did not respond within ${connectTimeout}s.';
  }

  @override
  String machineFailedToConnect(Object machine) {
    return 'Machine $machine failed to connect.';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower =>
      'Try again. If the problem persists, power-cycle the machine.';

  @override
  String get makeSureTheDe1IsPoweredOn =>
      'Make sure the DE1 is powered on and in range, then retry.';

  @override
  String scaleDidNotRespondWithinS(Object scale, Object connectTimeout) {
    return 'Scale $scale did not respond within ${connectTimeout}s.';
  }

  @override
  String scaleFailedToConnect(Object scale) {
    return 'Scale $scale failed to connect.';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower2 =>
      'Try again. If the problem persists, power-cycle the scale.';

  @override
  String get wakeTheScaleAndTryAgainIf =>
      'Wake the scale and try again. If the problem persists, toggle Bluetooth off and on.';

  @override
  String get machineDisconnectedUnexpectedly =>
      'Machine disconnected unexpectedly.';

  @override
  String get checkTheMachineIsPoweredOnAnd =>
      'Check the machine is powered on and in range, then reconnect.';

  @override
  String get scaleDisconnectedUnexpectedly =>
      'Scale disconnected unexpectedly.';

  @override
  String get theScaleMayHavePoweredOffOr =>
      'The scale may have powered off or moved out of range. Wake the scale and reconnect.';

  @override
  String get failedToStartBluetoothScan => 'Failed to start Bluetooth scan.';

  @override
  String get grantBluetoothPermissionInSystemSettingsAnd =>
      'Grant Bluetooth permission in system settings and retry.';

  @override
  String get checkThatBluetoothIsEnabledAndRetry =>
      'Check that Bluetooth is enabled and retry.';

  @override
  String get couldNotReadTheGithubCredentialOpen =>
      'Could not read the GitHub credential. Open Advanced Settings to replace or remove it.';

  @override
  String get couldNotVerifyYourDecentAccountCheck =>
      'Could not verify your Decent account. Check your connection and try again.';

  @override
  String get youMustBeLoggedInToYour2 =>
      'You must be logged in to your Decent account to submit feedback.';

  @override
  String get feedbackServiceIsNotConfiguredOpenAdvanced =>
      'Feedback service is not configured. Open Advanced Settings to add a GitHub token or build with a feedback token.';

  @override
  String get failedToCreateGithubIssue => 'Failed to create GitHub issue';

  @override
  String get githubRejectedTheConfiguredCredentialOpenAdvanced =>
      'GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.';

  @override
  String get githubResponseRejectedForSecurityReasons =>
      'GitHub response rejected for security reasons.';

  @override
  String get startup => 'Startup';

  @override
  String get aNewerVersion => 'a newer version';

  @override
  String get actionLoad => 'load';

  @override
  String get actionUnload => 'unload';

  @override
  String get actionReload => 'reload';

  @override
  String get actionRemove => 'remove';

  @override
  String get actionSettings => 'settings';

  @override
  String get scopeRead => 'read';

  @override
  String get unknownValue => 'unknown';

  @override
  String pluginRequiresDecaid(Object minimum, Object current) {
    return 'This plugin requires Decaid $minimum or later. You are running $current.';
  }

  @override
  String get sendFeedbackAction => 'send feedback';

  @override
  String get wordMachines => 'machines';

  @override
  String get wordScales => 'scales';

  @override
  String get wordGrinders => 'grinders';

  @override
  String get wordDevices => 'devices';

  @override
  String get wordClean => 'clean';

  @override
  String get wordDirty => 'dirty';

  @override
  String get afterARestart => 'after a restart.';

  @override
  String get afterAReconnect => 'after a reconnect.';

  @override
  String get inAnEarlierVerification => 'in an earlier verification.';

  @override
  String get wordProfiles => 'profiles';

  @override
  String get wordShots => 'shots';

  @override
  String get wordEntities => 'entities';

  @override
  String get wordBackup => 'backup';

  @override
  String get pluginHoldsSecrets =>
      'the plugin holds stored passwords or tokens';

  @override
  String get skinRepoFormat => 'Invalid GitHub repo format. Use: owner/repo';

  @override
  String get skinNoZipAsset => 'No .zip asset found in release';

  @override
  String get skinCannotAdopt =>
      'The selected skin installation cannot be adopted.';

  @override
  String get skinNoSafeDirectory =>
      'No safe installation directory is available for this skin.';

  @override
  String get skinUnsafeId =>
      'Unsafe skin id: must be a single safe path component';

  @override
  String get skinInvalidArchive => 'The file is not a valid skin archive.';

  @override
  String get skinDamagedArchive =>
      'The skin archive is damaged and could not be extracted.';

  @override
  String get skinEmptyArchive => 'The skin archive does not contain any files.';

  @override
  String get skinReservedId => 'The skin package declares a reserved skin id.';

  @override
  String get skinNoIndex =>
      'The skin package does not contain an index.html file.';

  @override
  String get skinManifestNotJson => 'The skin manifest is not valid JSON.';

  @override
  String get backupInvalidArchive =>
      'The server returned an invalid backup archive.';

  @override
  String get backupCannotAccess => 'Could not access the selected file.';

  @override
  String get backupTooLarge => 'The server response is too large.';

  @override
  String serialNumberValue(Object serial) {
    return 'Serial $serial';
  }

  @override
  String installedBuildValue(Object build) {
    return 'installed build $build';
  }

  @override
  String addsPermissions(Object permissions) {
    return 'adds $permissions';
  }

  @override
  String skinAssetNotFound(Object asset) {
    return 'Asset not found: $asset';
  }

  @override
  String skinNotFound(Object skin) {
    return 'Skin not found: $skin';
  }

  @override
  String skinNotManaged(Object skin) {
    return 'Skin \"$skin\" is not a managed local installation.';
  }

  @override
  String skinAlreadyHasSource(Object skin) {
    return 'Skin \"$skin\" is already associated with a source.';
  }

  @override
  String skinBundledCannotAdopt(Object skin) {
    return 'Bundled skin \"$skin\" cannot be adopted.';
  }

  @override
  String skinAdoptManifestOnly(Object skin, Object manifestId) {
    return 'Skin \"$skin\" can only be adopted by a package that declares its manifest id \"$manifestId\".';
  }

  @override
  String skinDeclaresOther(Object skin, Object manifestId, Object received) {
    return 'Skin \"$skin\" declares \"$manifestId\", but the downloaded package declares \"$received\".';
  }

  @override
  String skinReservedOther(Object skin, Object source) {
    return 'Skin \"$skin\" is reserved for another bundled source and cannot be adopted by $source.';
  }

  @override
  String skinReservedMismatch(Object skin, Object manifestId, Object reserved) {
    return 'Skin \"$skin\" declares \"$manifestId\", which does not match its reserved manifest id \"$reserved\".';
  }

  @override
  String skinReservedBundled(Object skin, Object source) {
    return 'Skin \"$skin\" is reserved for a bundled source and cannot be adopted by $source.';
  }

  @override
  String skinProvidesOther(Object source, Object manifestId, Object expected) {
    return '$source provides the manifest id \"$manifestId\", not \"$expected\".';
  }

  @override
  String skinSourceInUse(Object source, Object skin) {
    return '$source is already associated with the installed skin \"$skin\".';
  }

  @override
  String skinChangedDuringInstall(Object skin) {
    return 'The installed skin \"$skin\" changed before the installation completed.';
  }

  @override
  String skinSourceAmbiguous(Object source, Object skins, Object advice) {
    return '$source is already the source of more than one installed skin ($skins), so an update cannot be matched to one skin. $advice';
  }

  @override
  String skinSourceIdMismatch(
    Object source,
    Object skin,
    Object received,
    Object advice,
  ) {
    return '$source provides the installed skin \"$skin\", but the downloaded package declares a different skin id (\"$received\"). $advice';
  }

  @override
  String skinCrossSource(
    Object skin,
    Object source,
    Object rejected,
    Object advice,
  ) {
    return 'Skin \"$skin\" is already installed from $source, so $rejected instead of replacing it. Two sources cannot provide the same skin id: $advice';
  }

  @override
  String skinManifestInvalidValue(Object field) {
    return 'The skin manifest has an invalid \"$field\" value.';
  }

  @override
  String get unitGrams => 'grams';

  @override
  String get unitMinutes => 'min';

  @override
  String get pluginAutoFlowCalDescription =>
      'Helps the machine’s flow estimate match your scale, with automatic calibration or a manual value for each profile. Supervise calibration changes.';

  @override
  String get pluginAutoFlowCalEnabledLabel => 'Enable flow calibration';

  @override
  String get pluginAutoFlowCalEnabledHelp =>
      'Allow automatic and manual flow calibration on the connected DE1. Make changes between shots and wait for each change to finish.';

  @override
  String get pluginDcampDescription => 'Use the dcamp forum inside decaid';

  @override
  String get pluginDecentProfileDescription =>
      'Generates optimized espresso profiles based on bean and grind characteristics. Configure settings to match your current beans, then connect to the profileGenerated WebSocket event to receive the computed profile. The UI can also upload the generated profile to your library and load it onto the connected machine. http://localhost:8080/api/v1/plugins/decent-profile.reaplugin/ui';

  @override
  String get pluginDecentProfileRoastDegreeLabel => 'Roast degree';

  @override
  String get pluginDecentProfileRoastDegreeHelp =>
      'Roast degree. Options: Light Roast, Medium-Light Roast, Medium Roast, Medium-Dark Roast, Dark Roast';

  @override
  String get pluginDecentProfileRoastQualityLabel => 'Roast quality';

  @override
  String get pluginDecentProfileRoastQualityHelp =>
      'Roast quality. Options: Underdevelopped, Smoky or overroasted, Outstanding, I have no idea';

  @override
  String get pluginDecentProfileOriginLabel => 'Bean origin';

  @override
  String get pluginDecentProfileOriginHelp =>
      'Bean origin. Options: Kenya, Ethiopia, Other Africa, Colombia, Other America, Other';

  @override
  String get pluginDecentProfileHighlightLabel => 'Flavours to highlight';

  @override
  String get pluginDecentProfileHighlightHelp =>
      'What to highlight. Options: Body / Mouthfeel, Sweetness and acidity, Floral and fruity flavors, Chocolate and nuts flavors, I\'m not sure';

  @override
  String get pluginDecentProfileAvoidLabel => 'Flavours to avoid';

  @override
  String get pluginDecentProfileAvoidHelp =>
      'What to avoid. Options: Sourness or high acidity, Bitterness or astringency, Nothing in particular';

  @override
  String get pluginDecentProfileStrengthLabel => 'Target strength';

  @override
  String get pluginDecentProfileStrengthHelp =>
      'Desired strength. Options: Allongé (4.5 - 5.5% TDS), Low intensity (7.0 - 7.5% TDS), 7.5 - 8.0% TDS, 8.0 - 8.5% TDS, 8.5 - 9.0% TDS, Average intensity (9.0 - 9.5% TDS), 9.5 - 10% TDS, 10.5 - 11.5% TDS, High intensity (11.5 - 12.5% TDS)';

  @override
  String get pluginDecentProfileBasketLabel => 'Basket type';

  @override
  String get pluginDecentProfileBasketHelp =>
      'Basket type. Options: High precision double (Decent, VST), Single (Decent 7g, LM Strada 7g), High precision + paper filter below the puck, Reneka Micro-Sieve or IMS Super Fine';

  @override
  String get pluginDecentProfileDoseLabel => 'Dose';

  @override
  String get pluginDecentProfileDoseHelp =>
      'Dose. Options: 9 g, 9,5 g, 10 g, 11 g, 12 g, 13 g, 14 g, 15 g, 16 g, 17 g, 18 g, 19 g, 20 g, 21 g, 22 g, 23 g, 24 g';

  @override
  String get pluginDecentProfilePuckPrepLabel => 'Puck prep quality';

  @override
  String get pluginDecentProfilePuckPrepHelp =>
      'Puck prep quality. Options: Can be improved, OK, I am not sure';

  @override
  String get pluginDecentProfileProfileTitleLabel => 'Profile title';

  @override
  String get pluginDecentProfileProfileTitleHelp =>
      'Profile title used in the output file (default: \"Your Next Decent Profile\")';

  @override
  String get pluginDecentProfileProfileFormatLabel => 'Output format';

  @override
  String get pluginDecentProfileProfileFormatHelp =>
      'Output format: legacy-tcl or json-v2 (default: legacy-tcl)';

  @override
  String get pluginDecentProfileLayoutLabel => 'UI layout';

  @override
  String get pluginDecentProfileLayoutHelp =>
      'UI layout. Options: baseline (two-column workspace, Inter font, orange accent) or decent (single-column stacked, green accent). Default: decent';

  @override
  String get pluginDye2Description =>
      'Bean, grinder, and equipment management for Decent Espresso';

  @override
  String get pluginSettingsDescription =>
      'Displays Decent application and machine settings in an embeddable HTML page. http://localhost:8080/api/v1/plugins/settings.reaplugin/ui';

  @override
  String get pluginSettingsRefreshIntervalLabel => 'Auto-refresh interval';

  @override
  String get pluginSettingsRefreshIntervalHelp =>
      'Auto-refresh interval in seconds (0 to disable)';

  @override
  String get pluginShotUploadDescription =>
      'Uploads your espresso shots to your Decent account at decentespresso.com and catches up eligible local shots while the machine is idle. Uses captured machine identity when available and the connected real machine for legacy shots. Off by default: enable Upload shots automatically to opt in.';

  @override
  String get pluginShotUploadAutoUploadHelp =>
      'Upload shots automatically when they finish (opt-in; off by default)';

  @override
  String get pluginShotUploadLengthThresholdHelp =>
      'Only upload shots longer than this many seconds (skips flushes)';

  @override
  String get pluginTimeToReadyDescription =>
      'Examines current machine state and reports estimated time until it\'s ready for brewing';

  @override
  String get pluginTimeToReadyStabilisationLabel => 'Stabilisation time';

  @override
  String get pluginTimeToReadyStabilisationHelp =>
      'Time in minutes after machine has heated up, to be considered truly ready. Only shown here as example';

  @override
  String get pluginVisualizerDescription =>
      'Uploads shots to Visualizer and syncs your edited shot metadata back';

  @override
  String get pluginVisualizerUsernameLabel => 'Visualizer username';

  @override
  String get pluginVisualizerUsernameHelp => 'Visualiser username';

  @override
  String get pluginVisualizerPasswordLabel => 'Visualizer password';

  @override
  String get pluginVisualizerPasswordHelp => 'Visualiser password';

  @override
  String get pluginVisualizerAutoUploadLabel => 'Upload shots automatically';

  @override
  String get pluginVisualizerLengthThresholdLabel => 'Minimum shot length';

  @override
  String get pluginVisualizerLengthThresholdHelp =>
      'Only upload shots that are longer than the threshold (in seconds)';

  @override
  String get pluginVisualizerBackSyncLabel => 'Sync edits back from Visualizer';

  @override
  String get pluginVisualizerBackSyncHelp =>
      'Sync metadata you edit on Visualizer (notes, TDS, EY, enjoyment, bean/grinder) back onto your local shots. Only your own uploaded shots are touched.';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsLabel =>
      'Back-sync check interval';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsHelp =>
      'How often to check Visualizer for back-sync changes (in seconds, minimum 60)';

  @override
  String get optionNone => 'Keine';

  @override
  String get githubStorageFailed =>
      'GitHub credential storage failed. Check device secure storage and try again.';

  @override
  String get updateChangedReview =>
      'The update changed. Review its permissions again.';

  @override
  String get selectReapluginFolder => 'Select a folder ending in .reaplugin.';

  @override
  String get folderAccessDenied =>
      'Access to the selected folder was denied. Select it again and allow file access.';

  @override
  String get serverInvalidResponse =>
      'The server returned an invalid response.';

  @override
  String get wordSensor => 'Sensor';

  @override
  String get wordReplay => 'Replay';

  @override
  String get feedbackLinkUnfinished =>
      'Feedback was created, but Decent Support linking did not finish. Check your connection; the issue is available on GitHub.';

  @override
  String get feedbackCredentialRejected =>
      'Feedback was created, but GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.';

  @override
  String get feedbackLinkCannotRead =>
      'Feedback was created, but Decent Support linking could not read the issue. Check GitHub Issues permission; the issue is available on GitHub.';

  @override
  String get feedbackLinkCannotUpdate =>
      'Feedback was created, but Decent Support linking could not update the issue. Check GitHub Issues permission; the issue is available on GitHub.';

  @override
  String get feedbackInvalidAttachment =>
      'GitHub returned an invalid attachment URL. Retry or uncheck logs/remove screenshots.';

  @override
  String feedbackAttachmentsFailed(Object advice) {
    return 'Could not upload attachments. Check Gists write permission, then retry or uncheck logs/remove screenshots.$advice';
  }

  @override
  String get translation => 'Übersetzung';

  @override
  String get flagWrongTranslations => 'Falsche Übersetzungen melden';

  @override
  String get flagWrongTranslationsHelp =>
      'Zeigt auf den meisten Seiten eine Melde-Schaltfläche. Tippen Sie darauf und dann auf den Text, den Sie korrigieren möchten. Die Schaltfläche lässt sich verschieben. Ausgeblendet auf Oberflächen-, Bezugs-, Dampf- und Maschinen-Debug-Seiten und während die Maschine läuft. Wird beim Schließen der App ausgeschaltet.';

  @override
  String get tapTheWrongText => 'Tippen Sie auf den falschen Text';

  @override
  String get thatTextCantBeSelected =>
      'Dieser Text kann nicht gemeldet werden. Hier lassen sich nur Texte der App korrigieren, keine Namen, Kontodaten oder Eingaben.';

  @override
  String get suggestATranslation => 'Bessere Übersetzung vorschlagen';

  @override
  String get suggestATranslationNotice =>
      'Wird als öffentliches GitHub-Issue gesendet: Alles unten Gezeigte ist öffentlich. Sie müssen bei Ihrem Decent-Konto angemeldet sein.';

  @override
  String get englishText => 'Englischer Text';

  @override
  String get currentTranslation => 'Aktueller Text';

  @override
  String get betterTranslation => 'Besserer Text';

  @override
  String get enterADifferentTranslation =>
      'Geben Sie einen anderen Text als den aktuellen ein.';

  @override
  String keepThesePartsUnchanged(String parts) {
    return 'Diese Teile unverändert lassen: $parts';
  }

  @override
  String get selectYourMachine => 'Select your machine';

  @override
  String get machineNeedsAccountToBeIdentified =>
      'This machine does not report a serial number or machine model. Link your Decent account so Decaid can identify it.';

  @override
  String get linkAccount => 'Link account';

  @override
  String get pluginSetUpSurface => 'Einrichten';

  @override
  String get pluginDiagnosticsSurface => 'Diagnose';

  @override
  String unableToOpenPluginSurface(Object pluginName) {
    return '$pluginName kann nicht geöffnet werden';
  }

  @override
  String get pluginNeedsSetup => 'Einrichtung erforderlich';

  @override
  String machineControlReviewTitle(Object pluginName) {
    return '$pluginName die Kontrolle über die Maschine erlauben?';
  }

  @override
  String get machineControlReviewBody =>
      'Sie kann Shots starten und stoppen sowie Maschineneinstellungen und Kalibrierung ändern. Sie können dies später unter Einstellungen > Plugins ändern.';
}
