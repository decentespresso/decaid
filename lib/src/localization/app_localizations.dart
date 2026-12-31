import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'localization/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('de'),
    Locale('zh'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  ];

  /// The title of the application
  ///
  /// In en, this message translates to:
  /// **'Decaid'**
  String get appTitle;

  /// From the DE1 translation sheet, row "Settings".
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get devices;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Data'**
  String get data;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skins'**
  String get skins;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get account;

  /// From the DE1 translation sheet, row "Plugins".
  ///
  /// In en, this message translates to:
  /// **'Plugins'**
  String get plugins;

  /// From the DE1 translation sheet, row "Advanced".
  ///
  /// In en, this message translates to:
  /// **'Advanced'**
  String get advanced;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get notifications;

  /// From the DE1 translation sheet, row "Cancel".
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get later;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Return to Skin'**
  String get returnToSkin;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open in your browser'**
  String get openInYourBrowser;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This device\'s built-in web view is unreliable, so the interface isn\'t shown inside the app. Open it in a browser instead — tap Open Browser below, or scan the code from a phone or laptop.'**
  String get browserHeroDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'QR code to open WebUI at {url}'**
  String webUiQrLabel(String url);

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copy URL'**
  String get copyUrl;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'URL copied'**
  String get urlCopied;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open Browser'**
  String get openBrowser;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connect your machine'**
  String get connectYourMachine;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No machine connected. Scan to find and connect your Decent machine.'**
  String get noMachineConnected;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan for devices'**
  String get scanForDevices;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Pick a skin'**
  String get pickASkin;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export logs'**
  String get exportLogs;

  /// From the DE1 translation sheet, row "Send Feedback".
  ///
  /// In en, this message translates to:
  /// **'Send feedback'**
  String get sendFeedback;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebUI is not running'**
  String get webUiNotRunning;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView not available'**
  String get webViewNotAvailable;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin failed to load'**
  String get skinFailedToLoad;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No skin is currently serving. Pick a skin to get started, or use a browser to connect.'**
  String get webUiNotRunningDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This platform does not support in-app WebView. Use a browser on another device to access the full UI.'**
  String get webViewNotAvailableDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong loading the skin. Try picking a different skin, or export logs for troubleshooting.'**
  String get skinFailedToLoadDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No machine'**
  String get noMachine;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No scale'**
  String get noScale;

  /// From the DE1 translation sheet, row "Connected".
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get connected;

  /// From the DE1 translation sheet, row "Connecting".
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get connecting;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'connecting'**
  String get machineStateConnecting;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'idle'**
  String get machineStateIdle;

  /// From the DE1 translation sheet, row "heating".
  ///
  /// In en, this message translates to:
  /// **'heating'**
  String get machineStateHeating;

  /// From the DE1 translation sheet, row "sleep".
  ///
  /// In en, this message translates to:
  /// **'sleep'**
  String get machineStateSleep;

  /// From the DE1 translation sheet, row "espresso".
  ///
  /// In en, this message translates to:
  /// **'espresso'**
  String get machineStateEspresso;

  /// From the DE1 translation sheet, row "Hot water".
  ///
  /// In en, this message translates to:
  /// **'hot water'**
  String get machineStateHotWater;

  /// From the DE1 translation sheet, row "Flush".
  ///
  /// In en, this message translates to:
  /// **'flush'**
  String get machineStateFlush;

  /// From the DE1 translation sheet, row "steam".
  ///
  /// In en, this message translates to:
  /// **'steam'**
  String get machineStateSteam;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'steam rinse'**
  String get machineStateSteamRinse;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'needs water'**
  String get machineStateNeedsWater;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'error'**
  String get machineStateError;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'zeroing pump'**
  String get machineStatePumpZeroing;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'no AC power'**
  String get machineStateNoAc;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'front switch off'**
  String get machineStateFrontSwitchOff;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Show QR code for WebUI'**
  String get showWebUiQr;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan to connect'**
  String get scanToConnect;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get general;

  /// From the DE1 translation sheet, row "Language".
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'System default'**
  String get systemDefault;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearance;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin navigation guide'**
  String get skinNavigationGuide;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Show how to return to the dashboard when opening a skin'**
  String get skinNavigationGuideDescription;

  /// From the DE1 translation sheet, row "Updates".
  ///
  /// In en, this message translates to:
  /// **'Updates'**
  String get updates;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update channel'**
  String get updateChannel;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Automatic skin and plugin updates'**
  String get automaticContentUpdates;

  /// From the DE1 translation sheet, row "Automatic Update Checks".
  ///
  /// In en, this message translates to:
  /// **'Automatic update checks'**
  String get automaticUpdateChecks;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check for skin and plugin updates every 12 hours'**
  String get automaticContentUpdatesDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check for updates every 12 hours'**
  String get automaticUpdateChecksDescription;

  /// From the DE1 translation sheet, row "Check for Updates".
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get checkForUpdates;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Power'**
  String get power;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Battery & Charging'**
  String get batteryAndCharging;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sleep & Wake'**
  String get sleepAndWake;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Keep screen awake'**
  String get keepScreenAwake;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Prevent the tablet screen from turning off while the app is running'**
  String get keepScreenAwakeDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get security;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get about;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get themeSystem;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get themeLight;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get themeDark;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'System Theme'**
  String get systemTheme;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Light Theme'**
  String get lightTheme;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dark Theme'**
  String get darkTheme;

  /// From the DE1 translation sheet, row "stable".
  ///
  /// In en, this message translates to:
  /// **'Stable'**
  String get stable;

  /// From the DE1 translation sheet, row "beta".
  ///
  /// In en, this message translates to:
  /// **'Beta'**
  String get beta;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Final releases only'**
  String get stableDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Final and prerelease builds'**
  String get betaDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Always charge'**
  String get chargingAlways;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Lifespan'**
  String get chargingLifespan;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get chargingBalanced;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Always ready'**
  String get chargingAlwaysReady;

  /// From the DE1 translation sheet, row "Disabled".
  ///
  /// In en, this message translates to:
  /// **'Disabled'**
  String get disabled;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sleep after {minutes} min'**
  String sleepAfterMinutes(int minutes);

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enabled, no sleep timeout'**
  String get noSleepTimeout;

  /// From the DE1 translation sheet, row "Version".
  ///
  /// In en, this message translates to:
  /// **'Version'**
  String get version;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Build'**
  String get build;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Commit'**
  String get commit;

  /// From the DE1 translation sheet, row "branch".
  ///
  /// In en, this message translates to:
  /// **'Branch'**
  String get branch;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'License'**
  String get license;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Licensed under GNU General Public License v3.0'**
  String get licensedUnderGpl;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'View GPL v3 License'**
  String get viewGplLicense;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-update unavailable'**
  String get autoUpdateUnavailable;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The built-in updater could not be configured on this Mac. Download the latest Decaid build from GitHub Releases.'**
  String get autoUpdateUnavailableDescription;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open Releases'**
  String get openReleasesButton;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open releases'**
  String get openReleases;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for updates...'**
  String get checkingForUpdates;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You are on the latest version'**
  String get onLatestVersion;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub rate limit reached. Try again later, or download the update from the releases page.'**
  String get rateLimitedTryLater;

  /// Not in the DE1 translation sheet; de, zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub rate limit reached. Update checks resume at {time}, or download the update from the releases page.'**
  String rateLimitedResumesAt(String time);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No mapping for {device}'**
  String noMappingFor(Object device);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account service not available'**
  String get accountServiceNotAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Recovery package saved.'**
  String get recoveryPackageSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not save the recovery package: {error}'**
  String couldNotSaveTheRecoveryPackage(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset local database?'**
  String get resetLocalDatabase;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This will remove the local database, its WAL and SHM files, and the local Hive store.'**
  String get thisWillRemoveTheLocalDatabaseIts;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No recovery package has been saved this session. This data may not be recoverable.'**
  String get noRecoveryPackageHasBeenSavedThis;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset local database'**
  String get resetLocalDatabase2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset without a saved copy'**
  String get resetWithoutASavedCopy;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Data cleared. Close and reopen Decaid.'**
  String get dataClearedCloseAndReopenDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not reset the local database: {error}'**
  String couldNotResetTheLocalDatabase(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'could not rename: {renameFailures}'**
  String couldNotRename(Object renameFailures);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'could not delete: {leftovers}'**
  String couldNotDelete(Object leftovers);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not clear all data: {details}'**
  String couldNotClearAllData(Object details);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The local database could not be safely opened or updated'**
  String get theLocalDatabaseCouldNotBeSafely;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid stopped because its local database could not be opened or updated. Your existing data has been left in place.'**
  String get decaidStoppedBecauseItsLocalDatabaseCould;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Diagnostic: {detail}'**
  String diagnostic(Object detail);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Log file: {logFilePath}'**
  String logFile(Object logFilePath);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Please preserve your data and share your logs (and a data package if one is available) with Decent support, then use an updated Decaid build or assisted repair before trying again.'**
  String get pleasePreserveYourDataAndShareYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save recovery package'**
  String get saveRecoveryPackage;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not start'**
  String get decaidCouldNotStart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid stopped before starting its normal services and did not fall back to a reduced start.'**
  String get decaidStoppedBeforeStartingItsNormalServices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid has not started its normal services.'**
  String get decaidHasNotStartedItsNormalServices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Do not clear app data or reinstall Decaid while this message is shown. The recovery record is stored with the app and clearing app data removes it.'**
  String get doNotClearAppDataOrReinstall;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Recovery status'**
  String get recoveryStatus;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing this Decaid for a new owner'**
  String get preparingThisDecaidForANewOwner;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Prepared for a new owner'**
  String get preparedForANewOwner;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Ready to start for its new owner'**
  String get readyToStartForItsNewOwner;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid recovery state could not be read'**
  String get decaidRecoveryStateCouldNotBeRead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'A reset to hand this device to a new owner started and did not finish. Decaid only continues once that reset is resumed and verified, so no mixed-owner state is shown.'**
  String get aResetToHandThisDeviceTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The reset finished. Normal startup stays blocked until the handoff is acknowledged.'**
  String get theResetFinishedNormalStartupStaysBlocked;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close Decaid. This process must not consume its own handoff.'**
  String get closeDecaidThisProcessMustNotConsume;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'An earlier process prepared this device, so it is eligible for guarded customer startup. Decaid will not start the customer setup by itself, because the marker alone does not prove the previous owner data was erased.'**
  String get anEarlierProcessPreparedThisDeviceSo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The new-owner recovery record is unreadable or ambiguous. Decaid fails closed rather than starting with unknown ownership.'**
  String get theNewOwnerRecoveryRecordIsUnreadable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Flow'**
  String get flow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Pressure'**
  String get pressure;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target flow'**
  String get targetFlow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target pressure'**
  String get targetPressure;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Group temp'**
  String get groupTemp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Mix temp'**
  String get mixTemp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target group temp'**
  String get targetGroupTemp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target mix temp'**
  String get targetMixTemp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Steam temp'**
  String get steamTemp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Weight'**
  String get weight;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Weight flow'**
  String get weightFlow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'A secure connection could not be established. Try again later.'**
  String get aSecureConnectionCouldNotBeEstablished;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The connection took too long. Try again.'**
  String get theConnectionTookTooLongTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check your internet connection and try again.'**
  String get checkYourInternetConnectionAndTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t {action}.'**
  String couldnt(Object action);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Some updates couldn\'t be completed.'**
  String get someUpdatesCouldntBeCompleted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check the affected items and try again.'**
  String get checkTheAffectedItemsAndTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The downloaded data or package is invalid. Check the source and try again.'**
  String get theDownloadedDataOrPackageIsInvalid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check storage space and file permissions, then try again.'**
  String get checkStorageSpaceAndFilePermissionsThen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Try again.'**
  String get tryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bug Report'**
  String get bugReport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feature Request'**
  String get featureRequest;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Question'**
  String get question;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get other;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not start its services'**
  String get decaidCouldNotStartItsServices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The native plugins this app runs on were not registered, so Decaid stopped instead of starting in a reduced state. Restart Decaid; if this repeats, send the log file below.'**
  String get theNativePluginsThisAppRunsOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'About Decaid'**
  String get aboutDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Quit Decaid'**
  String get quitDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get view;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Back to Dashboard'**
  String get backToDashboard;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use Native macOS WebView'**
  String get useNativeMacosWebview;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Android setup'**
  String get androidSetup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Welcome'**
  String get welcome;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Welcome screen'**
  String get welcomeScreen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Welcome to Decaid'**
  String get welcomeToDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Control your Decent espresso machine, manage profiles, and track your shots — right here or from any device on your network.'**
  String get controlYourDecentEspressoMachineManageProfiles;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Coming from De1App? You can import your data next.'**
  String get comingFromDe1appYouCanImportYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Get Started'**
  String get getStarted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'White DE1 on a sunlit wooden table'**
  String get whiteDe1OnASunlitWoodenTable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decent account'**
  String get decentAccount;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shot upload'**
  String get shotUpload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get permissions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import data'**
  String get importData;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connect devices'**
  String get connectDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Hidden'**
  String get hidden;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Not started'**
  String get notStarted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Viewed'**
  String get viewed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get completed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skipped'**
  String get skipped;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Blocked'**
  String get blocked;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Needs attention'**
  String get needsAttention;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Setup step'**
  String get setupStep;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get back;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Setup could not continue. Try again.'**
  String get setupCouldNotContinueTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'storing shots'**
  String get storingShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Storage error'**
  String get storageError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Profile import error'**
  String get profileImportError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Settings import error'**
  String get settingsImportError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Parse error'**
  String get parseError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{entity} storage error'**
  String storageError2(Object entity);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code to visit with your device'**
  String get scanQrCodeToVisitWithYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This will open WebUI in the browser on your device'**
  String get thisWillOpenWebuiInTheBrowser;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Quick Glance'**
  String get quickGlance;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Quick settings'**
  String get quickSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'IP Address:'**
  String get ipAddress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebUI Error:'**
  String get webuiError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get dismiss;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Starting WebUI'**
  String get startingWebui;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Starting...'**
  String get starting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get open;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Start WebUI'**
  String get startWebui;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No {label} found.'**
  String noFound(Object label);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'ID: {deviceId}'**
  String id(Object deviceId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select a machine from the list'**
  String get selectAMachineFromTheList;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skip device setup'**
  String get skipDeviceSetup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You can connect your machine later from the dashboard.'**
  String get youCanConnectYourMachineLaterFrom;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Heads up'**
  String get headsUp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Android compatibility warning'**
  String get androidCompatibilityWarning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your Android version may have reduced performance and WebView issues. The full experience works best on Android 12 and newer.'**
  String get yourAndroidVersionMayHaveReducedPerformance;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You can keep going — some screens may just feel slower.'**
  String get youCanKeepGoingSomeScreensMay;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get continueLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Starting Decaid'**
  String get startingDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Error: {error}'**
  String error(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid is starting...'**
  String get decaidIsStarting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking internet connection'**
  String get checkingInternetConnection;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Link Your Decent Account'**
  String get linkYourDecentAccount;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Link your Decent account'**
  String get linkYourDecentAccount2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sync your profiles, beans, and shots across devices.'**
  String get syncYourProfilesBeansAndShotsAcross;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skip for now'**
  String get skipForNow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connect to the internet'**
  String get connectToTheInternet;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Internet connection unavailable'**
  String get internetConnectionUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account login, cloud sync, and skin downloads need an internet connection. Machine control and installed skins remain available offline.'**
  String get accountLoginCloudSyncAndSkinDownloads;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get checkAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Continue offline'**
  String get continueOffline;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No De1App data found'**
  String get noDe1appDataFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'ZIP import failed'**
  String get zipImportFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Fatal error'**
  String get fatalError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copying files from selected folder'**
  String get copyingFilesFromSelectedFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing import'**
  String get preparingImport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copying files... {filesCopied} / {filesToCopy}'**
  String copyingFiles(Object filesCopied, Object filesToCopy);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing import...'**
  String get preparingImport2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning folder'**
  String get scanningFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning folder...'**
  String get scanningFolder2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Requesting permissions'**
  String get requestingPermissions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Requesting permissions...'**
  String get requestingPermissions2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload your shot history to your account at decentespresso.com. Look back, compare and share them with ease.'**
  String get uploadYourShotHistoryToYourAccount;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You can change this later in Settings.'**
  String get youCanChangeThisLaterInSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not check your account. Try again.'**
  String get couldNotCheckYourAccountTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not load your shot upload setting. Try again.'**
  String get couldNotLoadYourShotUploadSetting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not save your choice. Try again.'**
  String get couldNotSaveYourChoiceTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get notNow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload my shots'**
  String get uploadMyShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Photo unavailable'**
  String get photoUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Is your machine powered on?'**
  String get isYourMachinePoweredOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Make sure your Decent Espresso machine is turned on and has finished its startup sequence.'**
  String get makeSureYourDecentEspressoMachineIs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Yes, it\'s on'**
  String get yesItsOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth Permission Required'**
  String get bluetoothPermissionRequired;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Is Bluetooth enabled?'**
  String get isBluetoothEnabled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid needs Bluetooth permission to discover your espresso machine. Go to Settings > Privacy & Security > Bluetooth and enable it for Decaid.'**
  String get decaidNeedsBluetoothPermissionToDiscoverYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth adapter state: {adapterState}'**
  String bluetoothAdapterState(Object adapterState);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open Settings'**
  String get openSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Is another app connected?'**
  String get isAnotherAppConnected;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Only one app can connect to your machine via Bluetooth at a time. Close any other apps connected to the machine (e.g., De1App) and try again.'**
  String get onlyOneAppCanConnectToYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'I\'ve closed other apps'**
  String get iveClosedOtherApps;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check System Bluetooth Settings'**
  String get checkSystemBluetoothSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'On macOS, if your DE1 appears as \"Connected\" in System Settings > Bluetooth, the system may hide it from app-level scans. Disconnect it there, then try scanning again.'**
  String get onMacosIfYourDe1AppearsAs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'I\'ve checked'**
  String get iveChecked;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Continue to Dashboard'**
  String get continueToDashboard;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan Again'**
  String get scanAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Try Demo Mode'**
  String get tryDemoMode;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Troubleshoot'**
  String get troubleshoot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export Logs'**
  String get exportLogs2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No Bluetooth Devices Found'**
  String get noBluetoothDevicesFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No Bluetooth devices were detected at all'**
  String get noBluetoothDevicesWereDetectedAtAll;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connection Failed'**
  String get connectionFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Found {deviceName} but connection failed: {error}'**
  String foundButConnectionFailed(Object deviceName, Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preferred Machine Not Found'**
  String get preferredMachineNotFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your preferred machine wasn\'t found during the scan'**
  String get yourPreferredMachineWasntFoundDuringThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No Decent Machines Found'**
  String get noDecentMachinesFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{totalBleDevicesSeen} BLE devices found, but none matched a Decent machine'**
  String bleDevicesFoundButNoneMatchedA(Object totalBleDevicesSeen);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count} steps'**
  String steps(Object count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Step {index} of {count}'**
  String stepOf(Object index, Object count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Setup progress'**
  String get setupProgress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Current'**
  String get current;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Control your Decent espresso machine, manage profiles, and track your shots.'**
  String get controlYourDecentEspressoMachineManageProfiles2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Some device services did not start.'**
  String get someDeviceServicesDidNotStart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Android foreground service did not start.'**
  String get androidForegroundServiceDidNotStart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Retry foreground service'**
  String get retryForegroundService;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Ready to Import'**
  String get readyToImport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Found in your De1App folder:'**
  String get foundInYourDe1appFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} shot} other{{count} shots}}'**
  String shots(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} profile} other{{count} profiles}}'**
  String profiles(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Grinder specs (DYE)'**
  String get grinderSpecsDye;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'App settings'**
  String get appSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import All'**
  String get importAll;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Importing Your Data...'**
  String get importingYourData;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import progress'**
  String get importProgress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{current} of {total} {phase}'**
  String ofLabel(Object current, Object total, Object phase);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} shot processed} other{{count} shots processed}}'**
  String shotsProcessed(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} profile imported} other{{count} profiles imported}}'**
  String profilesImported(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} coffee added} other{{count} coffees added}}'**
  String coffeesAdded(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} grinder added} other{{count} grinders added}}'**
  String grindersAdded(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select your de1plus folder'**
  String get selectYourDe1plusFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select a .zip backup file'**
  String get selectAZipBackupFile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Your Data'**
  String get importYourData;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bring your data from De1App or restore a Decaid backup.'**
  String get bringYourDataFromDe1appOrRestore;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import from De1App'**
  String get importFromDe1app;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Decaid backup'**
  String get importDecaidBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Complete (with issues)'**
  String get importCompleteWithIssues;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Complete'**
  String get importComplete;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} shot imported} other{{count} shots imported}}'**
  String shotsImported(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} shot skipped} other{{count} shots skipped}}'**
  String shotsSkipped(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} profile skipped} other{{count} profiles skipped}}'**
  String profilesSkipped(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} coffee skipped} other{{count} coffees skipped}}'**
  String coffeesSkipped(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} grinder skipped} other{{count} grinders skipped}}'**
  String grindersSkipped(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Settings applied'**
  String get settingsApplied;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} error} other{{count} errors}}'**
  String errors(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Hide details'**
  String get hideDetails;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Show details'**
  String get showDetails;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Share Report'**
  String get shareReport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save Import Report'**
  String get saveImportReport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to share report: {error}'**
  String failedToShareReport(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub Release'**
  String get githubRelease;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub Branch'**
  String get githubBranch;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'ZIP file'**
  String get zipFile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Folder snapshot'**
  String get folderSnapshot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Another Decaid app is running'**
  String get anotherDecaidAppIsRunning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Port {port} is already in use. Only one Decaid app can run at a time, because they share the same port.'**
  String portIsAlreadyInUseOnlyOne(Object port);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close the other Decaid app, then open this one again.'**
  String get closeTheOtherDecaidAppThenOpen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Port {port} is free now. Close this app and open it again.'**
  String portIsFreeNowCloseThisApp(Object port);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Port {port} is still in use.'**
  String portIsStillInUse(Object port);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get checking;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close this app'**
  String get closeThisApp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bengle Details'**
  String get bengleDetails;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'DE1 Details'**
  String get de1Details;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Set State'**
  String get setState;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine controller unavailable'**
  String get machineControllerUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Calibration'**
  String get calibration;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine connection failed'**
  String get machineConnectionFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shot Snapshot'**
  String get shotSnapshot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get connecting2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Waiting for data'**
  String get waitingForData;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'State'**
  String get state;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target mix'**
  String get targetMix;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target head'**
  String get targetHead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target press.'**
  String get targetPress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update freq'**
  String get updateFreq;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shot Settings'**
  String get shotSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Steam setting'**
  String get steamSetting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target group'**
  String get targetGroup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Water Levels'**
  String get waterLevels;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Water level'**
  String get waterLevel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Threshold'**
  String get threshold;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine Info'**
  String get machineInfo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware: {version}'**
  String firmware(Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update from file'**
  String get updateFromFile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check stable firmware'**
  String get checkStableFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check beta firmware'**
  String get checkBetaFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Updating firmware…'**
  String get updatingFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'A firmware update is already in progress'**
  String get aFirmwareUpdateIsAlreadyInProgress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware update failed'**
  String get firmwareUpdateFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get ok;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Send raw command:'**
  String get sendRawCommand;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Characteristic (for BLE):'**
  String get characteristicForBle;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'e.g. 0000ff01-...'**
  String get eG0000ff01;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Payload:'**
  String get payload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'hex or ascii'**
  String get hexOrAscii;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get send;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The install could not be prepared.'**
  String get theInstallCouldNotBePrepared;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not prepare this update. Nothing was written.'**
  String get couldNotPrepareThisUpdateNothingWas;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No install was started. The prepared release did not match this machine.'**
  String get noInstallWasStartedThePreparedRelease;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Beta firmware'**
  String get betaFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stable firmware'**
  String get stableFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install now'**
  String get installNow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Release {releaseVersion} · build {expectedBuild} · {model} ({wireName})'**
  String releaseBuild(
    Object releaseVersion,
    Object expectedBuild,
    Object model,
    Object wireName,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Closing this does not cancel the upload.'**
  String get closingThisDoesNotCancelTheUpload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine changed. Nothing was prepared or installed on it.'**
  String get theMachineChangedNothingWasPreparedOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close this and open it again on the machine you mean.'**
  String get closeThisAndOpenItAgainOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This machine has not reported which machine it is yet. Nothing was prepared or installed on it.'**
  String get thisMachineHasNotReportedWhichMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reconnect it, then open this again.'**
  String get reconnectItThenOpenThisAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check for firmware'**
  String get checkForFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checks for a release without downloading it.'**
  String get checksForAReleaseWithoutDownloadingIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for published firmware…'**
  String get checkingForPublishedFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The firmware check could not run.'**
  String get theFirmwareCheckCouldNotRun;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Downloading and checking the firmware…'**
  String get downloadingAndCheckingTheFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Cancel preparation'**
  String get cancelPreparation;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This screen is bound to serial {bound}, but the machine reports serial {serial}.'**
  String thisScreenIsBoundToSerialBut(Object bound, Object serial);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Verified running: {releaseTag} · build {build} · source {sourceCommit} ({sourceClean}) {value}'**
  String verifiedRunningBuildSource(
    Object releaseTag,
    Object build,
    Object sourceCommit,
    Object sourceClean,
    Object value,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The firmware source returned an unreadable answer.'**
  String get theFirmwareSourceReturnedAnUnreadableAnswer;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Prepare install'**
  String get prepareInstall;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Downloads and verifies the update. Installation comes next.'**
  String get downloadsAndVerifiesTheUpdateInstallationComes;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No firmware is published for this machine.'**
  String get noFirmwareIsPublishedForThisMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The check did not finish.'**
  String get theCheckDidNotFinish;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The firmware source is unavailable.'**
  String get theFirmwareSourceIsUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The newest published release could not be read.'**
  String get theNewestPublishedReleaseCouldNotBe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Release {releaseVersion}'**
  String release(Object releaseVersion);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware build {build} · prerelease'**
  String firmwareBuildPrerelease(Object build);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware build {build}'**
  String firmwareBuild(Object build);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Build {installed} → {expectedBuild}'**
  String build2(Object installed, Object expectedBuild);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Warnings: none reported'**
  String get warningsNoneReported;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Warnings: {warnings}'**
  String warnings(Object warnings);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preview valid until {expiresAt}.'**
  String previewValidUntil(Object expiresAt);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'I understand these warnings and want to install this release.'**
  String get iUnderstandTheseWarningsAndWantTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Restart the machine after the transfer finishes.'**
  String get restartTheMachineAfterTheTransferFinishes;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not start the install.'**
  String get couldNotStartTheInstall;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Nothing was written to the machine.'**
  String get nothingWasWrittenToTheMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The transfer did not start.'**
  String get theTransferDidNotStart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware staged. Restart the machine to finish.'**
  String get firmwareStagedRestartTheMachineToFinish;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Staged build: {expectedBuild}'**
  String stagedBuild(Object expectedBuild);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'After restarting, reconnect to check the running build.'**
  String get afterRestartingReconnectToCheckTheRunning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The install outcome is unknown.'**
  String get theInstallOutcomeIsUnknown;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware may have been erased or only partially written. Do not retry until you check the machine.'**
  String get firmwareMayHaveBeenErasedOrOnly;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Managed firmware install in progress'**
  String get managedFirmwareInstallInProgress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not verify all compatibility requirements for this update. If you are unsure, contact Decent support before continuing.'**
  String get decaidCouldNotVerifyAllCompatibilityRequirements;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This release is the build the machine already runs.'**
  String get thisReleaseIsTheBuildTheMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This release is older than the build the machine runs.'**
  String get thisReleaseIsOlderThanTheBuild;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not read the installed build.'**
  String get decaidCouldNotReadTheInstalledBuild;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not read the installed source revision.'**
  String get decaidCouldNotReadTheInstalledSource;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not read the machine serial.'**
  String get decaidCouldNotReadTheMachineSerial;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not verify compatibility.'**
  String get decaidCouldNotVerifyCompatibility;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the upload to start…'**
  String get waitingForTheUploadToStart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Estimating…'**
  String get estimating;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{remaining}s remaining'**
  String sRemaining(Object remaining);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{inMinutes}m {remaining}s remaining'**
  String mSRemaining(Object inMinutes, Object remaining);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload sent. Waiting for the machine to verify it.'**
  String get uploadSentWaitingForTheMachineTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This screen is not connected to the machine it was opened for.'**
  String get thisScreenIsNotConnectedToThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine has no active connection to install over.'**
  String get theMachineHasNoActiveConnectionTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine did not answer its own identity read.'**
  String get theMachineDidNotAnswerItsOwn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The connection changed during the machine identity check.'**
  String get theConnectionChangedDuringTheMachineIdentity;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine did not report its serial number.'**
  String get theMachineDidNotReportItsSerial;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine did not report that it is a Bengle.'**
  String get theMachineDidNotReportThatIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This connection reported serial {cachedSerial} when it connected but serial {serial} now. Nothing was written.'**
  String thisConnectionReportedSerialWhenItConnected(
    Object cachedSerial,
    Object serial,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The connection was replaced since this screen was opened. Nothing was written.'**
  String get theConnectionWasReplacedSinceThisScreen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This screen was opened for serial {boundSerial} ({boundModel}), but the machine reports serial {serial} ({model}). Nothing was written.'**
  String thisScreenWasOpenedForSerialBut(
    Object boundSerial,
    Object boundModel,
    Object serial,
    Object model,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine did not report which firmware build it runs, so the change this attempt would make cannot be named. Nothing was written.'**
  String get theMachineDidNotReportWhichFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine did not report what it is doing, so it is not known to be idle. Nothing was written.'**
  String get theMachineDidNotReportWhatIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The machine reports {state}, so it is not idle. Let it settle and try again; nothing was written.'**
  String theMachineReportsSoItIsNot(Object state);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'What this app recorded for this machine could not be read.'**
  String get whatThisAppRecordedForThisMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'An earlier install on serial {serial} is recorded as {wireName}. Restart the machine and open this again before starting another install.'**
  String anEarlierInstallOnSerialIsRecorded(Object serial, Object wireName);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Debug Devices'**
  String get debugDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning…'**
  String get scanning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan'**
  String get scan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No devices discovered'**
  String get noDevicesDiscovered;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tap Scan to search for nearby devices'**
  String get tapScanToSearchForNearbyDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machines'**
  String get machines;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scales'**
  String get scales;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sensors'**
  String get sensors;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scale Debug'**
  String get scaleDebug;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get disconnect;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to connect to scale'**
  String get unableToConnectToScale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Battery: {batteryLevel}%'**
  String battery(Object batteryLevel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{inMilliseconds}ms ago'**
  String msAgo(Object inMilliseconds);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tare'**
  String get tare;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Wake'**
  String get wake;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sleep'**
  String get sleep;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Timer'**
  String get timer;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get start;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get stop;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get reset;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Refresh calibration'**
  String get refreshCalibration;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Factory'**
  String get factoryLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reported'**
  String get reported;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Measured'**
  String get measured;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Write {toLowerCase} calibration'**
  String writeCalibration(Object toLowerCase);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Calibration read failed'**
  String get calibrationReadFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter valid reported and measured values'**
  String get enterValidReportedAndMeasuredValues;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Calibration write failed'**
  String get calibrationWriteFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{target} calibration updated'**
  String calibrationUpdated(Object target);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Calibration refresh failed'**
  String get calibrationRefreshFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source}: unavailable'**
  String unavailable(Object source);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source}: reported {de1ReportedValue}, measured {measuredValue}'**
  String reportedMeasured(
    Object source,
    Object de1ReportedValue,
    Object measuredValue,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Temperature'**
  String get temperature;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine'**
  String get machine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scale'**
  String get scale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decent machine'**
  String get decentMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decent scale'**
  String get decentScale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning is taking longer than usual. Check that your devices are powered on and in range.'**
  String get scanningIsTakingLongerThanUsualCheck;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning for your Decent machine and scale...'**
  String get scanningForYourDecentMachineAndScale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Found {count} device. Still scanning...} other{Found {count} devices. Still scanning...}}'**
  String foundDevicesStillScanning(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scanning for devices'**
  String get scanningForDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} device found, but not your preferred one.} other{{count} devices found, but not your preferred one.}}'**
  String devicesFoundButNotYourPreferredOne(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Still scanning...'**
  String get stillScanning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'View found devices'**
  String get viewFoundDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This is taking a while...'**
  String get thisIsTakingAWhile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connecting to your machine...'**
  String get connectingToYourMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connecting to your scale...'**
  String get connectingToYourScale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connecting to device'**
  String get connectingToDevice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your preferred machine wasn\'t found, but we discovered these:'**
  String get yourPreferredMachineWasntFoundButWe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your preferred scale wasn\'t found, but we discovered these:'**
  String get yourPreferredScaleWasntFoundButWe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'ReScan'**
  String get rescan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select a machine'**
  String get selectAMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connecting...'**
  String get connecting3;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Connection Error'**
  String get connectionError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'An unknown error occurred.'**
  String get anUnknownErrorOccurred;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth unavailable'**
  String get bluetoothUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth is unavailable. USB devices remain available.'**
  String get bluetoothIsUnavailableUsbDevicesRemainAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth Unavailable'**
  String get bluetoothUnavailable2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Try Again'**
  String get tryAgain2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{View {count} found device} other{View {count} found devices}}'**
  String viewFoundDevices2(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Re-start scan'**
  String get reStartScan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No Logs Found'**
  String get noLogsFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Log file does not exist yet.'**
  String get logFileDoesNotExistYet;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Choose where to save logs'**
  String get chooseWhereToSaveLogs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Logs Exported'**
  String get logsExported;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Logs have been successfully exported to:\n{outputFile}'**
  String logsHaveBeenSuccessfullyExportedTo(Object outputFile);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export Failed'**
  String get exportFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to export logs: {error}'**
  String failedToExportLogs(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin did not finish loading within 30 seconds.'**
  String get theSkinDidNotFinishLoadingWithin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The embedded browser did not start within 30 seconds.'**
  String get theEmbeddedBrowserDidNotStartWithin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView Error'**
  String get webviewError;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open in Browser'**
  String get openInBrowser;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Go to Dashboard'**
  String get goToDashboard;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dashboard contains app settings and skin selection.'**
  String get dashboardContainsAppSettingsAndSkinSelection;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Swipe inward from either screen edge to open it. With button navigation, reveal the navigation bar and tap Back.'**
  String get swipeInwardFromEitherScreenEdgeTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Swipe right from the left screen edge to open it.'**
  String get swipeRightFromTheLeftScreenEdge;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Press ⌘D or use View → Back to Dashboard to open it.'**
  String get pressDOrUseViewBackTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open the Windows system menu from the window icon or by right-clicking the title bar, then choose Back to Dashboard.'**
  String get openTheWindowsSystemMenuFromThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use system back navigation to open it.'**
  String get useSystemBackNavigationToOpenIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'A skin switch is already in progress'**
  String get aSkinSwitchIsAlreadyInProgress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin not installed: {skinId}'**
  String skinNotInstalled(Object skinId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not switch to {skinId} — kept the previous skin'**
  String couldNotSwitchToKeptThePrevious(Object skinId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not switch to {skinId} and could not restore the previous skin'**
  String couldNotSwitchToAndCouldNot(Object skinId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Switched to {skinId} for now — saving it as the default skin failed'**
  String switchedToForNowSavingItAs(Object skinId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Camera access'**
  String get cameraAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow \"{skinName}\" to receive images from your camera?'**
  String allowToReceiveImagesFromYourCamera(Object skinName);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get deny;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get allow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Camera permission could not be saved.'**
  String get cameraPermissionCouldNotBeSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Live camera access'**
  String get liveCameraAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Ask'**
  String get ask;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Camera permission could not be loaded.'**
  String get cameraPermissionCouldNotBeLoaded;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to recover skin server: {error}'**
  String failedToRecoverSkinServer(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to reload skin: {error}'**
  String failedToReloadSkin(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Don\'t show again'**
  String get dontShowAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to load skin: {error}'**
  String failedToLoadSkin(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView Not Supported'**
  String get webviewNotSupported;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your device has known compatibility issues with the embedded web view.\n\n{reason}'**
  String yourDeviceHasKnownCompatibilityIssuesWith(Object reason);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Android Version Too Old'**
  String get androidVersionTooOld;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your Android version does not support the required WebView features.\n\n{reason}'**
  String yourAndroidVersionDoesNotSupportThe(Object reason);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView Test Failed'**
  String get webviewTestFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The WebView compatibility test failed on your device.\n\n{reason}'**
  String theWebviewCompatibilityTestFailedOnYour(Object reason);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView Not Available'**
  String get webviewNotAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to initialize WebView on your device.\n\n{reason}'**
  String unableToInitializeWebviewOnYourDevice(Object reason);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WebView2 Runtime Missing'**
  String get webview2RuntimeMissing;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Microsoft Edge WebView2 Runtime is required to display the skin on Windows. Install it and restart the app.'**
  String get microsoftEdgeWebview2RuntimeIsRequiredTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Compatibility Issue'**
  String get compatibilityIssue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You can use an external browser instead:'**
  String get youCanUseAnExternalBrowserInstead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dashboard'**
  String get dashboard;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Show address'**
  String get showAddress;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install WebView2'**
  String get installWebview2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Retry Compatibility Check'**
  String get retryCompatibilityCheck;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Ignore and load anyway'**
  String get ignoreAndLoadAnyway;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to open browser. Please open {url} manually.'**
  String unableToOpenBrowserPleaseOpenManually(Object url);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Error opening browser: {error}'**
  String errorOpeningBrowser(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking device compatibility...'**
  String get checkingDeviceCompatibility;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reloading skin...'**
  String get reloadingSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Web Interface'**
  String get webInterface;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin actions'**
  String get skinActions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for skin updates'**
  String get checkingForSkinUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install skin'**
  String get installSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Go to skin'**
  String get goToSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Active Skin'**
  String get activeSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Choose and manage your skins'**
  String get chooseAndManageYourSkins;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin server running'**
  String get skinServerRunning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin server stopped'**
  String get skinServerStopped;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Open in browser'**
  String get openInBrowser2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stop server'**
  String get stopServer;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Start server'**
  String get startServer;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remove {skin}'**
  String remove(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Live-edit from folder...'**
  String get liveEditFromFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'save the selected skin'**
  String get saveTheSelectedSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remove skin?'**
  String get removeSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remove \"{skin}\"? This cannot be undone.'**
  String removeThisCannotBeUndone(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get remove2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin removed, but the skin server could not restart'**
  String get skinRemovedButTheSkinServerCould;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to remove skin: {error}'**
  String failedToRemoveSkin(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Full storage access granted'**
  String get fullStorageAccessGranted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Grant full storage access to live-edit skins from external folders without copying.'**
  String get grantFullStorageAccessToLiveEdit;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Grant Storage Access'**
  String get grantStorageAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'no default skin is saved'**
  String get noDefaultSkinIsSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{savedDefault} is still the saved default'**
  String isStillTheSavedDefault(Object savedDefault);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{servedMessage}, but saving it as the default skin failed; {savedState}'**
  String butSavingItAsTheDefaultSkin(Object servedMessage, Object savedState);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin server restarted with {skin}'**
  String skinServerRestartedWith(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to restart skin server: {error}'**
  String failedToRestartSkinServer(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Please select a skin first'**
  String get pleaseSelectASkinFirst;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin server started with {skin}'**
  String skinServerStartedWith(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to start skin server: {error}'**
  String failedToStartSkinServer(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Custom skin installed'**
  String get customSkinInstalled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Custom skin installed and loaded'**
  String get customSkinInstalledAndLoaded;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'install the skin'**
  String get installTheSkin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install from GitHub Release'**
  String get installFromGithubRelease;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install from GitHub Branch'**
  String get installFromGithubBranch;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Repository'**
  String get repository;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Asset name (optional)'**
  String get assetNameOptional;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Installation target'**
  String get installationTarget;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install as a new copy'**
  String get installAsANewCopy;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Adopt {skin} ({id})'**
  String adopt(Object skin, Object id);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install'**
  String get install;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin installed from GitHub'**
  String get skinInstalledFromGithub;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Live-editing from {selectedDirectory}'**
  String liveEditingFrom(Object selectedDirectory);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'index.html not found in selected folder'**
  String get indexHtmlNotFoundInSelectedFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin updates completed'**
  String get skinUpdatesCompleted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'check for skin updates'**
  String get checkForSkinUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get local;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub release {group}/{group2}'**
  String githubRelease2(Object group, Object group2);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub branch {group}/{group2}@{group3}'**
  String githubBranch2(Object group, Object group2, Object group3);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'URL {redacted}'**
  String url(Object redacted);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bundled'**
  String get bundled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'User-installed'**
  String get userInstalled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shot publishing'**
  String get shotPublishing;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No skin can publish shots without asking. Each publication asks for confirmation.'**
  String get noSkinCanPublishShotsWithoutAsking;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'These skins can make your shots public on decentespresso.com without asking.'**
  String get theseSkinsCanMakeYourShotsPublic;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Revoke'**
  String get revoke;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Password sign-in is no longer available for this account.'**
  String get passwordSignInIsNoLongerAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign-in is temporarily unavailable. Restart Decaid and try again.'**
  String get signInIsTemporarilyUnavailableRestartDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get email;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get password;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Login'**
  String get login;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign in with Decent'**
  String get signInWithDecent;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not securely save your sign-in. Check the app installation.'**
  String get decaidCouldNotSecurelySaveYourSign;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Signed in. Some previous account credentials could not be removed yet, so Decaid retries this the next time it starts.'**
  String get signedInSomePreviousAccountCredentialsCould;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No web browser is available. Install or open a browser, then try again.'**
  String get noWebBrowserIsAvailableInstallOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Port 8721 is used by another app. Close it, then try again.'**
  String get port8721IsUsedByAnotherApp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign-in timed out. Try again.'**
  String get signInTimedOutTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign-in may not have completed. Check your account before trying again.'**
  String get signInMayNotHaveCompletedCheck;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign-in was cancelled. Try again.'**
  String get signInWasCancelledTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign-in could not be completed. Try again.'**
  String get signInCouldNotBeCompletedTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Another Decent account is linked. Unlink it before signing in again.'**
  String get anotherDecentAccountIsLinkedUnlinkIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your linked account could not be verified, so nothing changed. Try again or unlink the account.'**
  String get yourLinkedAccountCouldNotBeVerified;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Login failed. Check your email and password.'**
  String get loginFailedCheckYourEmailAndPassword;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Network error. Check your connection and try again.'**
  String get networkErrorCheckYourConnectionAndTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This token can install, replace, configure and remove plugins and skins, and approve new plugin permissions. Anyone who holds it can run code on this device. It is sent unencrypted over HTTP, so use it only on a network you trust.'**
  String get thisTokenCanInstallReplaceConfigureAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'plugin and skin management'**
  String get pluginAndSkinManagement;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'read + write'**
  String get readWrite;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'New API token'**
  String get newApiToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get name;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'e.g. my-laptop'**
  String get eGMyLaptop;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Manage plugins and skins'**
  String get managePluginsAndSkins;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Instead of account proxy access (extensions:manage).'**
  String get insteadOfAccountProxyAccessExtensionsManage;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow write access'**
  String get allowWriteAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Permit POST/PUT through the proxy.'**
  String get permitPostPutThroughTheProxy;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get create;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copy your token now'**
  String get copyYourTokenNow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This is the only time the token is shown. Store it securely.'**
  String get thisIsTheOnlyTimeTheToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get done;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Revoke \"{label}\"?'**
  String revoke2(Object label);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Clients using this token will stop working.'**
  String get clientsUsingThisTokenWillStopWorking;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'API access tokens'**
  String get apiAccessTokens;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Named tokens let scripts and external tools call the account proxy without seeing your credentials, or manage plugins and skins.'**
  String get namedTokensLetScriptsAndExternalTools;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No tokens yet.'**
  String get noTokensYet;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid could not confirm this account was removed from the device. Try again before linking an account.'**
  String get decaidCouldNotConfirmThisAccountWas;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account unlinked from Decaid. Sign out of the Decent website in the browser Decaid opened, then return here. Decaid cannot confirm the website sign-out.'**
  String get accountUnlinkedFromDecaidSignOutOf;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account unlinked from Decaid, but no browser opened the Decent website sign-out page, so the website may still be signed in.'**
  String get accountUnlinkedFromDecaidButNoBrowser;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account unlinked from Decaid. Your Decent website session has not been changed. You can sign out of the website separately. Your next Decaid sign-in will require fresh authentication.'**
  String get accountUnlinkedFromDecaidYourDecentWebsite;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account unlinked from Decaid.'**
  String get accountUnlinkedFromDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Retry unlink'**
  String get retryUnlink;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign out of Decent website'**
  String get signOutOfDecentWebsite;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account needs signing in again'**
  String get accountNeedsSigningInAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unlink Account'**
  String get unlinkAccount;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Browser sign-in'**
  String get browserSignIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Move this account to browser sign-in. Signing in for the same account keeps your registered machines. Until then your existing session keeps working.'**
  String get moveThisAccountToBrowserSignIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decent Account'**
  String get decentAccount2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Logged In'**
  String get loggedIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Link Your Account'**
  String get linkYourAccount;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Link your Decent Espresso account to verify your machine serial number and access additional features.'**
  String get linkYourDecentEspressoAccountToVerify;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Share app logs with Decent Support'**
  String get shareAppLogsWithDecentSupport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sends app logs from the previous 24 hours, then hourly, to help us fix problems and improve our machines. Includes your machine\'s serial number, model, voltage setting, and warm-up times. Sharing stops automatically after 7 days.'**
  String get sendsAppLogsFromThePrevious24;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Support logs'**
  String get supportLogs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Uploading'**
  String get uploading;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload now'**
  String get uploadNow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Publish shot?'**
  String get publishShot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{skinLabel} wants to make a shot public on decentespresso.com.'**
  String wantsToMakeAShotPublicOn(Object skinLabel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Always allow'**
  String get alwaysAllow;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Publish'**
  String get publish;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine {serial}, shot {shotId}'**
  String machineShot(Object serial, Object shotId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Anyone with the link will be able to view this shot.'**
  String get anyoneWithTheLinkWillBeAble;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'\"Always allow\" lets {skinLabel} publish future shots without asking. You can revoke this on the Account page.'**
  String alwaysAllowLetsPublishFutureShotsWithout(Object skinLabel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decent account access'**
  String get decentAccountAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{callerLabel} wants to use your linked Decent account.'**
  String wantsToUseYourLinkedDecentAccount(Object callerLabel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This request may come from another device on your local network.'**
  String get thisRequestMayComeFromAnotherDevice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Log Level'**
  String get logLevel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Warning'**
  String get warning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Info'**
  String get info;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Fine'**
  String get fine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Finest'**
  String get finest;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin dispatch timing'**
  String get pluginDispatchTiming;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shares timing statistics via the local API until disabled or restarted.'**
  String get sharesTimingStatisticsViaTheLocalApi;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Gateway Mode'**
  String get gatewayMode;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin composition (diagnostic)'**
  String get skinCompositionDiagnostic;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'HC (default)'**
  String get hcDefault;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'TLHC (HC fallback)'**
  String get tlhcHcFallback;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Composition setting could not be saved.'**
  String get compositionSettingCouldNotBeSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Experimental Features'**
  String get experimentalFeatures;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Smart Step Advance'**
  String get smartStepAdvance;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'When a profile step has both a weight and firmware exit condition, defer the weight-based advance to avoid racing the DE1 and skipping a step. Disable if you experience unexpected step behavior.'**
  String get whenAProfileStepHasBothA;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use MTU value of 517'**
  String get useMtuValueOf517;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Will try to negotiate a larger MTU value for Bluetooth connections. '**
  String get willTryToNegotiateALargerMtu;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Firmware'**
  String get firmware2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Simulated Devices'**
  String get simulatedDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Mock DE1: GHC on'**
  String get mockDe1GhcOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Simulated WebViews'**
  String get simulatedWebviews;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Simulated Device'**
  String get simulatedDevice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Native WebView'**
  String get nativeWebview;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Debug view'**
  String get debugView;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Exit Decaid'**
  String get exitDecaid;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset onboarding'**
  String get resetOnboarding;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Run the setup screens again on the next cold launch. Your account, consent, plugins, devices, skins and data are kept.'**
  String get runTheSetupScreensAgainOnThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reset onboarding?'**
  String get resetOnboarding2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Setup screens will run on the next cold launch of Decaid. Your account, consent choices, plugins, devices, skins, profiles and data are kept, and this session keeps running until you close the app.'**
  String get setupScreensWillRunOnTheNext;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not save the onboarding reset. Try again.'**
  String get couldNotSaveTheOnboardingResetTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Setup screens will run on the next cold launch.'**
  String get setupScreensWillRunOnTheNext2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Resize the window and spoof viewport/touch APIs to preview skins as they appear on Decent tablets.'**
  String get resizeTheWindowAndSpoofViewportTouch;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use this machine\'s real WebView, no spoofing.'**
  String get useThisMachinesRealWebviewNoSpoofing;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Full'**
  String get full;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tracking'**
  String get tracking;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Control how external skins interact with the machine'**
  String get controlHowExternalSkinsInteractWithThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Learn more'**
  String get learnMore;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'External skins control the machine. This app adds weight tracking and stops the shot at your target. (Used by most skins.)'**
  String get externalSkinsControlTheMachineThisApp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'External skins fully control the machine, including stopping the shot. This app only displays status.'**
  String get externalSkinsFullyControlTheMachineIncluding;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This app controls the machine directly. External skins can\'t. (Legacy.)'**
  String get thisAppControlsTheMachineDirectlyExternal;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Data Management'**
  String get dataManagement;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export & Backup'**
  String get exportBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Create backups of your data or export specific items'**
  String get createBackupsOfYourDataOrExport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export Full Backup'**
  String get exportFullBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export Shots'**
  String get exportShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import & Restore'**
  String get importRestore;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Restore data from a previous backup'**
  String get restoreDataFromAPreviousBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Full Backup'**
  String get importFullBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Shots (JSON)'**
  String get importShotsJson;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use \"Import Shots (JSON)\" for legacy shot exports — single JSON files or arrays of shot records.'**
  String get useImportShotsJsonForLegacyShot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Privacy & Feedback'**
  String get privacyFeedback;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Control data sharing and send feedback'**
  String get controlDataSharingAndSendFeedback;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Anonymous crash reporting'**
  String get anonymousCrashReporting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Share anonymized crash reports and diagnostics to help fix connectivity issues'**
  String get shareAnonymizedCrashReportsAndDiagnosticsTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing full backup...'**
  String get preparingFullBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Backup shared'**
  String get backupShared;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Full backup exported successfully'**
  String get fullBackupExportedSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to export full backup: {value}'**
  String failedToExportFullBackup(Object value);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save the backup to this device or share it with another app'**
  String get saveTheBackupToThisDeviceOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Share…'**
  String get share;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save to device'**
  String get saveToDevice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Choose where to save backup'**
  String get chooseWhereToSaveBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing logs...'**
  String get preparingLogs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No log files found'**
  String get noLogFilesFound;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Logs exported successfully'**
  String get logsExportedSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preparing shots export...'**
  String get preparingShotsExport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to export shots: {error}'**
  String failedToExportShots(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Choose where to save shots'**
  String get chooseWhereToSaveShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Shots exported successfully'**
  String get shotsExportedSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Backup'**
  String get importBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Choose how to handle data that already exists'**
  String get chooseHowToHandleDataThatAlready;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skip existing'**
  String get skipExisting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Overwrite existing'**
  String get overwriteExisting;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Importing backup...'**
  String get importingBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to import backup: {error}'**
  String failedToImportBackup(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select shots JSON file'**
  String get selectShotsJsonFile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to access file'**
  String get failedToAccessFile;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Importing shots...'**
  String get importingShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Successfully imported {count} shot} other{Successfully imported {count} shots}}'**
  String successfullyImportedShots(int count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import failed: {error}'**
  String importFailed(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copying files...'**
  String get copyingFiles2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select the De1App folder'**
  String get selectTheDe1appFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scan failed: {error}'**
  String scanFailed(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No De1App data found in this folder'**
  String get noDe1appDataFoundInThisFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Importing...'**
  String get importing;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Please wait...'**
  String get pleaseWait;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{key}: {imported} imported, {skipped} skipped'**
  String importedSkipped(Object key, Object imported, Object skipped);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'  Error: {error}'**
  String error2(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'  Warning: {warning}'**
  String warning2(Object warning);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get gotIt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use gateway mode when you drive the machine from an external skin — a web dashboard, browser, or another tablet.'**
  String get useGatewayModeWhenYouDriveThe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Mon'**
  String get mon;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tue'**
  String get tue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Wed'**
  String get wed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Thu'**
  String get thu;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Fri'**
  String get fri;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sat'**
  String get sat;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sun'**
  String get sun;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter a number of minutes'**
  String get enterANumberOfMinutes;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto sleep & wake'**
  String get autoSleepWake;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Let the machine sleep when idle and wake on a schedule.'**
  String get letTheMachineSleepWhenIdleAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Put the machine to sleep after a period of inactivity (0 = disabled). The timer resets whenever the machine is used.'**
  String get putTheMachineToSleepAfterA;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Set'**
  String get setLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Wake schedule'**
  String get wakeSchedule;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Schedule times for the machine to automatically wake up. Useful for having the machine ready when you start your day.'**
  String get scheduleTimesForTheMachineToAutomatically;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Keeping awake until {context}'**
  String keepingAwakeUntil(Object context);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Add Schedule'**
  String get addSchedule;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Every day'**
  String get everyDay;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Keep awake for'**
  String get keepAwakeFor;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Maximum is 720 minutes (12 hours)'**
  String get maximumIs720Minutes12Hours;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'How long to keep the machine on after waking up, even if nobody uses it. After this time, the regular timeout decides when it goes to sleep.'**
  String get howLongToKeepTheMachineOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tap to select specific days'**
  String get tapToSelectSpecificDays;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Display Off'**
  String get displayOff;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Manual control only, no automatic power management'**
  String get manualControlOnlyNoAutomaticPowerManagement;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Turn off scale display when machine sleeps'**
  String get turnOffScaleDisplayWhenMachineSleeps;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Disconnect scale completely when machine sleeps'**
  String get disconnectScaleCompletelyWhenMachineSleeps;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The selected file does not appear to be a normal Decaid backup. If it is De1App data, extract the archive, use Import from De1App, and select the de1plus folder.'**
  String get theSelectedFileDoesNotAppearTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The server returned status {statusCode}.'**
  String theServerReturnedStatus(Object statusCode);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Partially Complete'**
  String get importPartiallyComplete;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Import Completed with Errors'**
  String get importCompletedWithErrors;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update Available'**
  String get updateAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String version2(Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Current version: {currentVersion}'**
  String currentVersion(Object currentVersion);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Pre-release'**
  String get preRelease;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'What\'s new'**
  String get whatsNew;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This update is no longer available.'**
  String get thisUpdateIsNoLongerAvailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Installation is not authorized. Allow Decaid to install apps, then retry.'**
  String get installationIsNotAuthorizedAllowDecaidTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Downloading update…'**
  String get downloadingUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Downloading update… {progress}%'**
  String downloadingUpdate2(Object progress);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Installing update...'**
  String get installingUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update installation started. Follow the on-screen prompts.'**
  String get updateInstallationStartedFollowTheOnScreen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get download;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'download the app update'**
  String get downloadTheAppUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update installation started. Please follow the on-screen prompts.'**
  String get updateInstallationStartedPleaseFollowTheOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'install the app update'**
  String get installTheAppUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update {version}'**
  String update(Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Installing update…'**
  String get installingUpdate2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Copyright © 2025-2026 Decent Espresso'**
  String get copyright20252026DecentEspresso;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'check for app updates'**
  String get checkForAppUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'download the skins'**
  String get downloadTheSkins;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Charging Mode'**
  String get chargingMode;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Smart charging manages the battery level to extend its lifespan. Instead of always charging to 100%, it keeps the battery within a target range.'**
  String get smartChargingManagesTheBatteryLevelTo;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Maximize battery lifespan (45–55%)'**
  String get maximizeBatteryLifespan4555;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Balanced (40–80%)'**
  String get balanced4080;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Always ready (80–95%)'**
  String get alwaysReady8095;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Overnight charging'**
  String get overnightCharging;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Top up before bedtime, then pause charging overnight to reduce battery wear.'**
  String get topUpBeforeBedtimeThenPauseCharging;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bedtime'**
  String get bedtime;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Wake-up time'**
  String get wakeUpTime;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'2 hours before sleep: hover at 80%. 30 minutes before sleep: charge to 95%. Sleep to morning: no charging.'**
  String get n2HoursBeforeSleepHoverAt80;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Low battery protection'**
  String get lowBatteryProtection;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'If the battery drops to 15% or lower, charging turns on automatically — whatever the settings above say.'**
  String get ifTheBatteryDropsTo15Or;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The no-charge window is {hours} hours. The tablet battery may drain significantly during this period.'**
  String theNoChargeWindowIsHoursThe(Object hours);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The tablet will charge normally whenever connected to power. No battery management is applied.'**
  String get theTabletWillChargeNormallyWheneverConnected;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Best for battery lifespan. Keeps the battery between 45% and 55%, minimizing wear from deep cycles.'**
  String get bestForBatteryLifespanKeepsTheBattery;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'A good balance between battery health and availability. Charges up to 80% and stops until it drops to 40%.'**
  String get aGoodBalanceBetweenBatteryHealthAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Keeps the battery topped up between 80% and 95%. Best when the tablet needs to be ready to unplug at any time.'**
  String get keepsTheBatteryToppedUpBetween80;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter a GitHub personal access token before saving.'**
  String get enterAGithubPersonalAccessTokenBefore;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Pasted token (not saved)'**
  String get pastedTokenNotSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Saved token'**
  String get savedToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not test token. Try again.'**
  String get couldNotTestTokenTryAgain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking secure storage…'**
  String get checkingSecureStorage;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stored token cannot be read'**
  String get storedTokenCannotBeRead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unknown (storage unavailable)'**
  String get unknownStorageUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Configured'**
  String get configured;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Not configured'**
  String get notConfigured;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub personal access token'**
  String get githubPersonalAccessToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Optional. Stored securely on this device and used for all Decaid GitHub API requests. Feedback issues and attachment gists will be attributed to the token owner.'**
  String get optionalStoredSecurelyOnThisDeviceAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Status: {status}'**
  String status(Object status);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Personal access token'**
  String get personalAccessToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Paste a token; it will not be shown again'**
  String get pasteATokenItWillNotBe;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Replace'**
  String get replace;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Testing token...'**
  String get testingToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Test token'**
  String get testToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'For Decaid feedback, create a personal access token (classic) with public_repo for public issues, plus gist only for logs/screenshots. The broader repo scope also works but grants private-repository access and is not needed for Decaid. GitHub limits fine-grained token writes to public organization repositories when you are not a member. Such tokens can authenticate and read metadata, but are not generally suitable for external contributors creating Decaid issues. A token is optional for public app, skin and plugin update checks. Feedback is posted as your GitHub account. Set an expiry and keep your token private.'**
  String get forDecaidFeedbackCreateAPersonalAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Create classic token'**
  String get createClassicToken;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Token documentation'**
  String get tokenDocumentation;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is available'**
  String versionIsAvailable(Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not check for updates'**
  String get couldNotCheckForUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin actions'**
  String get pluginActions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for plugin updates'**
  String get checkingForPluginUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Install plugin'**
  String get installPlugin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Refresh plugins'**
  String get refreshPlugins;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugins unavailable'**
  String get pluginsUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No plugins installed'**
  String get noPluginsInstalled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'by {author} • v{version}'**
  String byV(Object author, Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unload'**
  String get unload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Load'**
  String get load;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Reload'**
  String get reload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Permissions:'**
  String get permissions2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin will auto-load on startup'**
  String get pluginWillAutoLoadOnStartup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin will not auto-load on startup'**
  String get pluginWillNotAutoLoadOnStartup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to set auto-load: {error}'**
  String failedToSetAutoLoad(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-load on startup'**
  String get autoLoadOnStartup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{plugin} may now control the machine'**
  String mayNowControlTheMachine(Object plugin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{plugin} can no longer control the machine'**
  String canNoLongerControlTheMachine(Object plugin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to change machine control: {error}'**
  String failedToChangeMachineControl(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow machine control (start/stop shots, change machine settings and calibration)'**
  String get allowMachineControlStartStopShotsChange;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin loaded successfully'**
  String get pluginLoadedSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin unloaded'**
  String get pluginUnloaded;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin reloaded'**
  String get pluginReloaded;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to {action} plugin: {error}'**
  String failedToPlugin(Object action, Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub release {repo} @ {releaseTag}'**
  String githubRelease3(Object repo, Object releaseTag);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub branch {repo}@{branch} ({commit})'**
  String githubBranch3(Object repo, Object branch, Object commit);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Local ZIP snapshot'**
  String get localZipSnapshot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Local folder snapshot'**
  String get localFolderSnapshot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Local source write'**
  String get localSourceWrite;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **' • checked {checked}'**
  String checked(Object checked);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Last update failed: {lastError}'**
  String lastUpdateFailed(Object lastError);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update to {version} is unavailable: {value}'**
  String updateToIsUnavailable(Object version, Object value);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bundled update to {bundledVersion} is unavailable: {update}'**
  String bundledUpdateToIsUnavailable(Object bundledVersion, Object update);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update to {version} needs approval: {pending}'**
  String updateToNeedsApproval(Object version, Object pending);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get review;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update {plugin} to {version}?'**
  String updateTo(Object plugin, Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This update requests new permissions:'**
  String get thisUpdateRequestsNewPermissions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Current permissions: {wireName}'**
  String currentPermissions(Object wireName);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Approve and update'**
  String get approveAndUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin updated'**
  String get pluginUpdated;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'update the plugin'**
  String get updateThePlugin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin update check done'**
  String get pluginUpdateCheckDone;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'check for plugin updates'**
  String get checkForPluginUpdates;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin installed'**
  String get pluginInstalled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'install the plugin'**
  String get installThePlugin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin installed successfully'**
  String get pluginInstalledSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow {candidate} to manage plugins and skins?'**
  String allowToManagePluginsAndSkins(Object candidate);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow and install'**
  String get allowAndInstall;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Removed settings: {removed}'**
  String removedSettings(Object removed);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Replace {installed} {version} with {version2}?'**
  String replaceWith(Object installed, Object version, Object version2);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This version comes from a different source than the installed one.'**
  String get thisVersionComesFromADifferentSource;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'It requests new permissions:'**
  String get itRequestsNewPermissions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The installed manifest cannot be read. Repair it or clear all settings, including passwords, to replace this plugin.'**
  String get theInstalledManifestCannotBeReadRepair;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Replace and clear all settings'**
  String get replaceAndClearAllSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{approve}, clear passwords'**
  String clearPasswords(Object approve);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{approve}, keep passwords'**
  String keepPasswords(Object approve);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remove Plugin'**
  String get removePlugin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Are you sure you want to remove plugin \"{pluginId}\"?'**
  String areYouSureYouWantToRemove(Object pluginId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Plugin removed successfully'**
  String get pluginRemovedSuccessfully;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'remove the plugin'**
  String get removeThePlugin;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This plugin has no configurable settings'**
  String get thisPluginHasNoConfigurableSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{manifest} Settings'**
  String settings2(Object manifest);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Value saved'**
  String get valueSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter secure value...'**
  String get enterSecureValue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Clear saved value'**
  String get clearSavedValue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enabled'**
  String get enabled;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter a number...'**
  String get enterANumber;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select a value...'**
  String get selectAValue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter value...'**
  String get enterValue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Default: {defaultValue}'**
  String defaultLabel(Object defaultValue);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Settings saved'**
  String get settingsSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to save settings: {error}'**
  String failedToSaveSettings(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking account status'**
  String get checkingAccountStatus;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account status unavailable'**
  String get accountStatusUnavailable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Not Logged In'**
  String get notLoggedIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Account settings'**
  String get accountSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The plugin holds stored passwords or tokens. Keep them for the new version, or clear them and set the plugin up again.'**
  String get thePluginHoldsStoredPasswordsOrTokens;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'manage.extensions lets this plugin install, replace, configure and remove plugins and skins on this device, including on instruction from a remote server, and approve new permissions for any plugin, itself included. Allow it only for a plugin you trust completely.'**
  String get manageExtensionsLetsThisPluginInstallReplace;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enter up to 32 host names, such as decent.lan.'**
  String get enterUpTo32HostNamesSuch;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allowed host names saved.'**
  String get allowedHostNamesSaved;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not save the host names.'**
  String get couldNotSaveTheHostNames;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not save the security setting. Try again.'**
  String get couldNotSaveTheSecuritySettingTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Protected mode (ON)'**
  String get protectedModeOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Compatibility mode (OFF)'**
  String get compatibilityModeOff;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Require authorization for extension management'**
  String get requireAuthorizationForExtensionManagement;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Require an extensions:manage API token, or an approved plugin grant, before extensions and extension settings can be changed.'**
  String get requireAnExtensionsManageApiTokenOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Anyone can manage extensions'**
  String get anyoneCanManageExtensions;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'While protection is off, anyone who can reach the management API on this device\'s network, or a plugin that is allowed to call it, can install, modify, approve and remove extensions, approve permission escalations and change extension settings.'**
  String get whileProtectionIsOffAnyoneWhoCan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Compatibility mode keeps Home Assistant, MCP clients, skins and other existing integrations working without tokens. It is a compatibility tradeoff, not a security guarantee.'**
  String get compatibilityModeKeepsHomeAssistantMcpClients;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upgrade notice'**
  String get upgradeNotice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Decaid 0.9.3 removes the always-on extension-management protection that shipped in 0.9.2, for both new and existing installations. Fleet and café operators should turn this setting on and apply network restrictions.'**
  String get decaid093RemovesTheAlways;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'What protected mode covers'**
  String get whatProtectedModeCovers;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Installing, updating, removing, approving permission escalations and changing extension settings all require a valid extensions:manage API token or an approved plugin grant.'**
  String get installingUpdatingRemovingApprovingPermissionEscalationsAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The same token is required for raw machine access, firmware updates, calibration, advanced machine settings and machine settings reset over the API, so skins cannot use those screens while protection is on.'**
  String get theSameTokenIsRequiredForRaw;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Tokens are bearer credentials sent over plain HTTP on port 8080, so anyone on the same network can observe them; HTTPS for the web server is proposed in #925. Other REST and WebSocket APIs are not covered by this setting, and optional full API authentication is tracked in #1135.'**
  String get tokensAreBearerCredentialsSentOverPlain;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allowed host names'**
  String get allowedHostNames;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The API and skins answer the device IP address, localhost, .local names and this device\'s own name. Add other names here, for example a router DNS name or a reverse proxy upstream name. Adding a name also trusts browser pages on the device’s skin, API and docs ports to call the API using the same host name. Only add names that you control.'**
  String get theApiAndSkinsAnswerTheDevice;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save host names'**
  String get saveHostNames;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'API tokens'**
  String get apiTokens;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Create and revoke extensions:manage tokens'**
  String get createAndRevokeExtensionsManageTokens;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Café and commercial device provisioning'**
  String get cafAndCommercialDeviceProvisioning;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Securing a tablet on a shared or commercial network'**
  String get securingATabletOnASharedOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-connect Machine'**
  String get autoConnectMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-connect Scale'**
  String get autoConnectScale;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to save scale preference.'**
  String get unableToSaveScalePreference;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-connect Grinder'**
  String get autoConnectGrinder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Other device settings'**
  String get otherDeviceSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No auto-connect'**
  String get noAutoConnect;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No USB serial number'**
  String get noUsbSerialNumber;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No {emptyLabel} currently known. Connect to devices first, then return here to set a preference.'**
  String noCurrentlyKnownConnectToDevicesFirst(Object emptyLabel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Battery: {batteryLevel}% (device-reported)'**
  String batteryDeviceReported(Object batteryLevel);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Device settings'**
  String get deviceSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to open device settings.'**
  String get unableToOpenDeviceSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preference saved. Takes effect on next app start.'**
  String get preferenceSavedTakesEffectOnNextApp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Looks up the published DE1 stable firmware release. It does not read your machine and it cannot install firmware.'**
  String get looksUpThePublishedDe1StableFirmware;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for published firmware'**
  String get checkingForPublishedFirmware2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking for published firmware...'**
  String get checkingForPublishedFirmware3;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Published release {releaseVersion}'**
  String publishedRelease(Object releaseVersion);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This check does not tell you what firmware is installed on your machine.'**
  String get thisCheckDoesNotTellYouWhat;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No firmware published for DE1 stable.'**
  String get noFirmwarePublishedForDe1Stable;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Previously observed: no firmware published'**
  String get previouslyObservedNoFirmwarePublished;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Previously observed: release {releaseVersion}'**
  String previouslyObservedRelease(Object releaseVersion);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checked {checkedAt}'**
  String checked2(Object checkedAt);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This earlier result is not current.'**
  String get thisEarlierResultIsNotCurrent;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{year}-{month}-{day} {hour}:{minute} UTC'**
  String utc(Object year, Object month, Object day, Object hour, Object minute);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your DE1 is running firmware older than 1337. Older firmware can occasionally skip the first profile step, and the bundled profiles no longer include the workaround. Update your DE1 to firmware 1358 or newer.'**
  String get yourDe1IsRunningFirmwareOlderThan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Saved notifications could not be loaded. Stored data was preserved.'**
  String get savedNotificationsCouldNotBeLoadedStored;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Notifications could not be saved. Please try again.'**
  String get notificationsCouldNotBeSavedPleaseTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not open notification action'**
  String get couldNotOpenNotificationAction;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Your Decent account uses password sign-in. Switch to browser sign-in with your preferred method on the Decent website, without keeping your password in Decaid. Your current login keeps working until you switch.'**
  String get yourDecentAccountUsesPasswordSignIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update sign-in'**
  String get updateSignIn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Update available: {version}'**
  String updateAvailable2(Object version);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not check for updates. Please try again.'**
  String get couldNotCheckForUpdatesPleaseTry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Checking...'**
  String get checking2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Close notification list'**
  String get closeNotificationList;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Go to notification center'**
  String get goToNotificationCenter;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No notifications'**
  String get noNotifications;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Awaiting confirmation'**
  String get awaitingConfirmation;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Notifications ({count} unread)'**
  String notificationsUnread(Object count);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sign in under Decent Account to send feedback.'**
  String get signInUnderDecentAccountToSend;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Send Feedback'**
  String get sendFeedback2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Please enter a description.'**
  String get pleaseEnterADescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Save Feedback Report'**
  String get saveFeedbackReport;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Report saved to: {result}'**
  String reportSavedTo(Object result);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to export report: {error}'**
  String failedToExportReport(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You must be logged in to your Decent account to submit feedback. Sign in under Decent Account. Feedback will be submitted as a public GitHub issue. Decent Support receives the issue link. Only the support message ID, when available, is added to the public issue.'**
  String get youMustBeLoggedInToYour;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get type;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select type...'**
  String get selectType;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Description'**
  String get description;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Describe your feedback...'**
  String get describeYourFeedback;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Include application logs'**
  String get includeApplicationLogs;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Logs will be uploaded as a private Gist'**
  String get logsWillBeUploadedAsAPrivate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Include system information'**
  String get includeSystemInformation;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'App version, platform, and OS version'**
  String get appVersionPlatformAndOsVersion;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Screenshots ({count}/{maxScreenshots})'**
  String screenshots(Object count, Object maxScreenshots);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Attach'**
  String get attach;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Export as HTML instead'**
  String get exportAsHtmlInstead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback submitted!'**
  String get feedbackSubmitted;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Issue #{issueNumber}'**
  String issue(Object issueNumber);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'View on GitHub'**
  String get viewOnGithub;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Submit'**
  String get submit;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unable to skip step: {error}'**
  String unableToSkipStep(Object error);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Time: {shotStartTime}s'**
  String timeS(Object shotStartTime);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GT: {groupTemperature}℃'**
  String gt(Object groupTemperature);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'WF: {weightFlow}g/s'**
  String wfGS(Object weightFlow);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Preheat'**
  String get preheat;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get unknown;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Step {lastFrame}'**
  String step(Object lastFrame);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Freq: {difference}ms'**
  String freqMs(Object difference);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Profile: {title}'**
  String profile(Object title);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target weight: {targetYield}g'**
  String targetWeightG(Object targetYield);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stop Shot'**
  String get stopShot;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skip Step'**
  String get skipStep;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Step: {step}'**
  String step2(Object step);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to extend steam duration'**
  String get failedToExtendSteamDuration;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'ST: {steamTemperature}℃'**
  String st(Object steamTemperature);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stop Steam'**
  String get stopSteam;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Remaining: {remainingTime} seconds'**
  String remainingSeconds(Object remainingTime);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Steam Flow: {steamFlow} ml/s'**
  String steamFlowMlS(Object steamFlow);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to retire stale machine {machine}.'**
  String failedToRetireStaleMachine(Object machine);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to retire stale scale {scale}.'**
  String failedToRetireStaleScale(Object scale);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Attached machine {id} failed to connect.'**
  String attachedMachineFailedToConnect(Object id);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Make sure the machine is powered on and the USB cable is seated, then try again.'**
  String get makeSureTheMachineIsPoweredOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth is turned off.'**
  String get bluetoothIsTurnedOff;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Turn Bluetooth on to scan for Bluetooth devices.'**
  String get turnBluetoothOnToScanForBluetooth;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth permission was denied.'**
  String get bluetoothPermissionWasDenied;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Go to Settings > Privacy & Security > Bluetooth and enable permission for Decaid.'**
  String get goToSettingsPrivacySecurityBluetoothAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine {machine} did not respond within {connectTimeout}s.'**
  String machineDidNotRespondWithinS(Object machine, Object connectTimeout);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine {machine} failed to connect.'**
  String machineFailedToConnect(Object machine);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Try again. If the problem persists, power-cycle the machine.'**
  String get tryAgainIfTheProblemPersistsPower;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Make sure the DE1 is powered on and in range, then retry.'**
  String get makeSureTheDe1IsPoweredOn;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scale {scale} did not respond within {connectTimeout}s.'**
  String scaleDidNotRespondWithinS(Object scale, Object connectTimeout);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scale {scale} failed to connect.'**
  String scaleFailedToConnect(Object scale);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Try again. If the problem persists, power-cycle the scale.'**
  String get tryAgainIfTheProblemPersistsPower2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Wake the scale and try again. If the problem persists, toggle Bluetooth off and on.'**
  String get wakeTheScaleAndTryAgainIf;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Machine disconnected unexpectedly.'**
  String get machineDisconnectedUnexpectedly;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check the machine is powered on and in range, then reconnect.'**
  String get checkTheMachineIsPoweredOnAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Scale disconnected unexpectedly.'**
  String get scaleDisconnectedUnexpectedly;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The scale may have powered off or moved out of range. Wake the scale and reconnect.'**
  String get theScaleMayHavePoweredOffOr;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to start Bluetooth scan.'**
  String get failedToStartBluetoothScan;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Grant Bluetooth permission in system settings and retry.'**
  String get grantBluetoothPermissionInSystemSettingsAnd;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Check that Bluetooth is enabled and retry.'**
  String get checkThatBluetoothIsEnabledAndRetry;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not read the GitHub credential. Open Advanced Settings to replace or remove it.'**
  String get couldNotReadTheGithubCredentialOpen;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not verify your Decent account. Check your connection and try again.'**
  String get couldNotVerifyYourDecentAccountCheck;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'You must be logged in to your Decent account to submit feedback.'**
  String get youMustBeLoggedInToYour2;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback service is not configured. Open Advanced Settings to add a GitHub token or build with a feedback token.'**
  String get feedbackServiceIsNotConfiguredOpenAdvanced;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Failed to create GitHub issue'**
  String get failedToCreateGithubIssue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.'**
  String get githubRejectedTheConfiguredCredentialOpenAdvanced;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub response rejected for security reasons.'**
  String get githubResponseRejectedForSecurityReasons;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Startup'**
  String get startup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'a newer version'**
  String get aNewerVersion;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'load'**
  String get actionLoad;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'unload'**
  String get actionUnload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'reload'**
  String get actionReload;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'remove'**
  String get actionRemove;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'settings'**
  String get actionSettings;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'read'**
  String get scopeRead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'unknown'**
  String get unknownValue;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This plugin requires Decaid {minimum} or later. You are running {current}.'**
  String pluginRequiresDecaid(Object minimum, Object current);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'send feedback'**
  String get sendFeedbackAction;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'machines'**
  String get wordMachines;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'scales'**
  String get wordScales;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'grinders'**
  String get wordGrinders;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'devices'**
  String get wordDevices;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'clean'**
  String get wordClean;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'dirty'**
  String get wordDirty;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'after a restart.'**
  String get afterARestart;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'after a reconnect.'**
  String get afterAReconnect;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'in an earlier verification.'**
  String get inAnEarlierVerification;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'profiles'**
  String get wordProfiles;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'shots'**
  String get wordShots;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'entities'**
  String get wordEntities;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'backup'**
  String get wordBackup;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'the plugin holds stored passwords or tokens'**
  String get pluginHoldsSecrets;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Invalid GitHub repo format. Use: owner/repo'**
  String get skinRepoFormat;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No .zip asset found in release'**
  String get skinNoZipAsset;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The selected skin installation cannot be adopted.'**
  String get skinCannotAdopt;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'No safe installation directory is available for this skin.'**
  String get skinNoSafeDirectory;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Unsafe skin id: must be a single safe path component'**
  String get skinUnsafeId;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The file is not a valid skin archive.'**
  String get skinInvalidArchive;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin archive is damaged and could not be extracted.'**
  String get skinDamagedArchive;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin archive does not contain any files.'**
  String get skinEmptyArchive;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin package declares a reserved skin id.'**
  String get skinReservedId;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin package does not contain an index.html file.'**
  String get skinNoIndex;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin manifest is not valid JSON.'**
  String get skinManifestNotJson;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The server returned an invalid backup archive.'**
  String get backupInvalidArchive;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not access the selected file.'**
  String get backupCannotAccess;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The server response is too large.'**
  String get backupTooLarge;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Serial {serial}'**
  String serialNumberValue(Object serial);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'installed build {build}'**
  String installedBuildValue(Object build);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'adds {permissions}'**
  String addsPermissions(Object permissions);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Asset not found: {asset}'**
  String skinAssetNotFound(Object asset);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin not found: {skin}'**
  String skinNotFound(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" is not a managed local installation.'**
  String skinNotManaged(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" is already associated with a source.'**
  String skinAlreadyHasSource(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bundled skin \"{skin}\" cannot be adopted.'**
  String skinBundledCannotAdopt(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" can only be adopted by a package that declares its manifest id \"{manifestId}\".'**
  String skinAdoptManifestOnly(Object skin, Object manifestId);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" declares \"{manifestId}\", but the downloaded package declares \"{received}\".'**
  String skinDeclaresOther(Object skin, Object manifestId, Object received);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" is reserved for another bundled source and cannot be adopted by {source}.'**
  String skinReservedOther(Object skin, Object source);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" declares \"{manifestId}\", which does not match its reserved manifest id \"{reserved}\".'**
  String skinReservedMismatch(Object skin, Object manifestId, Object reserved);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" is reserved for a bundled source and cannot be adopted by {source}.'**
  String skinReservedBundled(Object skin, Object source);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source} provides the manifest id \"{manifestId}\", not \"{expected}\".'**
  String skinProvidesOther(Object source, Object manifestId, Object expected);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source} is already associated with the installed skin \"{skin}\".'**
  String skinSourceInUse(Object source, Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The installed skin \"{skin}\" changed before the installation completed.'**
  String skinChangedDuringInstall(Object skin);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source} is already the source of more than one installed skin ({skins}), so an update cannot be matched to one skin. {advice}'**
  String skinSourceAmbiguous(Object source, Object skins, Object advice);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'{source} provides the installed skin \"{skin}\", but the downloaded package declares a different skin id (\"{received}\"). {advice}'**
  String skinSourceIdMismatch(
    Object source,
    Object skin,
    Object received,
    Object advice,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Skin \"{skin}\" is already installed from {source}, so {rejected} instead of replacing it. Two sources cannot provide the same skin id: {advice}'**
  String skinCrossSource(
    Object skin,
    Object source,
    Object rejected,
    Object advice,
  );

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The skin manifest has an invalid \"{field}\" value.'**
  String skinManifestInvalidValue(Object field);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'grams'**
  String get unitGrams;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'min'**
  String get unitMinutes;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Helps the machine’s flow estimate match your scale, with automatic calibration or a manual value for each profile. Supervise calibration changes.'**
  String get pluginAutoFlowCalDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Enable flow calibration'**
  String get pluginAutoFlowCalEnabledLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Allow automatic and manual flow calibration on the connected DE1. Make changes between shots and wait for each change to finish.'**
  String get pluginAutoFlowCalEnabledHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Use the dcamp forum inside decaid'**
  String get pluginDcampDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Generates optimized espresso profiles based on bean and grind characteristics. Configure settings to match your current beans, then connect to the profileGenerated WebSocket event to receive the computed profile. The UI can also upload the generated profile to your library and load it onto the connected machine. http://localhost:8080/api/v1/plugins/decent-profile.reaplugin/ui'**
  String get pluginDecentProfileDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Roast degree'**
  String get pluginDecentProfileRoastDegreeLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Roast degree. Options: Light Roast, Medium-Light Roast, Medium Roast, Medium-Dark Roast, Dark Roast'**
  String get pluginDecentProfileRoastDegreeHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Roast quality'**
  String get pluginDecentProfileRoastQualityLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Roast quality. Options: Underdevelopped, Smoky or overroasted, Outstanding, I have no idea'**
  String get pluginDecentProfileRoastQualityHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bean origin'**
  String get pluginDecentProfileOriginLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bean origin. Options: Kenya, Ethiopia, Other Africa, Colombia, Other America, Other'**
  String get pluginDecentProfileOriginHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Flavours to highlight'**
  String get pluginDecentProfileHighlightLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'What to highlight. Options: Body / Mouthfeel, Sweetness and acidity, Floral and fruity flavors, Chocolate and nuts flavors, I\'m not sure'**
  String get pluginDecentProfileHighlightHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Flavours to avoid'**
  String get pluginDecentProfileAvoidLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'What to avoid. Options: Sourness or high acidity, Bitterness or astringency, Nothing in particular'**
  String get pluginDecentProfileAvoidHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Target strength'**
  String get pluginDecentProfileStrengthLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Desired strength. Options: Allongé (4.5 - 5.5% TDS), Low intensity (7.0 - 7.5% TDS), 7.5 - 8.0% TDS, 8.0 - 8.5% TDS, 8.5 - 9.0% TDS, Average intensity (9.0 - 9.5% TDS), 9.5 - 10% TDS, 10.5 - 11.5% TDS, High intensity (11.5 - 12.5% TDS)'**
  String get pluginDecentProfileStrengthHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Basket type'**
  String get pluginDecentProfileBasketLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Basket type. Options: High precision double (Decent, VST), Single (Decent 7g, LM Strada 7g), High precision + paper filter below the puck, Reneka Micro-Sieve or IMS Super Fine'**
  String get pluginDecentProfileBasketHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dose'**
  String get pluginDecentProfileDoseLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Dose. Options: 9 g, 9,5 g, 10 g, 11 g, 12 g, 13 g, 14 g, 15 g, 16 g, 17 g, 18 g, 19 g, 20 g, 21 g, 22 g, 23 g, 24 g'**
  String get pluginDecentProfileDoseHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Puck prep quality'**
  String get pluginDecentProfilePuckPrepLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Puck prep quality. Options: Can be improved, OK, I am not sure'**
  String get pluginDecentProfilePuckPrepHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Profile title'**
  String get pluginDecentProfileProfileTitleLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Profile title used in the output file (default: \"Your Next Decent Profile\")'**
  String get pluginDecentProfileProfileTitleHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Output format'**
  String get pluginDecentProfileProfileFormatLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Output format: legacy-tcl or json-v2 (default: legacy-tcl)'**
  String get pluginDecentProfileProfileFormatHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'UI layout'**
  String get pluginDecentProfileLayoutLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'UI layout. Options: baseline (two-column workspace, Inter font, orange accent) or decent (single-column stacked, green accent). Default: decent'**
  String get pluginDecentProfileLayoutHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Bean, grinder, and equipment management for Decent Espresso'**
  String get pluginDye2Description;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Displays Decent application and machine settings in an embeddable HTML page. http://localhost:8080/api/v1/plugins/settings.reaplugin/ui'**
  String get pluginSettingsDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-refresh interval'**
  String get pluginSettingsRefreshIntervalLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Auto-refresh interval in seconds (0 to disable)'**
  String get pluginSettingsRefreshIntervalHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Uploads your espresso shots to your Decent account at decentespresso.com and catches up eligible local shots while the machine is idle. Uses captured machine identity when available and the connected real machine for legacy shots. Off by default: enable Upload shots automatically to opt in.'**
  String get pluginShotUploadDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload shots automatically when they finish (opt-in; off by default)'**
  String get pluginShotUploadAutoUploadHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Only upload shots longer than this many seconds (skips flushes)'**
  String get pluginShotUploadLengthThresholdHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Examines current machine state and reports estimated time until it\'s ready for brewing'**
  String get pluginTimeToReadyDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Stabilisation time'**
  String get pluginTimeToReadyStabilisationLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Time in minutes after machine has heated up, to be considered truly ready. Only shown here as example'**
  String get pluginTimeToReadyStabilisationHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Uploads shots to Visualizer and syncs your edited shot metadata back'**
  String get pluginVisualizerDescription;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Visualizer username'**
  String get pluginVisualizerUsernameLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Visualiser username'**
  String get pluginVisualizerUsernameHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Visualizer password'**
  String get pluginVisualizerPasswordLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Visualiser password'**
  String get pluginVisualizerPasswordHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Upload shots automatically'**
  String get pluginVisualizerAutoUploadLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Minimum shot length'**
  String get pluginVisualizerLengthThresholdLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Only upload shots that are longer than the threshold (in seconds)'**
  String get pluginVisualizerLengthThresholdHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sync edits back from Visualizer'**
  String get pluginVisualizerBackSyncLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sync metadata you edit on Visualizer (notes, TDS, EY, enjoyment, bean/grinder) back onto your local shots. Only your own uploaded shots are touched.'**
  String get pluginVisualizerBackSyncHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Back-sync check interval'**
  String get pluginVisualizerBackSyncIntervalSecondsLabel;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'How often to check Visualizer for back-sync changes (in seconds, minimum 60)'**
  String get pluginVisualizerBackSyncIntervalSecondsHelp;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get optionNone;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub credential storage failed. Check device secure storage and try again.'**
  String get githubStorageFailed;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The update changed. Review its permissions again.'**
  String get updateChangedReview;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select a folder ending in .reaplugin.'**
  String get selectReapluginFolder;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Access to the selected folder was denied. Select it again and allow file access.'**
  String get folderAccessDenied;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'The server returned an invalid response.'**
  String get serverInvalidResponse;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Sensor'**
  String get wordSensor;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Replay'**
  String get wordReplay;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback was created, but Decent Support linking did not finish. Check your connection; the issue is available on GitHub.'**
  String get feedbackLinkUnfinished;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback was created, but GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.'**
  String get feedbackCredentialRejected;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback was created, but Decent Support linking could not read the issue. Check GitHub Issues permission; the issue is available on GitHub.'**
  String get feedbackLinkCannotRead;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Feedback was created, but Decent Support linking could not update the issue. Check GitHub Issues permission; the issue is available on GitHub.'**
  String get feedbackLinkCannotUpdate;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'GitHub returned an invalid attachment URL. Retry or uncheck logs/remove screenshots.'**
  String get feedbackInvalidAttachment;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Could not upload attachments. Check Gists write permission, then retry or uncheck logs/remove screenshots.{advice}'**
  String feedbackAttachmentsFailed(Object advice);

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Translation'**
  String get translation;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Flag Wrong Translations'**
  String get flagWrongTranslations;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Shows a flag button on most pages. Tap it, then tap the text you want to correct. Drag the button if it is in the way. Hidden on skin, shot, steam and machine debug pages, and while the machine is running. Turns off when the app closes.'**
  String get flagWrongTranslationsHelp;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Tap the text that is wrong'**
  String get tapTheWrongText;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'That text can\'t be reported. Only the app\'s own texts can be corrected here, not names, account details or typed text.'**
  String get thatTextCantBeSelected;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Suggest a Better Translation'**
  String get suggestATranslation;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Sent as a public GitHub issue: everything shown below will be public. You must be logged in to your Decent account.'**
  String get suggestATranslationNotice;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'English text'**
  String get englishText;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Current text'**
  String get currentTranslation;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Better text'**
  String get betterTranslation;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Enter a text that differs from the current one.'**
  String get enterADifferentTranslation;

  /// Translation reporting. Needs native review.
  ///
  /// In en, this message translates to:
  /// **'Keep these parts unchanged: {parts}'**
  String keepThesePartsUnchanged(String parts);

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Select your machine'**
  String get selectYourMachine;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'This machine does not report a serial number or machine model. Link your Decent account so Decaid can identify it.'**
  String get machineNeedsAccountToBeIdentified;

  /// Not in the DE1 translation sheet; zh and zh_Hant need native review.
  ///
  /// In en, this message translates to:
  /// **'Link account'**
  String get linkAccount;

  /// Button on a plugin card that opens the plugin's declared setup surface.
  ///
  /// In en, this message translates to:
  /// **'Set up'**
  String get pluginSetUpSurface;

  /// Button on a plugin card that opens the plugin's declared diagnostics surface.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get pluginDiagnosticsSurface;

  /// Snackbar shown when a plugin surface cannot be opened.
  ///
  /// In en, this message translates to:
  /// **'Unable to open {pluginName}'**
  String unableToOpenPluginSurface(Object pluginName);

  /// Badge on a plugin card while the plugin's setup notice is active.
  ///
  /// In en, this message translates to:
  /// **'Needs setup'**
  String get pluginNeedsSetup;

  /// Title of the dialog opened from the machine-control notification's Review action.
  ///
  /// In en, this message translates to:
  /// **'Allow {pluginName} to control the machine?'**
  String machineControlReviewTitle(Object pluginName);

  /// Body of the dialog opened from the machine-control notification's Review action.
  ///
  /// In en, this message translates to:
  /// **'It will be able to start and stop shots and change machine settings and calibration. You can change this later in Settings > Plugins.'**
  String get machineControlReviewBody;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['de', 'en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when language+script codes are specified.
  switch (locale.languageCode) {
    case 'zh':
      {
        switch (locale.scriptCode) {
          case 'Hant':
            return AppLocalizationsZhHant();
        }
        break;
      }
  }

  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'de':
      return AppLocalizationsDe();
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
