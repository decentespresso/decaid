import 'package:reaprime/src/localization/app_localizations.dart';

extension LocalizedMessage on AppLocalizations {
  String message(String english) {
    final exact = _messages[english];
    if (exact != null) return exact(this);
    final failure = _failure.firstMatch(english);
    if (failure != null) {
      return '${couldnt(message(failure[1]!))} ${message(failure[2]!)}';
    }
    for (final (pattern, localize) in _patterns) {
      final match = pattern.firstMatch(english);
      if (match != null) return localize(this, match);
    }
    return english;
  }
}

final _failure = RegExp(r"^Couldn't (.+?)\. (.+)$", dotAll: true);

final _messages = <String, String Function(AppLocalizations)>{
  'Feedback was created, but Decent Support linking did not finish. Check your connection; the issue is available on GitHub.':
      (l) => l.feedbackLinkUnfinished,
  'Feedback was created, but GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.':
      (l) => l.feedbackCredentialRejected,
  'Feedback was created, but Decent Support linking could not read the issue. Check GitHub Issues permission; the issue is available on GitHub.':
      (l) => l.feedbackLinkCannotRead,
  'Feedback was created, but Decent Support linking could not update the issue. Check GitHub Issues permission; the issue is available on GitHub.':
      (l) => l.feedbackLinkCannotUpdate,
  'GitHub returned an invalid attachment URL. Retry or uncheck logs/remove screenshots.':
      (l) => l.feedbackInvalidAttachment,
  'Helps the machine’s flow estimate match your scale, with automatic calibration or a manual value for each profile. Supervise calibration changes.':
      (l) => l.pluginAutoFlowCalDescription,
  'Enable flow calibration': (l) => l.pluginAutoFlowCalEnabledLabel,
  'Allow automatic and manual flow calibration on the connected DE1. Make changes between shots and wait for each change to finish.':
      (l) => l.pluginAutoFlowCalEnabledHelp,
  'Use the dcamp forum inside decaid': (l) => l.pluginDcampDescription,
  'Generates optimized espresso profiles based on bean and grind characteristics. Configure settings to match your current beans, then connect to the profileGenerated WebSocket event to receive the computed profile. The UI can also upload the generated profile to your library and load it onto the connected machine. http://localhost:8080/api/v1/plugins/decent-profile.reaplugin/ui':
      (l) => l.pluginDecentProfileDescription,
  'Roast degree': (l) => l.pluginDecentProfileRoastDegreeLabel,
  'Roast degree. Options: Light Roast, Medium-Light Roast, Medium Roast, Medium-Dark Roast, Dark Roast':
      (l) => l.pluginDecentProfileRoastDegreeHelp,
  'Roast quality': (l) => l.pluginDecentProfileRoastQualityLabel,
  'Roast quality. Options: Underdevelopped, Smoky or overroasted, Outstanding, I have no idea':
      (l) => l.pluginDecentProfileRoastQualityHelp,
  'Bean origin': (l) => l.pluginDecentProfileOriginLabel,
  'Bean origin. Options: Kenya, Ethiopia, Other Africa, Colombia, Other America, Other':
      (l) => l.pluginDecentProfileOriginHelp,
  'Flavours to highlight': (l) => l.pluginDecentProfileHighlightLabel,
  "What to highlight. Options: Body / Mouthfeel, Sweetness and acidity, Floral and fruity flavors, Chocolate and nuts flavors, I'm not sure":
      (l) => l.pluginDecentProfileHighlightHelp,
  'Flavours to avoid': (l) => l.pluginDecentProfileAvoidLabel,
  'What to avoid. Options: Sourness or high acidity, Bitterness or astringency, Nothing in particular':
      (l) => l.pluginDecentProfileAvoidHelp,
  'Target strength': (l) => l.pluginDecentProfileStrengthLabel,
  'Desired strength. Options: Allongé (4.5 - 5.5% TDS), Low intensity (7.0 - 7.5% TDS), 7.5 - 8.0% TDS, 8.0 - 8.5% TDS, 8.5 - 9.0% TDS, Average intensity (9.0 - 9.5% TDS), 9.5 - 10% TDS, 10.5 - 11.5% TDS, High intensity (11.5 - 12.5% TDS)':
      (l) => l.pluginDecentProfileStrengthHelp,
  'Basket type': (l) => l.pluginDecentProfileBasketLabel,
  'Basket type. Options: High precision double (Decent, VST), Single (Decent 7g, LM Strada 7g), High precision + paper filter below the puck, Reneka Micro-Sieve or IMS Super Fine':
      (l) => l.pluginDecentProfileBasketHelp,
  'Dose': (l) => l.pluginDecentProfileDoseLabel,
  'Dose. Options: 9 g, 9,5 g, 10 g, 11 g, 12 g, 13 g, 14 g, 15 g, 16 g, 17 g, 18 g, 19 g, 20 g, 21 g, 22 g, 23 g, 24 g':
      (l) => l.pluginDecentProfileDoseHelp,
  'Puck prep quality': (l) => l.pluginDecentProfilePuckPrepLabel,
  'Puck prep quality. Options: Can be improved, OK, I am not sure': (l) =>
      l.pluginDecentProfilePuckPrepHelp,
  'Profile title': (l) => l.pluginDecentProfileProfileTitleLabel,
  'Profile title used in the output file (default: "Your Next Decent Profile")':
      (l) => l.pluginDecentProfileProfileTitleHelp,
  'Output format': (l) => l.pluginDecentProfileProfileFormatLabel,
  'Output format: legacy-tcl or json-v2 (default: legacy-tcl)': (l) =>
      l.pluginDecentProfileProfileFormatHelp,
  'UI layout': (l) => l.pluginDecentProfileLayoutLabel,
  'UI layout. Options: baseline (two-column workspace, Inter font, orange accent) or decent (single-column stacked, green accent). Default: decent':
      (l) => l.pluginDecentProfileLayoutHelp,
  'Bean, grinder, and equipment management for Decent Espresso': (l) =>
      l.pluginDye2Description,
  'Displays Decent application and machine settings in an embeddable HTML page. http://localhost:8080/api/v1/plugins/settings.reaplugin/ui':
      (l) => l.pluginSettingsDescription,
  'Auto-refresh interval': (l) => l.pluginSettingsRefreshIntervalLabel,
  'Auto-refresh interval in seconds (0 to disable)': (l) =>
      l.pluginSettingsRefreshIntervalHelp,
  'Uploads your espresso shots to your Decent account at decentespresso.com and catches up eligible local shots while the machine is idle. Uses captured machine identity when available and the connected real machine for legacy shots. Off by default: enable Upload shots automatically to opt in.':
      (l) => l.pluginShotUploadDescription,
  'Upload shots automatically when they finish (opt-in; off by default)': (l) =>
      l.pluginShotUploadAutoUploadHelp,
  'Only upload shots longer than this many seconds (skips flushes)': (l) =>
      l.pluginShotUploadLengthThresholdHelp,
  "Examines current machine state and reports estimated time until it's ready for brewing":
      (l) => l.pluginTimeToReadyDescription,
  'Stabilisation time': (l) => l.pluginTimeToReadyStabilisationLabel,
  'Time in minutes after machine has heated up, to be considered truly ready. Only shown here as example':
      (l) => l.pluginTimeToReadyStabilisationHelp,
  'Uploads shots to Visualizer and syncs your edited shot metadata back': (l) =>
      l.pluginVisualizerDescription,
  'Visualizer username': (l) => l.pluginVisualizerUsernameLabel,
  'Visualiser username': (l) => l.pluginVisualizerUsernameHelp,
  'Visualizer password': (l) => l.pluginVisualizerPasswordLabel,
  'Visualiser password': (l) => l.pluginVisualizerPasswordHelp,
  'Upload shots automatically': (l) => l.pluginVisualizerAutoUploadLabel,
  'Minimum shot length': (l) => l.pluginVisualizerLengthThresholdLabel,
  'Only upload shots that are longer than the threshold (in seconds)': (l) =>
      l.pluginVisualizerLengthThresholdHelp,
  'Sync edits back from Visualizer': (l) => l.pluginVisualizerBackSyncLabel,
  'Sync metadata you edit on Visualizer (notes, TDS, EY, enjoyment, bean/grinder) back onto your local shots. Only your own uploaded shots are touched.':
      (l) => l.pluginVisualizerBackSyncHelp,
  'Back-sync check interval': (l) =>
      l.pluginVisualizerBackSyncIntervalSecondsLabel,
  'How often to check Visualizer for back-sync changes (in seconds, minimum 60)':
      (l) => l.pluginVisualizerBackSyncIntervalSecondsHelp,
  'None': (l) => l.optionNone,
  'GitHub credential storage failed. Check device secure storage and try again.':
      (l) => l.githubStorageFailed,
  'The update changed. Review its permissions again.': (l) =>
      l.updateChangedReview,
  'Select a folder ending in .reaplugin.': (l) => l.selectReapluginFolder,
  'Access to the selected folder was denied. Select it again and allow file access.':
      (l) => l.folderAccessDenied,
  'The server returned an invalid response.': (l) => l.serverInvalidResponse,
  'Sensor': (l) => l.wordSensor,
  'Replay': (l) => l.wordReplay,
  'machines': (l) => l.wordMachines,
  'scales': (l) => l.wordScales,
  'grinders': (l) => l.wordGrinders,
  'devices': (l) => l.wordDevices,
  'clean': (l) => l.wordClean,
  'dirty': (l) => l.wordDirty,
  'after a restart.': (l) => l.afterARestart,
  'after a reconnect.': (l) => l.afterAReconnect,
  'in an earlier verification.': (l) => l.inAnEarlierVerification,
  'profiles': (l) => l.wordProfiles,
  'shots': (l) => l.wordShots,
  'entities': (l) => l.wordEntities,
  'backup': (l) => l.wordBackup,
  'the plugin holds stored passwords or tokens': (l) => l.pluginHoldsSecrets,
  'Invalid GitHub repo format. Use: owner/repo': (l) => l.skinRepoFormat,
  'No .zip asset found in release': (l) => l.skinNoZipAsset,
  'The selected skin installation cannot be adopted.': (l) => l.skinCannotAdopt,
  'No safe installation directory is available for this skin.': (l) =>
      l.skinNoSafeDirectory,
  'Unsafe skin id: must be a single safe path component': (l) => l.skinUnsafeId,
  'The file is not a valid skin archive.': (l) => l.skinInvalidArchive,
  'The skin archive is damaged and could not be extracted.': (l) =>
      l.skinDamagedArchive,
  'The skin archive does not contain any files.': (l) => l.skinEmptyArchive,
  'The skin package declares a reserved skin id.': (l) => l.skinReservedId,
  'The skin package does not contain an index.html file.': (l) => l.skinNoIndex,
  'The skin manifest is not valid JSON.': (l) => l.skinManifestNotJson,
  'The server returned an invalid backup archive.': (l) =>
      l.backupInvalidArchive,
  'Could not access the selected file.': (l) => l.backupCannotAccess,
  'The server response is too large.': (l) => l.backupTooLarge,
  'grams': (l) => l.unitGrams,
  'min': (l) => l.unitMinutes,
  "Startup": (l) => l.startup,
  "load": (l) => l.actionLoad,
  "unload": (l) => l.actionUnload,
  "reload": (l) => l.actionReload,
  "remove": (l) => l.actionRemove,
  "settings": (l) => l.actionSettings,
  "read": (l) => l.scopeRead,
  "unknown": (l) => l.unknownValue,
  "send feedback": (l) => l.sendFeedbackAction,
  "Preparing this Decaid for a new owner": (l) =>
      l.preparingThisDecaidForANewOwner,
  "Prepared for a new owner": (l) => l.preparedForANewOwner,
  "Ready to start for its new owner": (l) => l.readyToStartForItsNewOwner,
  "Decaid recovery state could not be read": (l) =>
      l.decaidRecoveryStateCouldNotBeRead,
  "A reset to hand this device to a new owner started and did not finish. Decaid only continues once that reset is resumed and verified, so no mixed-owner state is shown.":
      (l) => l.aResetToHandThisDeviceTo,
  "The reset finished. Normal startup stays blocked until the handoff is acknowledged.":
      (l) => l.theResetFinishedNormalStartupStaysBlocked,
  "Close Decaid. This process must not consume its own handoff.": (l) =>
      l.closeDecaidThisProcessMustNotConsume,
  "An earlier process prepared this device, so it is eligible for guarded customer startup. Decaid will not start the customer setup by itself, because the marker alone does not prove the previous owner data was erased.":
      (l) => l.anEarlierProcessPreparedThisDeviceSo,
  "The new-owner recovery record is unreadable or ambiguous. Decaid fails closed rather than starting with unknown ownership.":
      (l) => l.theNewOwnerRecoveryRecordIsUnreadable,
  "Flow": (l) => l.flow,
  "Pressure": (l) => l.pressure,
  "Target flow": (l) => l.targetFlow,
  "Target pressure": (l) => l.targetPressure,
  "Group temp": (l) => l.groupTemp,
  "Mix temp": (l) => l.mixTemp,
  "Target group temp": (l) => l.targetGroupTemp,
  "Target mix temp": (l) => l.targetMixTemp,
  "Steam temp": (l) => l.steamTemp,
  "A secure connection could not be established. Try again later.": (l) =>
      l.aSecureConnectionCouldNotBeEstablished,
  "The connection took too long. Try again.": (l) =>
      l.theConnectionTookTooLongTryAgain,
  "Check your internet connection and try again.": (l) =>
      l.checkYourInternetConnectionAndTryAgain,
  "Some updates couldn't be completed.": (l) => l.someUpdatesCouldntBeCompleted,
  "Check the affected items and try again.": (l) =>
      l.checkTheAffectedItemsAndTryAgain,
  "The downloaded data or package is invalid. Check the source and try again.":
      (l) => l.theDownloadedDataOrPackageIsInvalid,
  "Check storage space and file permissions, then try again.": (l) =>
      l.checkStorageSpaceAndFilePermissionsThen,
  "Try again.": (l) => l.tryAgain,
  "Bug Report": (l) => l.bugReport,
  "Translation": (l) => l.translation,
  "Feature Request": (l) => l.featureRequest,
  "Question": (l) => l.question,
  "Other": (l) => l.other,
  "View": (l) => l.view,
  "Android setup": (l) => l.androidSetup,
  "Welcome": (l) => l.welcome,
  "Welcome screen": (l) => l.welcomeScreen,
  "Welcome to Decaid": (l) => l.welcomeToDecaid,
  "Control your Decent espresso machine, manage profiles, and track your shots — right here or from any device on your network.":
      (l) => l.controlYourDecentEspressoMachineManageProfiles,
  "Coming from De1App? You can import your data next.": (l) =>
      l.comingFromDe1appYouCanImportYour,
  "Get Started": (l) => l.getStarted,
  "White DE1 on a sunlit wooden table": (l) => l.whiteDe1OnASunlitWoodenTable,
  "Decent account": (l) => l.decentAccount,
  "Shot upload": (l) => l.shotUpload,
  "Permissions": (l) => l.permissions,
  "Import data": (l) => l.importData,
  "Connect devices": (l) => l.connectDevices,
  "Hidden": (l) => l.hidden,
  "Not started": (l) => l.notStarted,
  "Viewed": (l) => l.viewed,
  "Completed": (l) => l.completed,
  "Skipped": (l) => l.skipped,
  "Blocked": (l) => l.blocked,
  "Needs attention": (l) => l.needsAttention,
  "Setup step": (l) => l.setupStep,
  "Retry": (l) => l.retry,
  "storing shots": (l) => l.storingShots,
  "Storage error": (l) => l.storageError,
  "Profile import error": (l) => l.profileImportError,
  "Settings import error": (l) => l.settingsImportError,
  "Parse error": (l) => l.parseError,
  "Skip device setup": (l) => l.skipDeviceSetup,
  "You can connect your machine later from the dashboard.": (l) =>
      l.youCanConnectYourMachineLaterFrom,
  "Continue": (l) => l.continueLabel,
  "Upload your shot history to your account at decentespresso.com. Look back, compare and share them with ease.":
      (l) => l.uploadYourShotHistoryToYourAccount,
  "You can change this later in Settings.": (l) =>
      l.youCanChangeThisLaterInSettings,
  "Photo unavailable": (l) => l.photoUnavailable,
  "Is your machine powered on?": (l) => l.isYourMachinePoweredOn,
  "Make sure your Decent Espresso machine is turned on and has finished its startup sequence.":
      (l) => l.makeSureYourDecentEspressoMachineIs,
  "Yes, it's on": (l) => l.yesItsOn,
  "Bluetooth Permission Required": (l) => l.bluetoothPermissionRequired,
  "Is Bluetooth enabled?": (l) => l.isBluetoothEnabled,
  "Decaid needs Bluetooth permission to discover your espresso machine. Go to Settings > Privacy & Security > Bluetooth and enable it for Decaid.":
      (l) => l.decaidNeedsBluetoothPermissionToDiscoverYour,
  "Is another app connected?": (l) => l.isAnotherAppConnected,
  "Only one app can connect to your machine via Bluetooth at a time. Close any other apps connected to the machine (e.g., De1App) and try again.":
      (l) => l.onlyOneAppCanConnectToYour,
  "I've closed other apps": (l) => l.iveClosedOtherApps,
  "Check System Bluetooth Settings": (l) => l.checkSystemBluetoothSettings,
  "On macOS, if your DE1 appears as \"Connected\" in System Settings > Bluetooth, the system may hide it from app-level scans. Disconnect it there, then try scanning again.":
      (l) => l.onMacosIfYourDe1AppearsAs,
  "I've checked": (l) => l.iveChecked,
  "Continue to Dashboard": (l) => l.continueToDashboard,
  "No Bluetooth Devices Found": (l) => l.noBluetoothDevicesFound,
  "No Bluetooth devices were detected at all": (l) =>
      l.noBluetoothDevicesWereDetectedAtAll,
  "Connection Failed": (l) => l.connectionFailed,
  "Preferred Machine Not Found": (l) => l.preferredMachineNotFound,
  "Your preferred machine wasn't found during the scan": (l) =>
      l.yourPreferredMachineWasntFoundDuringThe,
  "No Decent Machines Found": (l) => l.noDecentMachinesFound,
  "Import Complete": (l) => l.importComplete,
  "Settings": (l) => l.settings,
  "Data": (l) => l.data,
  "Devices": (l) => l.devices,
  "Skins": (l) => l.skins,
  "Bengle Details": (l) => l.bengleDetails,
  "DE1 Details": (l) => l.de1Details,
  "Decaid could not verify all compatibility requirements for this update. If you are unsure, contact Decent support before continuing.":
      (l) => l.decaidCouldNotVerifyAllCompatibilityRequirements,
  "This release is the build the machine already runs.": (l) =>
      l.thisReleaseIsTheBuildTheMachine,
  "This release is older than the build the machine runs.": (l) =>
      l.thisReleaseIsOlderThanTheBuild,
  "Decaid could not read the installed build.": (l) =>
      l.decaidCouldNotReadTheInstalledBuild,
  "Decaid could not read the installed source revision.": (l) =>
      l.decaidCouldNotReadTheInstalledSource,
  "Decaid could not read the machine serial.": (l) =>
      l.decaidCouldNotReadTheMachineSerial,
  "Decaid could not verify compatibility.": (l) =>
      l.decaidCouldNotVerifyCompatibility,
  "Waiting for the upload to start…": (l) => l.waitingForTheUploadToStart,
  "Estimating…": (l) => l.estimating,
  "Upload sent. Waiting for the machine to verify it.": (l) =>
      l.uploadSentWaitingForTheMachineTo,
  "This screen is not connected to the machine it was opened for.": (l) =>
      l.thisScreenIsNotConnectedToThe,
  "The machine has no active connection to install over.": (l) =>
      l.theMachineHasNoActiveConnectionTo,
  "The machine did not answer its own identity read.": (l) =>
      l.theMachineDidNotAnswerItsOwn,
  "The connection changed during the machine identity check.": (l) =>
      l.theConnectionChangedDuringTheMachineIdentity,
  "The machine did not report its serial number.": (l) =>
      l.theMachineDidNotReportItsSerial,
  "The machine did not report that it is a Bengle.": (l) =>
      l.theMachineDidNotReportThatIt,
  "The connection was replaced since this screen was opened. Nothing was written.":
      (l) => l.theConnectionWasReplacedSinceThisScreen,
  "The machine did not report which firmware build it runs, so the change this attempt would make cannot be named. Nothing was written.":
      (l) => l.theMachineDidNotReportWhichFirmware,
  "The machine did not report what it is doing, so it is not known to be idle. Nothing was written.":
      (l) => l.theMachineDidNotReportWhatIt,
  "What this app recorded for this machine could not be read.": (l) =>
      l.whatThisAppRecordedForThisMachine,
  "Disconnect": (l) => l.disconnect,
  "Machine": (l) => l.machine,
  "Scale": (l) => l.scale,
  "Dashboard contains app settings and skin selection.": (l) =>
      l.dashboardContainsAppSettingsAndSkinSelection,
  "Swipe inward from either screen edge to open it. With button navigation, reveal the navigation bar and tap Back.":
      (l) => l.swipeInwardFromEitherScreenEdgeTo,
  "Swipe right from the left screen edge to open it.": (l) =>
      l.swipeRightFromTheLeftScreenEdge,
  "Press ⌘D or use View → Back to Dashboard to open it.": (l) =>
      l.pressDOrUseViewBackTo,
  "Open the Windows system menu from the window icon or by right-clicking the title bar, then choose Back to Dashboard.":
      (l) => l.openTheWindowsSystemMenuFromThe,
  "Use system back navigation to open it.": (l) =>
      l.useSystemBackNavigationToOpenIt,
  "A skin switch is already in progress": (l) =>
      l.aSkinSwitchIsAlreadyInProgress,
  "save the selected skin": (l) => l.saveTheSelectedSkin,
  "install the skin": (l) => l.installTheSkin,
  "check for skin updates": (l) => l.checkForSkinUpdates,
  "Local": (l) => l.local,
  "Bundled": (l) => l.bundled,
  "User-installed": (l) => l.userInstalled,
  "No web browser is available. Install or open a browser, then try again.": (
    l,
  ) => l.noWebBrowserIsAvailableInstallOr,
  "Port 8721 is used by another app. Close it, then try again.": (l) =>
      l.port8721IsUsedByAnotherApp,
  "Sign-in timed out. Try again.": (l) => l.signInTimedOutTryAgain,
  "Sign-in may not have completed. Check your account before trying again.": (
    l,
  ) => l.signInMayNotHaveCompletedCheck,
  "Sign-in was cancelled. Try again.": (l) => l.signInWasCancelledTryAgain,
  "Sign-in could not be completed. Try again.": (l) =>
      l.signInCouldNotBeCompletedTry,
  "Another Decent account is linked. Unlink it before signing in again.": (l) =>
      l.anotherDecentAccountIsLinkedUnlinkIt,
  "Your linked account could not be verified, so nothing changed. Try again or unlink the account.":
      (l) => l.yourLinkedAccountCouldNotBeVerified,
  "This token can install, replace, configure and remove plugins and skins, and approve new plugin permissions. Anyone who holds it can run code on this device. It is sent unencrypted over HTTP, so use it only on a network you trust.":
      (l) => l.thisTokenCanInstallReplaceConfigureAnd,
  "plugin and skin management": (l) => l.pluginAndSkinManagement,
  "read + write": (l) => l.readWrite,
  "Share app logs with Decent Support": (l) => l.shareAppLogsWithDecentSupport,
  "Sends app logs from the previous 24 hours, then hourly, to help us fix problems and improve our machines. Includes your machine's serial number, model, voltage setting, and warm-up times. Sharing stops automatically after 7 days.":
      (l) => l.sendsAppLogsFromThePrevious24,
  "Full": (l) => l.full,
  "Tracking": (l) => l.tracking,
  "Disabled": (l) => l.disabled,
  "Mon": (l) => l.mon,
  "Tue": (l) => l.tue,
  "Wed": (l) => l.wed,
  "Thu": (l) => l.thu,
  "Fri": (l) => l.fri,
  "Sat": (l) => l.sat,
  "Sun": (l) => l.sun,
  "Display Off": (l) => l.displayOff,
  "Manual control only, no automatic power management": (l) =>
      l.manualControlOnlyNoAutomaticPowerManagement,
  "Turn off scale display when machine sleeps": (l) =>
      l.turnOffScaleDisplayWhenMachineSleeps,
  "Disconnect scale completely when machine sleeps": (l) =>
      l.disconnectScaleCompletelyWhenMachineSleeps,
  "The selected file does not appear to be a normal Decaid backup. If it is De1App data, extract the archive, use Import from De1App, and select the de1plus folder.":
      (l) => l.theSelectedFileDoesNotAppearTo,
  "Import Partially Complete": (l) => l.importPartiallyComplete,
  "Import Completed with Errors": (l) => l.importCompletedWithErrors,
  "download the app update": (l) => l.downloadTheAppUpdate,
  "install the app update": (l) => l.installTheAppUpdate,
  "check for app updates": (l) => l.checkForAppUpdates,
  "download the skins": (l) => l.downloadTheSkins,
  "update the plugin": (l) => l.updateThePlugin,
  "check for plugin updates": (l) => l.checkForPluginUpdates,
  "install the plugin": (l) => l.installThePlugin,
  "remove the plugin": (l) => l.removeThePlugin,
  "manage.extensions lets this plugin install, replace, configure and remove plugins and skins on this device, including on instruction from a remote server, and approve new permissions for any plugin, itself included. Allow it only for a plugin you trust completely.":
      (l) => l.manageExtensionsLetsThisPluginInstallReplace,
  "Your DE1 is running firmware older than 1337. Older firmware can occasionally skip the first profile step, and the bundled profiles no longer include the workaround. Update your DE1 to firmware 1358 or newer.":
      (l) => l.yourDe1IsRunningFirmwareOlderThan,
  "Saved notifications could not be loaded. Stored data was preserved.": (l) =>
      l.savedNotificationsCouldNotBeLoadedStored,
  "Notifications could not be saved. Please try again.": (l) =>
      l.notificationsCouldNotBeSavedPleaseTry,
  "Could not open notification action": (l) => l.couldNotOpenNotificationAction,
  "Your Decent account uses password sign-in. Switch to browser sign-in with your preferred method on the Decent website, without keeping your password in Decaid. Your current login keeps working until you switch.":
      (l) => l.yourDecentAccountUsesPasswordSignIn,
  "Update sign-in": (l) => l.updateSignIn,
  "Make sure the machine is powered on and the USB cable is seated, then try again.":
      (l) => l.makeSureTheMachineIsPoweredOn,
  "Bluetooth is turned off.": (l) => l.bluetoothIsTurnedOff,
  "Turn Bluetooth on to scan for Bluetooth devices.": (l) =>
      l.turnBluetoothOnToScanForBluetooth,
  "Bluetooth permission was denied.": (l) => l.bluetoothPermissionWasDenied,
  "Go to Settings > Privacy & Security > Bluetooth and enable permission for Decaid.":
      (l) => l.goToSettingsPrivacySecurityBluetoothAnd,
  "Try again. If the problem persists, power-cycle the machine.": (l) =>
      l.tryAgainIfTheProblemPersistsPower,
  "Make sure the DE1 is powered on and in range, then retry.": (l) =>
      l.makeSureTheDe1IsPoweredOn,
  "Try again. If the problem persists, power-cycle the scale.": (l) =>
      l.tryAgainIfTheProblemPersistsPower2,
  "Wake the scale and try again. If the problem persists, toggle Bluetooth off and on.":
      (l) => l.wakeTheScaleAndTryAgainIf,
  "Machine disconnected unexpectedly.": (l) =>
      l.machineDisconnectedUnexpectedly,
  "Check the machine is powered on and in range, then reconnect.": (l) =>
      l.checkTheMachineIsPoweredOnAnd,
  "Scale disconnected unexpectedly.": (l) => l.scaleDisconnectedUnexpectedly,
  "The scale may have powered off or moved out of range. Wake the scale and reconnect.":
      (l) => l.theScaleMayHavePoweredOffOr,
  "Failed to start Bluetooth scan.": (l) => l.failedToStartBluetoothScan,
  "Grant Bluetooth permission in system settings and retry.": (l) =>
      l.grantBluetoothPermissionInSystemSettingsAnd,
  "Check that Bluetooth is enabled and retry.": (l) =>
      l.checkThatBluetoothIsEnabledAndRetry,
  "Could not read the GitHub credential. Open Advanced Settings to replace or remove it.":
      (l) => l.couldNotReadTheGithubCredentialOpen,
  "Could not verify your Decent account. Check your connection and try again.":
      (l) => l.couldNotVerifyYourDecentAccountCheck,
  "You must be logged in to your Decent account to submit feedback.": (l) =>
      l.youMustBeLoggedInToYour2,
  "Feedback service is not configured. Open Advanced Settings to add a GitHub token or build with a feedback token.":
      (l) => l.feedbackServiceIsNotConfiguredOpenAdvanced,
  "Failed to create GitHub issue": (l) => l.failedToCreateGithubIssue,
  "GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.":
      (l) => l.githubRejectedTheConfiguredCredentialOpenAdvanced,
  "GitHub response rejected for security reasons.": (l) =>
      l.githubResponseRejectedForSecurityReasons,
};

final _patterns = <(RegExp, String Function(AppLocalizations, RegExpMatch))>[
  (
    RegExp(
      r'^Could not upload attachments\. Check Gists write permission, then retry or uncheck logs\/remove screenshots\.(.*)$',
      dotAll: true,
    ),
    (l, m) => l.feedbackAttachmentsFailed(l.message(m[1]!)),
  ),
  (
    RegExp(r'^Serial (.+?)$', dotAll: true),
    (l, m) => l.serialNumberValue(l.message(m[1]!)),
  ),
  (
    RegExp(r'^installed build (.+?)$', dotAll: true),
    (l, m) => l.installedBuildValue(l.message(m[1]!)),
  ),
  (
    RegExp(r'^adds (.+?)$', dotAll: true),
    (l, m) => l.addsPermissions(l.message(m[1]!)),
  ),
  (
    RegExp(r'^Asset not found: (.+?)$', dotAll: true),
    (l, m) => l.skinAssetNotFound(l.message(m[1]!)),
  ),
  (
    RegExp(r'^Skin not found: (.+?)$', dotAll: true),
    (l, m) => l.skinNotFound(l.message(m[1]!)),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" is not a managed local installation\.$',
      dotAll: true,
    ),
    (l, m) => l.skinNotManaged(l.message(m[1]!)),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" is already associated with a source\.$',
      dotAll: true,
    ),
    (l, m) => l.skinAlreadyHasSource(l.message(m[1]!)),
  ),
  (
    RegExp(r'^Bundled skin "(.+?)" cannot be adopted\.$', dotAll: true),
    (l, m) => l.skinBundledCannotAdopt(l.message(m[1]!)),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" can only be adopted by a package that declares its manifest id "(.+?)"\.$',
      dotAll: true,
    ),
    (l, m) => l.skinAdoptManifestOnly(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" declares "(.+?)", but the downloaded package declares "(.+?)"\.$',
      dotAll: true,
    ),
    (l, m) => l.skinDeclaresOther(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
    ),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" is reserved for another bundled source and cannot be adopted by (.+?)\.$',
      dotAll: true,
    ),
    (l, m) => l.skinReservedOther(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" declares "(.+?)", which does not match its reserved manifest id "(.+?)"\.$',
      dotAll: true,
    ),
    (l, m) => l.skinReservedMismatch(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
    ),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" is reserved for a bundled source and cannot be adopted by (.+?)\.$',
      dotAll: true,
    ),
    (l, m) => l.skinReservedBundled(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r'^(.+?) provides the manifest id "(.+?)", not "(.+?)"\.$',
      dotAll: true,
    ),
    (l, m) => l.skinProvidesOther(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
    ),
  ),
  (
    RegExp(
      r'^(.+?) is already associated with the installed skin "(.+?)"\.$',
      dotAll: true,
    ),
    (l, m) => l.skinSourceInUse(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r'^The installed skin "(.+?)" changed before the installation completed\.$',
      dotAll: true,
    ),
    (l, m) => l.skinChangedDuringInstall(l.message(m[1]!)),
  ),
  (
    RegExp(
      r'^(.+?) is already the source of more than one installed skin \((.+?)\), so an update cannot be matched to one skin\. (.+?)$',
      dotAll: true,
    ),
    (l, m) => l.skinSourceAmbiguous(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
    ),
  ),
  (
    RegExp(
      r'^(.+?) provides the installed skin "(.+?)", but the downloaded package declares a different skin id \("(.+?)"\)\. (.+?)$',
      dotAll: true,
    ),
    (l, m) => l.skinSourceIdMismatch(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
      l.message(m[4]!),
    ),
  ),
  (
    RegExp(
      r'^Skin "(.+?)" is already installed from (.+?), so (.+?) instead of replacing it\. Two sources cannot provide the same skin id: (.+?)$',
      dotAll: true,
    ),
    (l, m) => l.skinCrossSource(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
      l.message(m[4]!),
    ),
  ),
  (
    RegExp(r'^The skin manifest has an invalid "(.+?)" value\.$', dotAll: true),
    (l, m) => l.skinManifestInvalidValue(l.message(m[1]!)),
  ),
  (
    RegExp(
      r'^This plugin requires Decaid (.+?) or later\. You are running (.+)\.$',
    ),
    (l, m) => l.pluginRequiresDecaid(m[1]!, m[2]!),
  ),
  (
    RegExp(r"^(.+?) storage error$", dotAll: true),
    (l, m) => l.storageError2(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Bluetooth adapter state: (.+?)$", dotAll: true),
    (l, m) => l.bluetoothAdapterState(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Found (.+?) but connection failed: (.+?)$", dotAll: true),
    (l, m) => l.foundButConnectionFailed(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r"^(.+?) BLE devices found, but none matched a Decent machine$",
      dotAll: true,
    ),
    (l, m) => l.bleDevicesFoundButNoneMatchedA(l.message(m[1]!)),
  ),
  (
    RegExp(r"^(.+?)s remaining$", dotAll: true),
    (l, m) => l.sRemaining(l.message(m[1]!)),
  ),
  (
    RegExp(r"^(.+?)m (.+?)s remaining$", dotAll: true),
    (l, m) => l.mSRemaining(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(
      r"^This connection reported serial (.+?) when it connected but serial (.+?) now\. Nothing was written\.$",
      dotAll: true,
    ),
    (l, m) => l.thisConnectionReportedSerialWhenItConnected(
      l.message(m[1]!),
      l.message(m[2]!),
    ),
  ),
  (
    RegExp(
      r"^This screen was opened for serial (.+?) \((.+?)\), but the machine reports serial (.+?) \((.+?)\)\. Nothing was written\.$",
      dotAll: true,
    ),
    (l, m) => l.thisScreenWasOpenedForSerialBut(
      l.message(m[1]!),
      l.message(m[2]!),
      l.message(m[3]!),
      l.message(m[4]!),
    ),
  ),
  (
    RegExp(
      r"^The machine reports (.+?), so it is not idle\. Let it settle and try again; nothing was written\.$",
      dotAll: true,
    ),
    (l, m) => l.theMachineReportsSoItIsNot(l.message(m[1]!)),
  ),
  (
    RegExp(
      r"^An earlier install on serial (.+?) is recorded as (.+?)\. Restart the machine and open this again before starting another install\.$",
      dotAll: true,
    ),
    (l, m) => l.anEarlierInstallOnSerialIsRecorded(
      l.message(m[1]!),
      l.message(m[2]!),
    ),
  ),
  (
    RegExp(r"^Skin not installed: (.+?)$", dotAll: true),
    (l, m) => l.skinNotInstalled(l.message(m[1]!)),
  ),
  (
    RegExp(
      r"^Could not switch to (.+?) — kept the previous skin$",
      dotAll: true,
    ),
    (l, m) => l.couldNotSwitchToKeptThePrevious(l.message(m[1]!)),
  ),
  (
    RegExp(
      r"^Could not switch to (.+?) and could not restore the previous skin$",
      dotAll: true,
    ),
    (l, m) => l.couldNotSwitchToAndCouldNot(l.message(m[1]!)),
  ),
  (
    RegExp(
      r"^Switched to (.+?) for now — saving it as the default skin failed$",
      dotAll: true,
    ),
    (l, m) => l.switchedToForNowSavingItAs(l.message(m[1]!)),
  ),
  (
    RegExp(r"^GitHub release (.+?)\/(.+?)$", dotAll: true),
    (l, m) => l.githubRelease2(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(r"^GitHub branch (.+?)\/(.+?)@(.+?)$", dotAll: true),
    (l, m) =>
        l.githubBranch2(l.message(m[1]!), l.message(m[2]!), l.message(m[3]!)),
  ),
  (RegExp(r"^URL (.+?)$", dotAll: true), (l, m) => l.url(l.message(m[1]!))),
  (
    RegExp(r"^The server returned status (.+?)\.$", dotAll: true),
    (l, m) => l.theServerReturnedStatus(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Update available: (.+?)$", dotAll: true),
    (l, m) => l.updateAvailable2(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Failed to retire stale machine (.+?)\.$", dotAll: true),
    (l, m) => l.failedToRetireStaleMachine(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Failed to retire stale scale (.+?)\.$", dotAll: true),
    (l, m) => l.failedToRetireStaleScale(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Attached machine (.+?) failed to connect\.$", dotAll: true),
    (l, m) => l.attachedMachineFailedToConnect(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Machine (.+?) did not respond within (.+?)s\.$", dotAll: true),
    (l, m) => l.machineDidNotRespondWithinS(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(r"^Machine (.+?) failed to connect\.$", dotAll: true),
    (l, m) => l.machineFailedToConnect(l.message(m[1]!)),
  ),
  (
    RegExp(r"^Scale (.+?) did not respond within (.+?)s\.$", dotAll: true),
    (l, m) => l.scaleDidNotRespondWithinS(l.message(m[1]!), l.message(m[2]!)),
  ),
  (
    RegExp(r"^Scale (.+?) failed to connect\.$", dotAll: true),
    (l, m) => l.scaleFailedToConnect(l.message(m[1]!)),
  ),
];
