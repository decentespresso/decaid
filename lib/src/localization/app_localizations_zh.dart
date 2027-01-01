// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'Decaid';

  @override
  String get settings => '设定';

  @override
  String get devices => '设备';

  @override
  String get data => '数据';

  @override
  String get skins => '皮肤';

  @override
  String get account => '账户';

  @override
  String get plugins => '插件';

  @override
  String get advanced => '高阶';

  @override
  String get notifications => '通知';

  @override
  String get cancel => '取消';

  @override
  String get close => '关闭';

  @override
  String get later => '稍后';

  @override
  String get returnToSkin => '返回皮肤';

  @override
  String get openInYourBrowser => '在浏览器中打开';

  @override
  String get browserHeroDescription =>
      '此设备内置的网页视图不稳定，因此界面不会在应用内显示。请改用浏览器打开：点击下方的“打开浏览器”，或用手机或笔记本电脑扫描二维码。';

  @override
  String webUiQrLabel(String url) {
    return '用于打开 WebUI 的二维码：$url';
  }

  @override
  String get copyUrl => '复制网址';

  @override
  String get urlCopied => '网址已复制';

  @override
  String get openBrowser => '打开浏览器';

  @override
  String get connectYourMachine => '连接您的咖啡机';

  @override
  String get noMachineConnected => '未连接咖啡机。请扫描以查找并连接您的 Decent 咖啡机。';

  @override
  String get scanForDevices => '扫描设备';

  @override
  String get pickASkin => '选择皮肤';

  @override
  String get exportLogs => '导出日志';

  @override
  String get sendFeedback => '发送反馈';

  @override
  String get webUiNotRunning => 'WebUI 未运行';

  @override
  String get webViewNotAvailable => 'WebView 不可用';

  @override
  String get skinFailedToLoad => '皮肤加载失败';

  @override
  String get webUiNotRunningDescription => '当前没有正在运行的皮肤。请选择一个皮肤开始使用，或通过浏览器连接。';

  @override
  String get webViewNotAvailableDescription =>
      '此平台不支持应用内 WebView。请在其他设备上使用浏览器访问完整界面。';

  @override
  String get skinFailedToLoadDescription => '加载皮肤时出错。请尝试选择其他皮肤，或导出日志以排查问题。';

  @override
  String get noMachine => '未连接咖啡机';

  @override
  String get noScale => '未连接秤';

  @override
  String get connected => '已连接';

  @override
  String get connecting => '连接中';

  @override
  String get machineStateConnecting => '连接中';

  @override
  String get machineStateIdle => '待机';

  @override
  String get machineStateHeating => '加热中';

  @override
  String get machineStateSleep => '休眠';

  @override
  String get machineStateEspresso => '特浓咖啡';

  @override
  String get machineStateHotWater => '热水';

  @override
  String get machineStateFlush => '冲洗';

  @override
  String get machineStateSteam => '蒸汽';

  @override
  String get machineStateSteamRinse => '蒸汽冲洗';

  @override
  String get machineStateNeedsWater => '需要加水';

  @override
  String get machineStateError => '错误';

  @override
  String get machineStatePumpZeroing => '泵归零中';

  @override
  String get machineStateNoAc => '无交流电源';

  @override
  String get machineStateFrontSwitchOff => '前部开关已关闭';

  @override
  String get showWebUiQr => '显示 WebUI 二维码';

  @override
  String get scanToConnect => '扫描以连接';

  @override
  String get general => '通用';

  @override
  String get language => '语言';

  @override
  String get systemDefault => '跟随系统';

  @override
  String get appearance => '外观';

  @override
  String get skinNavigationGuide => '皮肤导航指引';

  @override
  String get skinNavigationGuideDescription => '打开皮肤时显示如何返回主面板';

  @override
  String get updates => '更新';

  @override
  String get updateChannel => '更新渠道';

  @override
  String get automaticContentUpdates => '自动更新皮肤和插件';

  @override
  String get automaticUpdateChecks => '自动更新检查';

  @override
  String get automaticContentUpdatesDescription => '每 12 小时检查一次皮肤和插件更新';

  @override
  String get automaticUpdateChecksDescription => '每 12 小时检查一次更新';

  @override
  String get checkForUpdates => '检查更新';

  @override
  String get power => '电源';

  @override
  String get batteryAndCharging => '电池与充电';

  @override
  String get sleepAndWake => '休眠与唤醒';

  @override
  String get keepScreenAwake => '保持屏幕常亮';

  @override
  String get keepScreenAwakeDescription => '应用运行时防止平板电脑屏幕关闭';

  @override
  String get security => '安全';

  @override
  String get about => '关于';

  @override
  String get themeSystem => '系统';

  @override
  String get themeLight => '浅色';

  @override
  String get themeDark => '深色';

  @override
  String get systemTheme => '系统主题';

  @override
  String get lightTheme => '浅色主题';

  @override
  String get darkTheme => '深色主题';

  @override
  String get stable => '正式版';

  @override
  String get beta => '公测版';

  @override
  String get stableDescription => '仅限正式发布版本';

  @override
  String get betaDescription => '正式版本和预发布版本';

  @override
  String get chargingAlways => '始终充电';

  @override
  String get chargingLifespan => '延长寿命';

  @override
  String get chargingBalanced => '均衡';

  @override
  String get chargingAlwaysReady => '随时可用';

  @override
  String get disabled => '已禁用';

  @override
  String sleepAfterMinutes(int minutes) {
    return '$minutes 分钟后休眠';
  }

  @override
  String get noSleepTimeout => '已启用，不自动休眠';

  @override
  String get version => '版本';

  @override
  String get build => '构建';

  @override
  String get commit => '提交';

  @override
  String get branch => '分支';

  @override
  String get license => '许可证';

  @override
  String get licensedUnderGpl => '依据 GNU 通用公共许可证 v3.0 授权';

  @override
  String get viewGplLicense => '查看 GPL v3 许可证';

  @override
  String get autoUpdateUnavailable => '自动更新不可用';

  @override
  String get autoUpdateUnavailableDescription =>
      '无法在此 Mac 上配置内置更新程序。请从 GitHub Releases 下载最新的 Decaid 版本。';

  @override
  String get openReleasesButton => '打开发布页面';

  @override
  String get openReleases => '打开发布页面';

  @override
  String get checkingForUpdates => '正在检查更新...';

  @override
  String get onLatestVersion => '您使用的是最新版本';

  @override
  String get rateLimitedTryLater => '已达到 GitHub 请求限制。请稍后重试，或从发布页面下载更新。';

  @override
  String rateLimitedResumesAt(String time) {
    return '已达到 GitHub 请求限制。更新检查将于 $time 恢复，您也可以从发布页面下载更新。';
  }

  @override
  String noMappingFor(Object device) {
    return '$device 没有对应的页面';
  }

  @override
  String get accountServiceNotAvailable => '账户服务不可用';

  @override
  String get recoveryPackageSaved => '恢复数据包已保存。';

  @override
  String couldNotSaveTheRecoveryPackage(Object error) {
    return '无法保存恢复数据包：$error';
  }

  @override
  String get resetLocalDatabase => '要重置本地数据库吗？';

  @override
  String get thisWillRemoveTheLocalDatabaseIts =>
      '这会删除本地数据库及其 WAL 和 SHM 文件，以及本地 Hive 存储。';

  @override
  String get noRecoveryPackageHasBeenSavedThis => '本次运行尚未保存恢复数据包。这些数据可能无法恢复。';

  @override
  String get resetLocalDatabase2 => '重置本地数据库';

  @override
  String get resetWithoutASavedCopy => '不保存副本直接重置';

  @override
  String get dataClearedCloseAndReopenDecaid => '数据已清除。请关闭并重新打开 Decaid。';

  @override
  String couldNotResetTheLocalDatabase(Object error) {
    return '无法重置本地数据库：$error';
  }

  @override
  String couldNotRename(Object renameFailures) {
    return '无法重命名：$renameFailures';
  }

  @override
  String couldNotDelete(Object leftovers) {
    return '无法删除：$leftovers';
  }

  @override
  String couldNotClearAllData(Object details) {
    return '无法清除所有数据：$details';
  }

  @override
  String get theLocalDatabaseCouldNotBeSafely => '无法安全地打开或更新本地数据库';

  @override
  String get decaidStoppedBecauseItsLocalDatabaseCould =>
      '由于无法打开或更新本地数据库，Decaid 已停止。您的现有数据保持原样，未作更改。';

  @override
  String diagnostic(Object detail) {
    return '诊断信息：$detail';
  }

  @override
  String logFile(Object logFilePath) {
    return '日志文件：$logFilePath';
  }

  @override
  String get pleasePreserveYourDataAndShareYour =>
      '请保留您的数据，并将日志（以及数据包，如有）发送给 Decent 支持团队，然后使用更新版本的 Decaid 或在协助下修复后再重试。';

  @override
  String get saveRecoveryPackage => '保存恢复数据包';

  @override
  String get decaidCouldNotStart => 'Decaid 无法启动';

  @override
  String get decaidStoppedBeforeStartingItsNormalServices =>
      'Decaid 在启动正常服务之前已停止，并且没有以精简模式启动。';

  @override
  String get decaidHasNotStartedItsNormalServices => 'Decaid 尚未启动正常服务。';

  @override
  String get doNotClearAppDataOrReinstall =>
      '显示此消息时，请勿清除应用数据或重新安装 Decaid。恢复记录与应用保存在一起，清除应用数据会将其删除。';

  @override
  String get recoveryStatus => '恢复状态';

  @override
  String get preparingThisDecaidForANewOwner => '正在为新用户准备此 Decaid';

  @override
  String get preparedForANewOwner => '已为新用户准备就绪';

  @override
  String get readyToStartForItsNewOwner => '可以为新用户启动';

  @override
  String get decaidRecoveryStateCouldNotBeRead => '无法读取 Decaid 恢复状态';

  @override
  String get aResetToHandThisDeviceTo =>
      '将此设备移交给新用户的重置已开始但未完成。只有在重置继续并通过验证后，Decaid 才会继续运行，因此不会显示新旧用户混合的状态。';

  @override
  String get theResetFinishedNormalStartupStaysBlocked =>
      '重置已完成。在确认移交之前，正常启动将保持阻止状态。';

  @override
  String get closeDecaidThisProcessMustNotConsume =>
      '请关闭 Decaid。当前进程不能处理自己发起的移交。';

  @override
  String get anEarlierProcessPreparedThisDeviceSo =>
      '此设备已由先前的进程准备好，可以进行受保护的客户启动。Decaid 不会自行开始客户设置，因为仅凭该标记无法证明前任用户的数据已被清除。';

  @override
  String get theNewOwnerRecoveryRecordIsUnreadable =>
      '新用户恢复记录无法读取或含义不明。为安全起见，Decaid 不会在所有权未知的情况下启动。';

  @override
  String get flow => '流量';

  @override
  String get pressure => '压力';

  @override
  String get targetFlow => '目标流量';

  @override
  String get targetPressure => '目标压力';

  @override
  String get groupTemp => '冲煮头温度';

  @override
  String get mixTemp => '混合水温';

  @override
  String get targetGroupTemp => '目标冲煮头温度';

  @override
  String get targetMixTemp => '目标混合水温';

  @override
  String get steamTemp => '蒸汽温度';

  @override
  String get weight => '重量';

  @override
  String get weightFlow => '重量流速';

  @override
  String get aSecureConnectionCouldNotBeEstablished => '无法建立安全连接。请稍后重试。';

  @override
  String get theConnectionTookTooLongTryAgain => '连接超时。请重试。';

  @override
  String get checkYourInternetConnectionAndTryAgain => '请检查网络连接后重试。';

  @override
  String couldnt(Object action) {
    return '无法$action。';
  }

  @override
  String get someUpdatesCouldntBeCompleted => '部分更新未能完成。';

  @override
  String get checkTheAffectedItemsAndTryAgain => '请检查受影响的项目后重试。';

  @override
  String get theDownloadedDataOrPackageIsInvalid => '下载的数据或安装包无效。请检查来源后重试。';

  @override
  String get checkStorageSpaceAndFilePermissionsThen => '请检查存储空间和文件权限后重试。';

  @override
  String get tryAgain => '请重试。';

  @override
  String get bugReport => '错误报告';

  @override
  String get featureRequest => '功能建议';

  @override
  String get question => '问题';

  @override
  String get other => '其他';

  @override
  String get decaidCouldNotStartItsServices => 'Decaid 无法启动其服务';

  @override
  String get theNativePluginsThisAppRunsOn =>
      '此应用所需的原生插件未能注册，因此 Decaid 已停止，而不是以精简状态启动。请重新启动 Decaid；如果问题重复出现，请发送以下日志文件。';

  @override
  String get aboutDecaid => '关于 Decaid';

  @override
  String get quitDecaid => '退出 Decaid';

  @override
  String get view => '显示';

  @override
  String get backToDashboard => '返回主面板';

  @override
  String get useNativeMacosWebview => '使用 macOS 原生 WebView';

  @override
  String get androidSetup => 'Android 设置';

  @override
  String get welcome => '欢迎';

  @override
  String get welcomeScreen => '欢迎屏幕';

  @override
  String get welcomeToDecaid => '欢迎使用 Decaid';

  @override
  String get controlYourDecentEspressoMachineManageProfiles =>
      '控制您的 Decent 咖啡机、管理曲线并追踪每次萃取，就在这里，或使用网络中的任何设备。';

  @override
  String get comingFromDe1appYouCanImportYour => '从 De1App 转来？下一步可以导入您的数据。';

  @override
  String get getStarted => '开始使用';

  @override
  String get whiteDe1OnASunlitWoodenTable => '阳光下木桌上的白色 DE1';

  @override
  String get decentAccount => 'Decent 账户';

  @override
  String get shotUpload => '萃取上传';

  @override
  String get permissions => '权限';

  @override
  String get importData => '导入数据';

  @override
  String get connectDevices => '连接设备';

  @override
  String get hidden => '隐藏';

  @override
  String get notStarted => '未开始';

  @override
  String get viewed => '已查看';

  @override
  String get completed => '已完成';

  @override
  String get skipped => '已跳过';

  @override
  String get blocked => '已阻止';

  @override
  String get needsAttention => '需要处理';

  @override
  String get setupStep => '设置步骤';

  @override
  String get back => '返回';

  @override
  String get setupCouldNotContinueTryAgain => '设置无法继续。请重试。';

  @override
  String get retry => '重试';

  @override
  String get storingShots => '正在保存萃取记录';

  @override
  String get storageError => '存储错误';

  @override
  String get profileImportError => '曲线导入错误';

  @override
  String get settingsImportError => '设定导入错误';

  @override
  String get parseError => '解析错误';

  @override
  String storageError2(Object entity) {
    return '$entity存储错误';
  }

  @override
  String get scanQrCodeToVisitWithYour => '扫描二维码，用您的设备访问';

  @override
  String get thisWillOpenWebuiInTheBrowser => '这将在您设备的浏览器中打开 WebUI';

  @override
  String get quickGlance => '快速概览';

  @override
  String get quickSettings => '快速设定';

  @override
  String get ipAddress => 'IP 地址：';

  @override
  String get webuiError => 'WebUI 错误：';

  @override
  String get dismiss => '关闭';

  @override
  String get startingWebui => '正在启动 WebUI';

  @override
  String get starting => '正在启动...';

  @override
  String get open => '打开';

  @override
  String get startWebui => '启动 WebUI';

  @override
  String noFound(Object label) {
    return '未找到$label。';
  }

  @override
  String id(Object deviceId) {
    return 'ID：$deviceId';
  }

  @override
  String get selectAMachineFromTheList => '从列表中选择咖啡机';

  @override
  String get skipDeviceSetup => '跳过设备设置';

  @override
  String get youCanConnectYourMachineLaterFrom => '您可以稍后在主面板中连接咖啡机。';

  @override
  String get headsUp => '请注意';

  @override
  String get androidCompatibilityWarning => 'Android 兼容性警告';

  @override
  String get yourAndroidVersionMayHaveReducedPerformance =>
      '您的 Android 版本可能性能较低，并存在 WebView 问题。完整体验在 Android 12 及更高版本上效果最佳。';

  @override
  String get youCanKeepGoingSomeScreensMay => '您可以继续使用，只是部分画面可能会较慢。';

  @override
  String get continueLabel => '继续';

  @override
  String get startingDecaid => '正在启动 Decaid';

  @override
  String error(Object error) {
    return '错误：$error';
  }

  @override
  String get decaidIsStarting => 'Decaid 正在启动...';

  @override
  String get checkingInternetConnection => '正在检查网络连接';

  @override
  String get linkYourDecentAccount => '关联您的 Decent 账户';

  @override
  String get linkYourDecentAccount2 => '关联您的 Decent 账户';

  @override
  String get syncYourProfilesBeansAndShotsAcross => '在多台设备间同步曲线、咖啡豆和萃取记录。';

  @override
  String get skipForNow => '暂时跳过';

  @override
  String get connectToTheInternet => '连接到互联网';

  @override
  String get internetConnectionUnavailable => '无法连接互联网';

  @override
  String get accountLoginCloudSyncAndSkinDownloads =>
      '账户登录、云同步和皮肤下载需要网络连接。离线时仍可控制咖啡机和使用已安装的皮肤。';

  @override
  String get checkAgain => '再次检查';

  @override
  String get continueOffline => '离线继续';

  @override
  String get noDe1appDataFound => '未找到 De1App 数据';

  @override
  String get zipImportFailed => 'ZIP 导入失败';

  @override
  String get fatalError => '严重错误';

  @override
  String get copyingFilesFromSelectedFolder => '正在从所选文件夹复制文件';

  @override
  String get preparingImport => '正在准备导入';

  @override
  String copyingFiles(Object filesCopied, Object filesToCopy) {
    return '正在复制文件... $filesCopied / $filesToCopy';
  }

  @override
  String get preparingImport2 => '正在准备导入...';

  @override
  String get scanningFolder => '正在扫描文件夹';

  @override
  String get scanningFolder2 => '正在扫描文件夹...';

  @override
  String get requestingPermissions => '正在请求权限';

  @override
  String get requestingPermissions2 => '正在请求权限...';

  @override
  String get uploadYourShotHistoryToYourAccount =>
      '将您的萃取历史上传到 decentespresso.com 账户，轻松回顾、比较和分享。';

  @override
  String get youCanChangeThisLaterInSettings => '您可以稍后在“设定”中更改。';

  @override
  String get couldNotCheckYourAccountTryAgain => '无法检查您的账户。请重试。';

  @override
  String get couldNotLoadYourShotUploadSetting => '无法加载萃取上传设定。请重试。';

  @override
  String get couldNotSaveYourChoiceTryAgain => '无法保存您的选择。请重试。';

  @override
  String get notNow => '暂不';

  @override
  String get uploadMyShots => '上传我的萃取记录';

  @override
  String get photoUnavailable => '照片不可用';

  @override
  String get isYourMachinePoweredOn => '咖啡机已开机吗？';

  @override
  String get makeSureYourDecentEspressoMachineIs =>
      '请确认您的 Decent 咖啡机已开机并完成启动过程。';

  @override
  String get yesItsOn => '是的，已开机';

  @override
  String get bluetoothPermissionRequired => '需要蓝牙权限';

  @override
  String get isBluetoothEnabled => '蓝牙已开启吗？';

  @override
  String get decaidNeedsBluetoothPermissionToDiscoverYour =>
      'Decaid 需要蓝牙权限才能找到您的咖啡机。请前往“设置 > 隐私与安全性 > 蓝牙”，为 Decaid 开启权限。';

  @override
  String bluetoothAdapterState(Object adapterState) {
    return '蓝牙适配器状态：$adapterState';
  }

  @override
  String get openSettings => '打开设置';

  @override
  String get isAnotherAppConnected => '是否有其他应用已连接？';

  @override
  String get onlyOneAppCanConnectToYour =>
      '同一时间只能有一个应用通过蓝牙连接咖啡机。请关闭其他已连接咖啡机的应用（例如 De1App），然后重试。';

  @override
  String get iveClosedOtherApps => '我已关闭其他应用';

  @override
  String get checkSystemBluetoothSettings => '检查系统蓝牙设置';

  @override
  String get onMacosIfYourDe1AppearsAs =>
      '在 macOS 上，如果您的 DE1 在“系统设置 > 蓝牙”中显示为“已连接”，系统可能不会让应用扫描到它。请在那里断开连接，然后重新扫描。';

  @override
  String get iveChecked => '我已检查';

  @override
  String get continueToDashboard => '前往主面板';

  @override
  String get scanAgain => '重新扫描';

  @override
  String get tryDemoMode => '试用演示模式';

  @override
  String get troubleshoot => '排查问题';

  @override
  String get exportLogs2 => '导出日志';

  @override
  String get noBluetoothDevicesFound => '未找到蓝牙设备';

  @override
  String get noBluetoothDevicesWereDetectedAtAll => '未检测到任何蓝牙设备';

  @override
  String get connectionFailed => '连接失败';

  @override
  String foundButConnectionFailed(Object deviceName, Object error) {
    return '已找到 $deviceName，但连接失败：$error';
  }

  @override
  String get preferredMachineNotFound => '未找到首选咖啡机';

  @override
  String get yourPreferredMachineWasntFoundDuringThe => '扫描时未找到您的首选咖啡机';

  @override
  String get noDecentMachinesFound => '未找到 Decent 咖啡机';

  @override
  String bleDevicesFoundButNoneMatchedA(Object totalBleDevicesSeen) {
    return '找到 $totalBleDevicesSeen 台蓝牙设备，但没有 Decent 咖啡机';
  }

  @override
  String steps(Object count) {
    return '$count 个步骤';
  }

  @override
  String stepOf(Object index, Object count) {
    return '第 $index 步，共 $count 步';
  }

  @override
  String get setupProgress => '设置进度';

  @override
  String get current => '当前';

  @override
  String get controlYourDecentEspressoMachineManageProfiles2 =>
      '控制您的 Decent 咖啡机、管理曲线并追踪每次萃取。';

  @override
  String get someDeviceServicesDidNotStart => '部分设备服务未能启动。';

  @override
  String get androidForegroundServiceDidNotStart => 'Android 前台服务未能启动。';

  @override
  String get retryForegroundService => '重试前台服务';

  @override
  String get readyToImport => '可以导入';

  @override
  String get foundInYourDe1appFolder => '在您的 De1App 文件夹中找到：';

  @override
  String shots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条萃取记录',
    );
    return '$_temp0';
  }

  @override
  String profiles(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 条曲线',
    );
    return '$_temp0';
  }

  @override
  String get grinderSpecsDye => '磨豆机规格 (DYE)';

  @override
  String get appSettings => '应用设定';

  @override
  String get importAll => '全部导入';

  @override
  String get importingYourData => '正在导入您的数据...';

  @override
  String get importProgress => '导入进度';

  @override
  String ofLabel(Object current, Object total, Object phase) {
    return '$phase $current / $total';
  }

  @override
  String shotsProcessed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已处理 $count 条萃取记录',
    );
    return '$_temp0';
  }

  @override
  String profilesImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已导入 $count 条曲线',
    );
    return '$_temp0';
  }

  @override
  String coffeesAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已添加 $count 种咖啡',
    );
    return '$_temp0';
  }

  @override
  String grindersAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已添加 $count 台磨豆机',
    );
    return '$_temp0';
  }

  @override
  String get selectYourDe1plusFolder => '选择您的 de1plus 文件夹';

  @override
  String get selectAZipBackupFile => '选择 .zip 备份文件';

  @override
  String get importYourData => '导入您的数据';

  @override
  String get bringYourDataFromDe1appOrRestore => '从 De1App 导入数据，或恢复 Decaid 备份。';

  @override
  String get importFromDe1app => '从 De1App 导入';

  @override
  String get importDecaidBackup => '导入 Decaid 备份';

  @override
  String get importCompleteWithIssues => '导入完成（有问题）';

  @override
  String get importComplete => '导入完成';

  @override
  String shotsImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已导入 $count 条萃取记录',
    );
    return '$_temp0';
  }

  @override
  String shotsSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳过 $count 条萃取记录',
    );
    return '$_temp0';
  }

  @override
  String profilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳过 $count 条曲线',
    );
    return '$_temp0';
  }

  @override
  String coffeesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳过 $count 种咖啡',
    );
    return '$_temp0';
  }

  @override
  String grindersSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳过 $count 台磨豆机',
    );
    return '$_temp0';
  }

  @override
  String get settingsApplied => '已应用设定';

  @override
  String errors(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 个错误',
    );
    return '$_temp0';
  }

  @override
  String get hideDetails => '隐藏详情';

  @override
  String get showDetails => '显示详情';

  @override
  String get shareReport => '分享报告';

  @override
  String get saveImportReport => '保存导入报告';

  @override
  String failedToShareReport(Object error) {
    return '无法分享报告：$error';
  }

  @override
  String get githubRelease => 'GitHub 发布版本';

  @override
  String get githubBranch => 'GitHub 分支';

  @override
  String get zipFile => 'ZIP 文件';

  @override
  String get folderSnapshot => '文件夹快照';

  @override
  String get anotherDecaidAppIsRunning => '另一个 Decaid 应用正在运行';

  @override
  String portIsAlreadyInUseOnlyOne(Object port) {
    return '端口 $port 已被占用。Decaid 应用共用同一个端口，因此同一时间只能运行一个。';
  }

  @override
  String get closeTheOtherDecaidAppThenOpen => '请关闭另一个 Decaid 应用，然后重新打开此应用。';

  @override
  String portIsFreeNowCloseThisApp(Object port) {
    return '端口 $port 现已可用。请关闭此应用并重新打开。';
  }

  @override
  String portIsStillInUse(Object port) {
    return '端口 $port 仍被占用。';
  }

  @override
  String get checking => '正在检查…';

  @override
  String get closeThisApp => '关闭此应用';

  @override
  String get bengleDetails => 'Bengle 详情';

  @override
  String get de1Details => 'DE1 详情';

  @override
  String get setState => '设置状态';

  @override
  String get machineControllerUnavailable => '咖啡机控制器不可用';

  @override
  String get calibration => '校准';

  @override
  String get machineConnectionFailed => '咖啡机连接失败';

  @override
  String get shotSnapshot => '萃取快照';

  @override
  String get connecting2 => '正在连接…';

  @override
  String get waitingForData => '正在等待数据';

  @override
  String get state => '状态';

  @override
  String get targetMix => '目标混合水温';

  @override
  String get targetHead => '目标冲煮头温度';

  @override
  String get targetPress => '目标压力';

  @override
  String get updateFreq => '更新频率';

  @override
  String get shotSettings => '萃取设定';

  @override
  String get steamSetting => '蒸汽设定';

  @override
  String get targetGroup => '目标冲煮头温度';

  @override
  String get waterLevels => '水位';

  @override
  String get waterLevel => '水位';

  @override
  String get threshold => '阈值';

  @override
  String get machineInfo => '咖啡机信息';

  @override
  String firmware(Object version) {
    return '固件：$version';
  }

  @override
  String get updateFromFile => '从文件更新';

  @override
  String get checkStableFirmware => '检查正式版固件';

  @override
  String get checkBetaFirmware => '检查测试版固件';

  @override
  String get updatingFirmware => '正在更新固件…';

  @override
  String get aFirmwareUpdateIsAlreadyInProgress => '固件更新已在进行中';

  @override
  String get firmwareUpdateFailed => '固件更新失败';

  @override
  String get ok => '确定';

  @override
  String get sendRawCommand => '发送原始命令：';

  @override
  String get characteristicForBle => '特征值（用于蓝牙）：';

  @override
  String get eG0000ff01 => '例如 0000ff01-...';

  @override
  String get payload => '数据内容：';

  @override
  String get hexOrAscii => '十六进制或 ASCII';

  @override
  String get send => '发送';

  @override
  String get theInstallCouldNotBePrepared => '无法准备安装。';

  @override
  String get couldNotPrepareThisUpdateNothingWas => '无法准备此更新。未写入任何内容。';

  @override
  String get noInstallWasStartedThePreparedRelease => '未开始安装。准备好的版本与此咖啡机不匹配。';

  @override
  String get betaFirmware => '测试版固件';

  @override
  String get stableFirmware => '正式版固件';

  @override
  String get installNow => '立即安装';

  @override
  String releaseBuild(
    Object releaseVersion,
    Object expectedBuild,
    Object model,
    Object wireName,
  ) {
    return '版本 $releaseVersion · 构建 $expectedBuild · $model ($wireName)';
  }

  @override
  String get closingThisDoesNotCancelTheUpload => '关闭此窗口不会取消上传。';

  @override
  String get theMachineChangedNothingWasPreparedOr => '咖啡机已更换。未在其上准备或安装任何内容。';

  @override
  String get closeThisAndOpenItAgainOn => '请关闭此窗口，并在您要更新的咖啡机上重新打开。';

  @override
  String get thisMachineHasNotReportedWhichMachine =>
      '此咖啡机尚未报告其身份。未在其上准备或安装任何内容。';

  @override
  String get reconnectItThenOpenThisAgain => '请重新连接，然后再次打开此窗口。';

  @override
  String get checkForFirmware => '检查固件';

  @override
  String get checksForAReleaseWithoutDownloadingIt => '仅检查是否有新版本，不会下载。';

  @override
  String get checkingForPublishedFirmware => '正在检查已发布的固件…';

  @override
  String get theFirmwareCheckCouldNotRun => '无法检查固件。';

  @override
  String get downloadingAndCheckingTheFirmware => '正在下载并检查固件…';

  @override
  String get cancelPreparation => '取消准备';

  @override
  String thisScreenIsBoundToSerialBut(Object bound, Object serial) {
    return '此画面绑定的序列号为 $bound，但咖啡机报告的序列号为 $serial。';
  }

  @override
  String verifiedRunningBuildSource(
    Object releaseTag,
    Object build,
    Object sourceCommit,
    Object sourceClean,
    Object value,
  ) {
    return '已验证运行：$releaseTag · 构建 $build · 源代码 $sourceCommit ($sourceClean) $value';
  }

  @override
  String get theFirmwareSourceReturnedAnUnreadableAnswer => '固件来源返回了无法读取的内容。';

  @override
  String get prepareInstall => '准备安装';

  @override
  String get downloadsAndVerifiesTheUpdateInstallationComes =>
      '下载并验证更新，之后再进行安装。';

  @override
  String get noFirmwareIsPublishedForThisMachine => '没有适用于此咖啡机的已发布固件。';

  @override
  String get theCheckDidNotFinish => '检查未完成。';

  @override
  String get theFirmwareSourceIsUnavailable => '固件来源不可用。';

  @override
  String get theNewestPublishedReleaseCouldNotBe => '无法读取最新发布的版本。';

  @override
  String release(Object releaseVersion) {
    return '版本 $releaseVersion';
  }

  @override
  String firmwareBuildPrerelease(Object build) {
    return '固件构建 $build · 预发布版';
  }

  @override
  String firmwareBuild(Object build) {
    return '固件构建 $build';
  }

  @override
  String build2(Object installed, Object expectedBuild) {
    return '构建 $installed → $expectedBuild';
  }

  @override
  String get warningsNoneReported => '警告：无';

  @override
  String warnings(Object warnings) {
    return '警告：$warnings';
  }

  @override
  String previewValidUntil(Object expiresAt) {
    return '预览有效期至 $expiresAt。';
  }

  @override
  String get iUnderstandTheseWarningsAndWantTo => '我了解这些警告，并希望安装此版本。';

  @override
  String get restartTheMachineAfterTheTransferFinishes => '传输完成后请重新启动咖啡机。';

  @override
  String get couldNotStartTheInstall => '无法开始安装。';

  @override
  String get nothingWasWrittenToTheMachine => '未向咖啡机写入任何内容。';

  @override
  String get theTransferDidNotStart => '传输未开始。';

  @override
  String get firmwareStagedRestartTheMachineToFinish => '固件已就绪。请重新启动咖啡机以完成更新。';

  @override
  String stagedBuild(Object expectedBuild) {
    return '就绪的构建：$expectedBuild';
  }

  @override
  String get afterRestartingReconnectToCheckTheRunning =>
      '重新启动后，请重新连接以检查正在运行的构建。';

  @override
  String get theInstallOutcomeIsUnknown => '安装结果未知。';

  @override
  String get firmwareMayHaveBeenErasedOrOnly => '固件可能已被擦除或只写入了一部分。检查咖啡机之前请勿重试。';

  @override
  String get managedFirmwareInstallInProgress => '正在安装固件';

  @override
  String get decaidCouldNotVerifyAllCompatibilityRequirements =>
      'Decaid 无法验证此更新的所有兼容性要求。如果不确定，请先联系 Decent 支持团队。';

  @override
  String get thisReleaseIsTheBuildTheMachine => '此版本就是咖啡机当前运行的构建。';

  @override
  String get thisReleaseIsOlderThanTheBuild => '此版本比咖啡机当前运行的构建更旧。';

  @override
  String get decaidCouldNotReadTheInstalledBuild => 'Decaid 无法读取已安装的构建。';

  @override
  String get decaidCouldNotReadTheInstalledSource => 'Decaid 无法读取已安装的源代码版本。';

  @override
  String get decaidCouldNotReadTheMachineSerial => 'Decaid 无法读取咖啡机序列号。';

  @override
  String get decaidCouldNotVerifyCompatibility => 'Decaid 无法验证兼容性。';

  @override
  String get waitingForTheUploadToStart => '正在等待上传开始…';

  @override
  String get estimating => '正在估算…';

  @override
  String sRemaining(Object remaining) {
    return '剩余 $remaining 秒';
  }

  @override
  String mSRemaining(Object inMinutes, Object remaining) {
    return '剩余 $inMinutes 分 $remaining 秒';
  }

  @override
  String get uploadSentWaitingForTheMachineTo => '上传已发送。正在等待咖啡机验证。';

  @override
  String get thisScreenIsNotConnectedToThe => '此画面未连接到打开时对应的咖啡机。';

  @override
  String get theMachineHasNoActiveConnectionTo => '咖啡机没有可用于安装的有效连接。';

  @override
  String get theMachineDidNotAnswerItsOwn => '咖啡机未响应身份读取。';

  @override
  String get theConnectionChangedDuringTheMachineIdentity => '检查咖啡机身份时连接发生了变化。';

  @override
  String get theMachineDidNotReportItsSerial => '咖啡机未报告其序列号。';

  @override
  String get theMachineDidNotReportThatIt => '咖啡机未报告自己是 Bengle。';

  @override
  String thisConnectionReportedSerialWhenItConnected(
    Object cachedSerial,
    Object serial,
  ) {
    return '此连接建立时报告的序列号为 $cachedSerial，但现在为 $serial。未写入任何内容。';
  }

  @override
  String get theConnectionWasReplacedSinceThisScreen => '打开此画面后连接已被替换。未写入任何内容。';

  @override
  String thisScreenWasOpenedForSerialBut(
    Object boundSerial,
    Object boundModel,
    Object serial,
    Object model,
  ) {
    return '此画面是为序列号 $boundSerial ($boundModel) 打开的，但咖啡机报告的序列号为 $serial ($model)。未写入任何内容。';
  }

  @override
  String get theMachineDidNotReportWhichFirmware =>
      '咖啡机未报告正在运行的固件构建，因此无法确定此次操作会带来的变更。未写入任何内容。';

  @override
  String get theMachineDidNotReportWhatIt => '咖啡机未报告当前状态，因此无法确定其处于待机。未写入任何内容。';

  @override
  String theMachineReportsSoItIsNot(Object state) {
    return '咖啡机报告状态为 $state，并非待机。请等它稳定后重试；未写入任何内容。';
  }

  @override
  String get whatThisAppRecordedForThisMachine => '无法读取此应用为该咖啡机保存的记录。';

  @override
  String anEarlierInstallOnSerialIsRecorded(Object serial, Object wireName) {
    return '序列号 $serial 之前的安装记录为 $wireName。请重新启动咖啡机并再次打开此窗口，然后再开始新的安装。';
  }

  @override
  String get debugDevices => '调试设备';

  @override
  String get scanning => '正在扫描…';

  @override
  String get scan => '扫描';

  @override
  String get noDevicesDiscovered => '未发现设备';

  @override
  String get tapScanToSearchForNearbyDevices => '点击“扫描”以搜索附近的设备';

  @override
  String get machines => '咖啡机';

  @override
  String get scales => '秤';

  @override
  String get sensors => '传感器';

  @override
  String get connect => '连接';

  @override
  String get scaleDebug => '秤调试';

  @override
  String get disconnect => '断开';

  @override
  String get unableToConnectToScale => '无法连接到秤';

  @override
  String battery(Object batteryLevel) {
    return '电池：$batteryLevel%';
  }

  @override
  String msAgo(Object inMilliseconds) {
    return '$inMilliseconds 毫秒前';
  }

  @override
  String get tare => '归零';

  @override
  String get wake => '唤醒';

  @override
  String get sleep => '休眠';

  @override
  String get timer => '计时器';

  @override
  String get start => '开始';

  @override
  String get stop => '停止';

  @override
  String get reset => '重设';

  @override
  String get refreshCalibration => '刷新校准';

  @override
  String get factoryLabel => '原厂';

  @override
  String get reported => '报告值';

  @override
  String get measured => '实测值';

  @override
  String writeCalibration(Object toLowerCase) {
    return '写入$toLowerCase校准';
  }

  @override
  String get calibrationReadFailed => '读取校准失败';

  @override
  String get enterValidReportedAndMeasuredValues => '请输入有效的报告值和实测值';

  @override
  String get calibrationWriteFailed => '写入校准失败';

  @override
  String calibrationUpdated(Object target) {
    return '$target校准已更新';
  }

  @override
  String get calibrationRefreshFailed => '刷新校准失败';

  @override
  String unavailable(Object source) {
    return '$source：不可用';
  }

  @override
  String reportedMeasured(
    Object source,
    Object de1ReportedValue,
    Object measuredValue,
  ) {
    return '$source：报告值 $de1ReportedValue，实测值 $measuredValue';
  }

  @override
  String get temperature => '温度';

  @override
  String get machine => '咖啡机';

  @override
  String get scale => '重量计';

  @override
  String get decentMachine => 'Decent 咖啡机';

  @override
  String get decentScale => 'Decent 秤';

  @override
  String get scanningIsTakingLongerThanUsualCheck => '扫描时间比平时长。请确认设备已开机并在范围内。';

  @override
  String get scanningForYourDecentMachineAndScale => '正在扫描您的 Decent 咖啡机和秤...';

  @override
  String foundDevicesStillScanning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已找到 $count 台设备，仍在扫描...',
    );
    return '$_temp0';
  }

  @override
  String get scanningForDevices => '正在扫描设备';

  @override
  String devicesFoundButNotYourPreferredOne(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '找到 $count 台设备，但没有您的首选设备。',
    );
    return '$_temp0';
  }

  @override
  String get stillScanning => '仍在扫描...';

  @override
  String get viewFoundDevices => '查看已找到的设备';

  @override
  String get thisIsTakingAWhile => '需要一些时间...';

  @override
  String get connectingToYourMachine => '正在连接您的咖啡机...';

  @override
  String get connectingToYourScale => '正在连接您的秤...';

  @override
  String get connectingToDevice => '正在连接设备';

  @override
  String get yourPreferredMachineWasntFoundButWe => '未找到您的首选咖啡机，但发现了以下设备：';

  @override
  String get yourPreferredScaleWasntFoundButWe => '未找到您的首选秤，但发现了以下设备：';

  @override
  String get rescan => '重新扫描';

  @override
  String get selectAMachine => '选择咖啡机';

  @override
  String get connecting3 => '正在连接...';

  @override
  String get connectionError => '连接错误';

  @override
  String get anUnknownErrorOccurred => '发生未知错误。';

  @override
  String get bluetoothUnavailable => '蓝牙不可用';

  @override
  String get bluetoothIsUnavailableUsbDevicesRemainAvailable =>
      '蓝牙不可用。USB 设备仍可使用。';

  @override
  String get bluetoothUnavailable2 => '蓝牙不可用';

  @override
  String get tryAgain2 => '重试';

  @override
  String viewFoundDevices2(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '查看找到的 $count 台设备',
    );
    return '$_temp0';
  }

  @override
  String get reStartScan => '重新开始扫描';

  @override
  String get noLogsFound => '未找到日志';

  @override
  String get logFileDoesNotExistYet => '日志文件尚不存在。';

  @override
  String get chooseWhereToSaveLogs => '选择日志保存位置';

  @override
  String get logsExported => '日志已导出';

  @override
  String logsHaveBeenSuccessfullyExportedTo(Object outputFile) {
    return '日志已成功导出到：\n$outputFile';
  }

  @override
  String get exportFailed => '导出失败';

  @override
  String failedToExportLogs(Object error) {
    return '导出日志失败：$error';
  }

  @override
  String get theSkinDidNotFinishLoadingWithin => '皮肤未能在 30 秒内加载完成。';

  @override
  String get theEmbeddedBrowserDidNotStartWithin => '内嵌浏览器未能在 30 秒内启动。';

  @override
  String get webviewError => 'WebView 错误';

  @override
  String get openInBrowser => '在浏览器中打开';

  @override
  String get goToDashboard => '前往主面板';

  @override
  String get dashboardContainsAppSettingsAndSkinSelection => '主面板包含应用设定和皮肤选择。';

  @override
  String get swipeInwardFromEitherScreenEdgeTo =>
      '从屏幕左侧或右侧边缘向内滑动即可打开。如果使用按键导航，请先显示导航栏，再点击返回键。';

  @override
  String get swipeRightFromTheLeftScreenEdge => '从屏幕左侧边缘向右滑动即可打开。';

  @override
  String get pressDOrUseViewBackTo => '按 ⌘D 或使用“显示 → 返回主面板”即可打开。';

  @override
  String get openTheWindowsSystemMenuFromThe =>
      '点击窗口图标或右键点击标题栏打开 Windows 系统菜单，然后选择“返回主面板”。';

  @override
  String get useSystemBackNavigationToOpenIt => '使用系统返回操作即可打开。';

  @override
  String get aSkinSwitchIsAlreadyInProgress => '正在切换皮肤';

  @override
  String skinNotInstalled(Object skinId) {
    return '皮肤未安装：$skinId';
  }

  @override
  String couldNotSwitchToKeptThePrevious(Object skinId) {
    return '无法切换到 $skinId，已保留之前的皮肤';
  }

  @override
  String couldNotSwitchToAndCouldNot(Object skinId) {
    return '无法切换到 $skinId，也无法恢复之前的皮肤';
  }

  @override
  String switchedToForNowSavingItAs(Object skinId) {
    return '已暂时切换到 $skinId，但未能将其保存为默认皮肤';
  }

  @override
  String get cameraAccess => '相机访问';

  @override
  String allowToReceiveImagesFromYourCamera(Object skinName) {
    return '允许“$skinName”接收您相机的图像吗？';
  }

  @override
  String get deny => '拒绝';

  @override
  String get allow => '允许';

  @override
  String get cameraPermissionCouldNotBeSaved => '无法保存相机权限。';

  @override
  String get liveCameraAccess => '实时相机访问';

  @override
  String get ask => '询问';

  @override
  String get cameraPermissionCouldNotBeLoaded => '无法加载相机权限。';

  @override
  String failedToRecoverSkinServer(Object error) {
    return '恢复皮肤服务器失败：$error';
  }

  @override
  String failedToReloadSkin(Object error) {
    return '重新加载皮肤失败：$error';
  }

  @override
  String get dontShowAgain => '不再显示';

  @override
  String failedToLoadSkin(Object error) {
    return '加载皮肤失败：$error';
  }

  @override
  String get webviewNotSupported => '不支持 WebView';

  @override
  String yourDeviceHasKnownCompatibilityIssuesWith(Object reason) {
    return '您的设备与内嵌网页视图存在已知的兼容性问题。\n\n$reason';
  }

  @override
  String get androidVersionTooOld => 'Android 版本过旧';

  @override
  String yourAndroidVersionDoesNotSupportThe(Object reason) {
    return '您的 Android 版本不支持所需的 WebView 功能。\n\n$reason';
  }

  @override
  String get webviewTestFailed => 'WebView 测试失败';

  @override
  String theWebviewCompatibilityTestFailedOnYour(Object reason) {
    return '您的设备未通过 WebView 兼容性测试。\n\n$reason';
  }

  @override
  String get webviewNotAvailable => 'WebView 不可用';

  @override
  String unableToInitializeWebviewOnYourDevice(Object reason) {
    return '无法在您的设备上初始化 WebView。\n\n$reason';
  }

  @override
  String get webview2RuntimeMissing => '缺少 WebView2 Runtime';

  @override
  String get microsoftEdgeWebview2RuntimeIsRequiredTo =>
      '在 Windows 上显示皮肤需要 Microsoft Edge WebView2 Runtime。请安装后重新启动应用。';

  @override
  String get compatibilityIssue => '兼容性问题';

  @override
  String get youCanUseAnExternalBrowserInstead => '您可以改用外部浏览器：';

  @override
  String get dashboard => '主面板';

  @override
  String get showAddress => '显示地址';

  @override
  String get installWebview2 => '安装 WebView2';

  @override
  String get retryCompatibilityCheck => '重新检查兼容性';

  @override
  String get ignoreAndLoadAnyway => '忽略并继续加载';

  @override
  String unableToOpenBrowserPleaseOpenManually(Object url) {
    return '无法打开浏览器。请手动打开 $url。';
  }

  @override
  String errorOpeningBrowser(Object error) {
    return '打开浏览器时出错：$error';
  }

  @override
  String get checkingDeviceCompatibility => '正在检查设备兼容性...';

  @override
  String get reloadingSkin => '正在重新加载皮肤...';

  @override
  String get webInterface => '网页界面';

  @override
  String get skinActions => '皮肤操作';

  @override
  String get checkingForSkinUpdates => '正在检查皮肤更新';

  @override
  String get installSkin => '安装皮肤';

  @override
  String get goToSkin => '前往皮肤';

  @override
  String get activeSkin => '激活皮肤';

  @override
  String get chooseAndManageYourSkins => '选择和管理您的皮肤';

  @override
  String get skinServerRunning => '皮肤服务器正在运行';

  @override
  String get skinServerStopped => '皮肤服务器已停止';

  @override
  String get openInBrowser2 => '在浏览器中打开';

  @override
  String get stopServer => '停止服务器';

  @override
  String get startServer => '启动服务器';

  @override
  String remove(Object skin) {
    return '移除 $skin';
  }

  @override
  String get liveEditFromFolder => '从文件夹实时编辑...';

  @override
  String get saveTheSelectedSkin => '保存所选皮肤';

  @override
  String get removeSkin => '要移除皮肤吗？';

  @override
  String removeThisCannotBeUndone(Object skin) {
    return '要移除“$skin”吗？此操作无法撤销。';
  }

  @override
  String get remove2 => '移除';

  @override
  String get skinRemovedButTheSkinServerCould => '皮肤已移除，但皮肤服务器无法重新启动';

  @override
  String failedToRemoveSkin(Object error) {
    return '移除皮肤失败：$error';
  }

  @override
  String get fullStorageAccessGranted => '已授予完整存储访问权限';

  @override
  String get grantFullStorageAccessToLiveEdit =>
      '授予完整存储访问权限，即可直接从外部文件夹实时编辑皮肤，无需复制。';

  @override
  String get grantStorageAccess => '授予存储访问权限';

  @override
  String get noDefaultSkinIsSaved => '未保存默认皮肤';

  @override
  String isStillTheSavedDefault(Object savedDefault) {
    return '$savedDefault 仍是已保存的默认皮肤';
  }

  @override
  String butSavingItAsTheDefaultSkin(Object servedMessage, Object savedState) {
    return '$servedMessage，但未能将其保存为默认皮肤；$savedState';
  }

  @override
  String skinServerRestartedWith(Object skin) {
    return '皮肤服务器已使用 $skin 重新启动';
  }

  @override
  String failedToRestartSkinServer(Object error) {
    return '重新启动皮肤服务器失败：$error';
  }

  @override
  String get pleaseSelectASkinFirst => '请先选择皮肤';

  @override
  String skinServerStartedWith(Object skin) {
    return '皮肤服务器已使用 $skin 启动';
  }

  @override
  String failedToStartSkinServer(Object error) {
    return '启动皮肤服务器失败：$error';
  }

  @override
  String get customSkinInstalled => '自定义皮肤已安装';

  @override
  String get customSkinInstalledAndLoaded => '自定义皮肤已安装并加载';

  @override
  String get installTheSkin => '安装皮肤';

  @override
  String get installFromGithubRelease => '从 GitHub 发布版本安装';

  @override
  String get installFromGithubBranch => '从 GitHub 分支安装';

  @override
  String get repository => '仓库';

  @override
  String get assetNameOptional => '资源名称（可选）';

  @override
  String get installationTarget => '安装目标';

  @override
  String get installAsANewCopy => '安装为新副本';

  @override
  String adopt(Object skin, Object id) {
    return '沿用 $skin ($id)';
  }

  @override
  String get install => '安装';

  @override
  String get skinInstalledFromGithub => '已从 GitHub 安装皮肤';

  @override
  String liveEditingFrom(Object selectedDirectory) {
    return '正在从 $selectedDirectory 实时编辑';
  }

  @override
  String get indexHtmlNotFoundInSelectedFolder => '所选文件夹中未找到 index.html';

  @override
  String get skinUpdatesCompleted => '皮肤更新已完成';

  @override
  String get checkForSkinUpdates => '检查皮肤更新';

  @override
  String get local => '本地';

  @override
  String githubRelease2(Object group, Object group2) {
    return 'GitHub 发布版本 $group/$group2';
  }

  @override
  String githubBranch2(Object group, Object group2, Object group3) {
    return 'GitHub 分支 $group/$group2@$group3';
  }

  @override
  String url(Object redacted) {
    return '网址 $redacted';
  }

  @override
  String get bundled => '内置';

  @override
  String get userInstalled => '用户安装';

  @override
  String get shotPublishing => '发布萃取记录';

  @override
  String get noSkinCanPublishShotsWithoutAsking =>
      '任何皮肤都不能擅自发布萃取记录。每次发布都会请求确认。';

  @override
  String get theseSkinsCanMakeYourShotsPublic =>
      '以下皮肤无需询问即可在 decentespresso.com 上公开您的萃取记录。';

  @override
  String get revoke => '撤销';

  @override
  String get passwordSignInIsNoLongerAvailable => '此账户已不能使用密码登录。';

  @override
  String get signInIsTemporarilyUnavailableRestartDecaid =>
      '登录暂时不可用。请重新启动 Decaid 后重试。';

  @override
  String get email => '电子邮件';

  @override
  String get password => '密码';

  @override
  String get login => '登录';

  @override
  String get signInWithDecent => '使用 Decent 登录';

  @override
  String get decaidCouldNotSecurelySaveYourSign =>
      'Decaid 无法安全保存您的登录信息。请检查应用安装。';

  @override
  String get signedInSomePreviousAccountCredentialsCould =>
      '已登录。部分旧账户凭据暂时无法删除，Decaid 将在下次启动时重试。';

  @override
  String get noWebBrowserIsAvailableInstallOr => '没有可用的网页浏览器。请安装或打开浏览器后重试。';

  @override
  String get port8721IsUsedByAnotherApp => '端口 8721 正被其他应用占用。请关闭该应用后重试。';

  @override
  String get signInTimedOutTryAgain => '登录超时。请重试。';

  @override
  String get signInMayNotHaveCompletedCheck => '登录可能未完成。请先检查您的账户再重试。';

  @override
  String get signInWasCancelledTryAgain => '登录已取消。请重试。';

  @override
  String get signInCouldNotBeCompletedTry => '无法完成登录。请重试。';

  @override
  String get anotherDecentAccountIsLinkedUnlinkIt =>
      '已关联另一个 Decent 账户。请先取消关联再重新登录。';

  @override
  String get yourLinkedAccountCouldNotBeVerified =>
      '无法验证您关联的账户，因此未作任何更改。请重试或取消关联账户。';

  @override
  String get loginFailedCheckYourEmailAndPassword => '登录失败。请检查您的电子邮件和密码。';

  @override
  String get networkErrorCheckYourConnectionAndTry => '网络错误。请检查连接后重试。';

  @override
  String get thisTokenCanInstallReplaceConfigureAnd =>
      '此令牌可以安装、替换、配置和移除插件与皮肤，并批准新的插件权限。任何持有它的人都能在此设备上运行代码。它通过未加密的 HTTP 发送，因此只应在您信任的网络中使用。';

  @override
  String get pluginAndSkinManagement => '插件和皮肤管理';

  @override
  String get readWrite => '读取 + 写入';

  @override
  String get newApiToken => '新建 API 令牌';

  @override
  String get name => '名字';

  @override
  String get eGMyLaptop => '例如 my-laptop';

  @override
  String get managePluginsAndSkins => '管理插件和皮肤';

  @override
  String get insteadOfAccountProxyAccessExtensionsManage =>
      '代替账户代理访问 (extensions:manage)。';

  @override
  String get allowWriteAccess => '允许写入';

  @override
  String get permitPostPutThroughTheProxy => '允许通过代理进行 POST/PUT。';

  @override
  String get create => '创建';

  @override
  String get copyYourTokenNow => '请立即复制您的令牌';

  @override
  String get thisIsTheOnlyTimeTheToken => '令牌只会显示这一次。请妥善保存。';

  @override
  String get copy => '复制';

  @override
  String get done => '完成';

  @override
  String revoke2(Object label) {
    return '要撤销“$label”吗？';
  }

  @override
  String get clientsUsingThisTokenWillStopWorking => '使用此令牌的客户端将无法继续工作。';

  @override
  String get apiAccessTokens => 'API 访问令牌';

  @override
  String get namedTokensLetScriptsAndExternalTools =>
      '命名令牌可让脚本和外部工具在看不到您凭据的情况下调用账户代理，或管理插件和皮肤。';

  @override
  String get noTokensYet => '尚无令牌。';

  @override
  String get decaidCouldNotConfirmThisAccountWas =>
      'Decaid 无法确认此账户已从设备中移除。关联账户前请重试。';

  @override
  String get accountUnlinkedFromDecaidSignOutOf =>
      '账户已与 Decaid 取消关联。请在 Decaid 打开的浏览器中退出 Decent 网站，然后返回这里。Decaid 无法确认网站是否已退出。';

  @override
  String get accountUnlinkedFromDecaidButNoBrowser =>
      '账户已与 Decaid 取消关联，但没有浏览器打开 Decent 网站的退出页面，因此网站可能仍处于登录状态。';

  @override
  String get accountUnlinkedFromDecaidYourDecentWebsite =>
      '账户已与 Decaid 取消关联。您的 Decent 网站会话未更改，可单独退出网站。下次登录 Decaid 时需要重新验证身份。';

  @override
  String get accountUnlinkedFromDecaid => '账户已与 Decaid 取消关联。';

  @override
  String get retryUnlink => '重试取消关联';

  @override
  String get signOutOfDecentWebsite => '退出 Decent 网站';

  @override
  String get accountNeedsSigningInAgain => '账户需要重新登录';

  @override
  String get unlinkAccount => '取消关联账户';

  @override
  String get browserSignIn => '浏览器登录';

  @override
  String get moveThisAccountToBrowserSignIn =>
      '将此账户改为浏览器登录。使用同一账户登录会保留您已注册的咖啡机。在此之前，现有会话仍可使用。';

  @override
  String get decentAccount2 => 'Decent 账户';

  @override
  String get loggedIn => '已登录';

  @override
  String get linkYourAccount => '关联您的账户';

  @override
  String get linkYourDecentEspressoAccountToVerify =>
      '关联您的 Decent Espresso 账户，以验证咖啡机序列号并使用更多功能。';

  @override
  String get shareAppLogsWithDecentSupport => '与 Decent 支持团队共享应用日志';

  @override
  String get sendsAppLogsFromThePrevious24 =>
      '发送过去 24 小时的应用日志，之后每小时发送一次，帮助我们解决问题并改进咖啡机。内容包括咖啡机的序列号、型号、电压设定和预热时间。7 天后自动停止共享。';

  @override
  String get supportLogs => '支持日志';

  @override
  String get uploading => '正在上传';

  @override
  String get uploadNow => '立即上传';

  @override
  String get publishShot => '要发布萃取记录吗？';

  @override
  String wantsToMakeAShotPublicOn(Object skinLabel) {
    return '$skinLabel 想在 decentespresso.com 上公开一条萃取记录。';
  }

  @override
  String get alwaysAllow => '始终允许';

  @override
  String get publish => '发布';

  @override
  String machineShot(Object serial, Object shotId) {
    return '咖啡机 $serial，萃取 $shotId';
  }

  @override
  String get anyoneWithTheLinkWillBeAble => '任何拥有链接的人都能查看此萃取记录。';

  @override
  String alwaysAllowLetsPublishFutureShotsWithout(Object skinLabel) {
    return '“始终允许”可让 $skinLabel 今后无需询问即可发布萃取记录。您可以在“账户”页面撤销。';
  }

  @override
  String get decentAccountAccess => 'Decent 账户访问';

  @override
  String wantsToUseYourLinkedDecentAccount(Object callerLabel) {
    return '$callerLabel 想使用您关联的 Decent 账户。';
  }

  @override
  String get thisRequestMayComeFromAnotherDevice => '此请求可能来自本地网络中的其他设备。';

  @override
  String get logLevel => '日志级别';

  @override
  String get warning => '警告';

  @override
  String get info => '信息';

  @override
  String get fine => '详细';

  @override
  String get finest => '最详细';

  @override
  String get pluginDispatchTiming => '插件调度计时';

  @override
  String get sharesTimingStatisticsViaTheLocalApi =>
      '通过本地 API 共享计时统计，直到停用或重新启动。';

  @override
  String get gatewayMode => '网关模式';

  @override
  String get skinCompositionDiagnostic => '皮肤合成（诊断）';

  @override
  String get hcDefault => 'HC（默认）';

  @override
  String get tlhcHcFallback => 'TLHC（HC 备用）';

  @override
  String get compositionSettingCouldNotBeSaved => '无法保存合成设定。';

  @override
  String get experimentalFeatures => '实验性功能';

  @override
  String get smartStepAdvance => '智能步骤推进';

  @override
  String get whenAProfileStepHasBothA =>
      '当曲线步骤同时设有重量和固件退出条件时，延后基于重量的推进，以免与 DE1 冲突而跳过步骤。如果步骤行为异常，请停用。';

  @override
  String get useMtuValueOf517 => '使用 517 的 MTU 值';

  @override
  String get willTryToNegotiateALargerMtu => '将尝试为蓝牙连接协商更大的 MTU 值。';

  @override
  String get firmware2 => '固件';

  @override
  String get simulatedDevices => '模拟设备';

  @override
  String get mockDe1GhcOn => '模拟 DE1：GHC 开启';

  @override
  String get simulatedWebviews => '模拟 WebView';

  @override
  String get simulatedDevice => '模拟的设备';

  @override
  String get nativeWebview => '原生 WebView';

  @override
  String get debugView => '调试视图';

  @override
  String get exitDecaid => '退出 Decaid';

  @override
  String get resetOnboarding => '重置初始设置';

  @override
  String get runTheSetupScreensAgainOnThe =>
      '下次冷启动时重新运行设置画面。您的账户、授权、插件、设备、皮肤和数据都会保留。';

  @override
  String get resetOnboarding2 => '要重置初始设置吗？';

  @override
  String get setupScreensWillRunOnTheNext =>
      '设置画面将在下次冷启动 Decaid 时运行。您的账户、授权选择、插件、设备、皮肤、曲线和数据都会保留，本次会话会持续运行到您关闭应用为止。';

  @override
  String get couldNotSaveTheOnboardingResetTry => '无法保存初始设置的重置。请重试。';

  @override
  String get setupScreensWillRunOnTheNext2 => '设置画面将在下次冷启动时运行。';

  @override
  String get resizeTheWindowAndSpoofViewportTouch =>
      '调整窗口大小并模拟视口/触控 API，以预览皮肤在 Decent 平板电脑上的效果。';

  @override
  String get useThisMachinesRealWebviewNoSpoofing => '使用此电脑的真实 WebView，不进行模拟。';

  @override
  String get full => '完全';

  @override
  String get tracking => '追踪';

  @override
  String get controlHowExternalSkinsInteractWithThe => '控制外部皮肤如何与咖啡机交互';

  @override
  String get learnMore => '了解更多';

  @override
  String get externalSkinsControlTheMachineThisApp =>
      '由外部皮肤控制咖啡机。此应用会追踪重量，并在达到目标时停止萃取。（大多数皮肤使用此模式。）';

  @override
  String get externalSkinsFullyControlTheMachineIncluding =>
      '外部皮肤完全控制咖啡机，包括停止萃取。此应用仅显示状态。';

  @override
  String get thisAppControlsTheMachineDirectlyExternal =>
      '由此应用直接控制咖啡机，外部皮肤无法控制。（旧版模式。）';

  @override
  String get dataManagement => '数据管理';

  @override
  String get exportBackup => '导出与备份';

  @override
  String get createBackupsOfYourDataOrExport => '创建数据备份或导出特定项目';

  @override
  String get exportFullBackup => '导出完整备份';

  @override
  String get exportShots => '导出萃取记录';

  @override
  String get importRestore => '导入与恢复';

  @override
  String get restoreDataFromAPreviousBackup => '从以前的备份恢复数据';

  @override
  String get importFullBackup => '导入完整备份';

  @override
  String get importShotsJson => '导入萃取记录 (JSON)';

  @override
  String get useImportShotsJsonForLegacyShot =>
      '“导入萃取记录 (JSON)”用于旧版萃取导出文件，即单个 JSON 文件或萃取记录数组。';

  @override
  String get privacyFeedback => '隐私与反馈';

  @override
  String get controlDataSharingAndSendFeedback => '控制数据共享并发送反馈';

  @override
  String get anonymousCrashReporting => '匿名崩溃报告';

  @override
  String get shareAnonymizedCrashReportsAndDiagnosticsTo =>
      '共享匿名崩溃报告和诊断信息，帮助解决连接问题';

  @override
  String get preparingFullBackup => '正在准备完整备份...';

  @override
  String get backupShared => '备份已分享';

  @override
  String get fullBackupExportedSuccessfully => '完整备份导出成功';

  @override
  String failedToExportFullBackup(Object value) {
    return '导出完整备份失败：$value';
  }

  @override
  String get saveTheBackupToThisDeviceOr => '将备份保存到此设备，或分享到其他应用';

  @override
  String get share => '分享…';

  @override
  String get saveToDevice => '保存到设备';

  @override
  String get chooseWhereToSaveBackup => '选择备份保存位置';

  @override
  String get preparingLogs => '正在准备日志...';

  @override
  String get noLogFilesFound => '未找到日志文件';

  @override
  String get logsExportedSuccessfully => '日志导出成功';

  @override
  String get preparingShotsExport => '正在准备导出萃取记录...';

  @override
  String failedToExportShots(Object error) {
    return '导出萃取记录失败：$error';
  }

  @override
  String get chooseWhereToSaveShots => '选择萃取记录保存位置';

  @override
  String get shotsExportedSuccessfully => '萃取记录导出成功';

  @override
  String get importBackup => '导入备份';

  @override
  String get chooseHowToHandleDataThatAlready => '选择如何处理已存在的数据';

  @override
  String get skipExisting => '跳过现有数据';

  @override
  String get overwriteExisting => '覆盖现有数据';

  @override
  String get importingBackup => '正在导入备份...';

  @override
  String failedToImportBackup(Object error) {
    return '导入备份失败：$error';
  }

  @override
  String get selectShotsJsonFile => '选择萃取记录 JSON 文件';

  @override
  String get failedToAccessFile => '无法访问文件';

  @override
  String get importingShots => '正在导入萃取记录...';

  @override
  String successfullyImportedShots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已成功导入 $count 条萃取记录',
    );
    return '$_temp0';
  }

  @override
  String importFailed(Object error) {
    return '导入失败：$error';
  }

  @override
  String get copyingFiles2 => '正在复制文件...';

  @override
  String get selectTheDe1appFolder => '选择 De1App 文件夹';

  @override
  String scanFailed(Object error) {
    return '扫描失败：$error';
  }

  @override
  String get noDe1appDataFoundInThisFolder => '此文件夹中未找到 De1App 数据';

  @override
  String get importing => '正在导入...';

  @override
  String get pleaseWait => '请稍候...';

  @override
  String importedSkipped(Object key, Object imported, Object skipped) {
    return '$key：已导入 $imported，已跳过 $skipped';
  }

  @override
  String error2(Object error) {
    return '  错误：$error';
  }

  @override
  String warning2(Object warning) {
    return '  警告：$warning';
  }

  @override
  String get gotIt => '知道了';

  @override
  String get useGatewayModeWhenYouDriveThe =>
      '当您使用外部皮肤（网页面板、浏览器或另一台平板电脑）操作咖啡机时，请使用网关模式。';

  @override
  String get mon => '周一';

  @override
  String get tue => '周二';

  @override
  String get wed => '周三';

  @override
  String get thu => '周四';

  @override
  String get fri => '周五';

  @override
  String get sat => '周六';

  @override
  String get sun => '周日';

  @override
  String get enterANumberOfMinutes => '请输入分钟数';

  @override
  String get autoSleepWake => '自动休眠与唤醒';

  @override
  String get letTheMachineSleepWhenIdleAnd => '让咖啡机在闲置时休眠，并按计划唤醒。';

  @override
  String get putTheMachineToSleepAfterA =>
      '闲置一段时间后让咖啡机休眠（0 = 停用）。每次使用咖啡机都会重新计时。';

  @override
  String get setLabel => '设定';

  @override
  String get wakeSchedule => '唤醒计划';

  @override
  String get scheduleTimesForTheMachineToAutomatically =>
      '设定咖啡机自动唤醒的时间，让咖啡机在您开始一天时准备就绪。';

  @override
  String keepingAwakeUntil(Object context) {
    return '保持唤醒至 $context';
  }

  @override
  String get addSchedule => '添加日程';

  @override
  String get everyDay => '每天';

  @override
  String get keepAwakeFor => '保持唤醒时长';

  @override
  String get maximumIs720Minutes12Hours => '最长 720 分钟（12 小时）';

  @override
  String get howLongToKeepTheMachineOn =>
      '唤醒后咖啡机保持开启的时长，即使没有人使用。超过此时间后，由常规休眠时间决定何时休眠。';

  @override
  String get tapToSelectSpecificDays => '点击以选择特定日期';

  @override
  String get displayOff => '显示关闭';

  @override
  String get manualControlOnlyNoAutomaticPowerManagement => '仅手动控制，不自动管理电源';

  @override
  String get turnOffScaleDisplayWhenMachineSleeps => '咖啡机休眠时关闭秤的显示屏';

  @override
  String get disconnectScaleCompletelyWhenMachineSleeps => '咖啡机休眠时完全断开秤的连接';

  @override
  String get theSelectedFileDoesNotAppearTo =>
      '所选文件似乎不是正常的 Decaid 备份。如果是 De1App 数据，请解压归档，使用“从 De1App 导入”并选择 de1plus 文件夹。';

  @override
  String theServerReturnedStatus(Object statusCode) {
    return '服务器返回状态 $statusCode。';
  }

  @override
  String get importPartiallyComplete => '导入部分完成';

  @override
  String get importCompletedWithErrors => '导入完成，但有错误';

  @override
  String get updateAvailable => '有可用更新';

  @override
  String version2(Object version) {
    return '版本 $version';
  }

  @override
  String currentVersion(Object currentVersion) {
    return '当前版本：$currentVersion';
  }

  @override
  String get preRelease => '预发布版';

  @override
  String get whatsNew => '更新内容';

  @override
  String get thisUpdateIsNoLongerAvailable => '此更新已不再可用。';

  @override
  String get installationIsNotAuthorizedAllowDecaidTo =>
      '未获安装授权。请允许 Decaid 安装应用，然后重试。';

  @override
  String get downloadingUpdate => '正在下载更新…';

  @override
  String downloadingUpdate2(Object progress) {
    return '正在下载更新… $progress%';
  }

  @override
  String get installingUpdate => '正在安装更新...';

  @override
  String get updateInstallationStartedFollowTheOnScreen => '已开始安装更新。请按照屏幕提示操作。';

  @override
  String get download => '下载';

  @override
  String get downloadTheAppUpdate => '下载应用更新';

  @override
  String get updateInstallationStartedPleaseFollowTheOn => '已开始安装更新。请按照屏幕提示操作。';

  @override
  String get installTheAppUpdate => '安装应用更新';

  @override
  String update(Object version) {
    return '更新到 $version';
  }

  @override
  String get installingUpdate2 => '正在安装更新…';

  @override
  String get copyright20252026DecentEspresso =>
      '版权所有 © 2025-2026 Decent Espresso';

  @override
  String get checkForAppUpdates => '检查应用更新';

  @override
  String get downloadTheSkins => '下载皮肤';

  @override
  String get chargingMode => '充电模式';

  @override
  String get smartChargingManagesTheBatteryLevelTo =>
      '智能充电会管理电量以延长电池寿命。它不会一直充到 100%，而是将电量保持在目标范围内。';

  @override
  String get maximizeBatteryLifespan4555 => '最大限度延长电池寿命 (45–55%)';

  @override
  String get balanced4080 => '均衡 (40–80%)';

  @override
  String get alwaysReady8095 => '随时可用 (80–95%)';

  @override
  String get overnightCharging => '夜间充电';

  @override
  String get topUpBeforeBedtimeThenPauseCharging => '睡前充好电，夜间暂停充电以减少电池损耗。';

  @override
  String get bedtime => '就寝时间';

  @override
  String get wakeUpTime => '起床时间';

  @override
  String get n2HoursBeforeSleepHoverAt80 =>
      '就寝前 2 小时：保持在 80%。就寝前 30 分钟：充到 95%。就寝到早晨：不充电。';

  @override
  String get lowBatteryProtection => '低电量保护';

  @override
  String get ifTheBatteryDropsTo15Or => '如果电量降至 15% 或更低，无论上述设定如何，都会自动开始充电。';

  @override
  String theNoChargeWindowIsHoursThe(Object hours) {
    return '不充电时段为 $hours 小时。在此期间平板电脑的电量可能会大幅下降。';
  }

  @override
  String get theTabletWillChargeNormallyWheneverConnected =>
      '平板电脑接通电源时会正常充电，不进行电池管理。';

  @override
  String get bestForBatteryLifespanKeepsTheBattery =>
      '最有利于电池寿命。将电量保持在 45% 到 55% 之间，减少深度循环造成的损耗。';

  @override
  String get aGoodBalanceBetweenBatteryHealthAnd =>
      '在电池健康和可用性之间取得良好平衡。充到 80% 后停止，直到降至 40%。';

  @override
  String get keepsTheBatteryToppedUpBetween80 =>
      '将电量保持在 80% 到 95% 之间。适合需要随时拔下电源使用平板电脑的情况。';

  @override
  String get enterAGithubPersonalAccessTokenBefore => '保存前请输入 GitHub 个人访问令牌。';

  @override
  String get pastedTokenNotSaved => '已粘贴的令牌（未保存）';

  @override
  String get savedToken => '已保存的令牌';

  @override
  String get couldNotTestTokenTryAgain => '无法测试令牌。请重试。';

  @override
  String get checkingSecureStorage => '正在检查安全存储…';

  @override
  String get storedTokenCannotBeRead => '无法读取已存储的令牌';

  @override
  String get unknownStorageUnavailable => '未知（存储不可用）';

  @override
  String get configured => '已配置';

  @override
  String get notConfigured => '未配置';

  @override
  String get githubPersonalAccessToken => 'GitHub 个人访问令牌';

  @override
  String get optionalStoredSecurelyOnThisDeviceAnd =>
      '可选。安全存储在此设备上，用于 Decaid 的所有 GitHub API 请求。反馈问题和附件 Gist 会归于令牌所有者名下。';

  @override
  String status(Object status) {
    return '状态：$status';
  }

  @override
  String get personalAccessToken => '个人访问令牌';

  @override
  String get pasteATokenItWillNotBe => '粘贴令牌；之后不会再次显示';

  @override
  String get replace => '替换';

  @override
  String get save => '储存';

  @override
  String get testingToken => '正在测试令牌...';

  @override
  String get testToken => '测试令牌';

  @override
  String get forDecaidFeedbackCreateAPersonalAccess =>
      '如需发送 Decaid 反馈，请创建个人访问令牌 (classic)：public_repo 用于公开问题，仅在需要附加日志/截图时再加上 gist。范围更广的 repo 也可以使用，但会授予私有仓库访问权限，Decaid 并不需要。如果您不是成员，GitHub 会限制 fine-grained 令牌对公开组织仓库的写入。此类令牌可以验证身份和读取元数据，但通常不适合外部贡献者创建 Decaid 问题。检查公开的应用、皮肤和插件更新时，令牌是可选的。反馈会以您的 GitHub 账户发布。请设置有效期并妥善保管令牌。';

  @override
  String get createClassicToken => '创建 classic 令牌';

  @override
  String get tokenDocumentation => '令牌文档';

  @override
  String versionIsAvailable(Object version) {
    return '版本 $version 可用';
  }

  @override
  String get couldNotCheckForUpdates => '无法检查更新';

  @override
  String get pluginActions => '插件操作';

  @override
  String get checkingForPluginUpdates => '正在检查插件更新';

  @override
  String get installPlugin => '安装插件';

  @override
  String get refreshPlugins => '刷新插件';

  @override
  String get pluginsUnavailable => '插件不可用';

  @override
  String get noPluginsInstalled => '未安装插件';

  @override
  String byV(Object author, Object version) {
    return '作者：$author • v$version';
  }

  @override
  String get unload => '卸载';

  @override
  String get load => '加载';

  @override
  String get reload => '重新加载';

  @override
  String get permissions2 => '权限：';

  @override
  String get pluginWillAutoLoadOnStartup => '插件将在启动时自动加载';

  @override
  String get pluginWillNotAutoLoadOnStartup => '插件不会在启动时自动加载';

  @override
  String failedToSetAutoLoad(Object error) {
    return '设定自动加载失败：$error';
  }

  @override
  String get autoLoadOnStartup => '启动时自动加载';

  @override
  String mayNowControlTheMachine(Object plugin) {
    return '$plugin 现在可以控制咖啡机';
  }

  @override
  String canNoLongerControlTheMachine(Object plugin) {
    return '$plugin 不再能控制咖啡机';
  }

  @override
  String failedToChangeMachineControl(Object error) {
    return '更改咖啡机控制权限失败：$error';
  }

  @override
  String get allowMachineControlStartStopShotsChange =>
      '允许控制咖啡机（开始/停止萃取、更改咖啡机设定和校准）';

  @override
  String get pluginLoadedSuccessfully => '插件加载成功';

  @override
  String get pluginUnloaded => '插件已卸载';

  @override
  String get pluginReloaded => '插件已重新加载';

  @override
  String failedToPlugin(Object action, Object error) {
    return '插件$action失败：$error';
  }

  @override
  String githubRelease3(Object repo, Object releaseTag) {
    return 'GitHub 发布版本 $repo @ $releaseTag';
  }

  @override
  String githubBranch3(Object repo, Object branch, Object commit) {
    return 'GitHub 分支 $repo@$branch ($commit)';
  }

  @override
  String get localZipSnapshot => '本地 ZIP 快照';

  @override
  String get localFolderSnapshot => '本地文件夹快照';

  @override
  String get localSourceWrite => '本地源写入';

  @override
  String checked(Object checked) {
    return ' • 检查于 $checked';
  }

  @override
  String lastUpdateFailed(Object lastError) {
    return '上次更新失败：$lastError';
  }

  @override
  String updateToIsUnavailable(Object version, Object value) {
    return '无法更新到 $version：$value';
  }

  @override
  String bundledUpdateToIsUnavailable(Object bundledVersion, Object update) {
    return '无法使用内置更新 $bundledVersion：$update';
  }

  @override
  String updateToNeedsApproval(Object version, Object pending) {
    return '更新到 $version 需要批准：$pending';
  }

  @override
  String get review => '查看';

  @override
  String updateTo(Object plugin, Object version) {
    return '要将 $plugin 更新到 $version 吗？';
  }

  @override
  String get thisUpdateRequestsNewPermissions => '此更新请求新的权限：';

  @override
  String currentPermissions(Object wireName) {
    return '当前权限：$wireName';
  }

  @override
  String get approveAndUpdate => '批准并更新';

  @override
  String get pluginUpdated => '插件已更新';

  @override
  String get updateThePlugin => '更新插件';

  @override
  String get pluginUpdateCheckDone => '插件更新检查完成';

  @override
  String get checkForPluginUpdates => '检查插件更新';

  @override
  String get pluginInstalled => '插件已安装';

  @override
  String get installThePlugin => '安装插件';

  @override
  String get pluginInstalledSuccessfully => '插件安装成功';

  @override
  String allowToManagePluginsAndSkins(Object candidate) {
    return '要允许 $candidate 管理插件和皮肤吗？';
  }

  @override
  String get allowAndInstall => '允许并安装';

  @override
  String removedSettings(Object removed) {
    return '已移除的设定：$removed';
  }

  @override
  String replaceWith(Object installed, Object version, Object version2) {
    return '要将 $installed $version 替换为 $version2 吗？';
  }

  @override
  String get thisVersionComesFromADifferentSource => '此版本的来源与已安装的版本不同。';

  @override
  String get itRequestsNewPermissions => '它请求新的权限：';

  @override
  String get theInstalledManifestCannotBeReadRepair =>
      '无法读取已安装的清单。请修复清单，或清除所有设定（包括密码）以替换此插件。';

  @override
  String get replaceAndClearAllSettings => '替换并清除所有设定';

  @override
  String clearPasswords(Object approve) {
    return '$approve，清除密码';
  }

  @override
  String keepPasswords(Object approve) {
    return '$approve，保留密码';
  }

  @override
  String get removePlugin => '移除插件';

  @override
  String areYouSureYouWantToRemove(Object pluginId) {
    return '确定要移除插件“$pluginId”吗？';
  }

  @override
  String get pluginRemovedSuccessfully => '插件移除成功';

  @override
  String get removeThePlugin => '移除插件';

  @override
  String get thisPluginHasNoConfigurableSettings => '此插件没有可配置的设定';

  @override
  String settings2(Object manifest) {
    return '$manifest 设定';
  }

  @override
  String get valueSaved => '值已保存';

  @override
  String get enterSecureValue => '输入安全值...';

  @override
  String get clearSavedValue => '清除已保存的值';

  @override
  String get enabled => '启用';

  @override
  String get enterANumber => '输入数字...';

  @override
  String get selectAValue => '选择一个值...';

  @override
  String get enterValue => '输入值...';

  @override
  String defaultLabel(Object defaultValue) {
    return '默认：$defaultValue';
  }

  @override
  String get settingsSaved => '设定已保存';

  @override
  String failedToSaveSettings(Object error) {
    return '保存设定失败：$error';
  }

  @override
  String get checkingAccountStatus => '正在检查账户状态';

  @override
  String get accountStatusUnavailable => '账户状态不可用';

  @override
  String get notLoggedIn => '未登录';

  @override
  String get accountSettings => '账户设定';

  @override
  String get thePluginHoldsStoredPasswordsOrTokens =>
      '此插件保存有密码或令牌。您可以为新版本保留它们，或清除后重新设置插件。';

  @override
  String get manageExtensionsLetsThisPluginInstallReplace =>
      'manage.extensions 可让此插件在此设备上安装、替换、配置和移除插件与皮肤（包括按远程服务器的指令操作），并批准任何插件（包括其自身）的新权限。请仅对您完全信任的插件授予此权限。';

  @override
  String get enterUpTo32HostNamesSuch => '最多输入 32 个主机名，例如 decent.lan。';

  @override
  String get allowedHostNamesSaved => '允许的主机名已保存。';

  @override
  String get couldNotSaveTheHostNames => '无法保存主机名。';

  @override
  String get couldNotSaveTheSecuritySettingTry => '无法保存安全设定。请重试。';

  @override
  String get protectedModeOn => '保护模式（开启）';

  @override
  String get compatibilityModeOff => '兼容模式（关闭）';

  @override
  String get requireAuthorizationForExtensionManagement => '管理扩展需要授权';

  @override
  String get requireAnExtensionsManageApiTokenOr =>
      '更改扩展和扩展设定之前，需要 extensions:manage API 令牌或已批准的插件授权。';

  @override
  String get anyoneCanManageExtensions => '任何人都可以管理扩展';

  @override
  String get whileProtectionIsOffAnyoneWhoCan =>
      '保护关闭时，任何能在此设备的网络中访问管理 API 的人，或获准调用该 API 的插件，都可以安装、修改、批准和移除扩展、批准权限提升，以及更改扩展设定。';

  @override
  String get compatibilityModeKeepsHomeAssistantMcpClients =>
      '兼容模式让 Home Assistant、MCP 客户端、皮肤和其他现有集成无需令牌即可继续工作。这是为兼容性作出的取舍，并非安全保证。';

  @override
  String get upgradeNotice => '升级须知';

  @override
  String get decaid093RemovesTheAlways =>
      'Decaid 0.9.3 对新安装和现有安装都移除了 0.9.2 中始终开启的扩展管理保护。管理多台设备或咖啡馆的用户应开启此设定，并设置网络限制。';

  @override
  String get whatProtectedModeCovers => '保护模式涵盖的内容';

  @override
  String get installingUpdatingRemovingApprovingPermissionEscalationsAnd =>
      '安装、更新、移除、批准权限提升以及更改扩展设定，都需要有效的 extensions:manage API 令牌或已批准的插件授权。';

  @override
  String get theSameTokenIsRequiredForRaw =>
      '通过 API 直接访问咖啡机、更新固件、校准、更改高阶咖啡机设定和重置咖啡机设定时，也需要同一令牌，因此保护开启时皮肤无法使用这些画面。';

  @override
  String get tokensAreBearerCredentialsSentOverPlain =>
      '令牌是通过端口 8080 以明文 HTTP 发送的持有者凭据，同一网络中的任何人都可能看到；网页服务器的 HTTPS 支持已在 #925 中提出。其他 REST 和 WebSocket API 不受此设定保护，可选的完整 API 身份验证在 #1135 中跟进。';

  @override
  String get allowedHostNames => '允许的主机名';

  @override
  String get theApiAndSkinsAnswerTheDevice =>
      'API 和皮肤会响应设备 IP 地址、localhost、.local 名称以及此设备自己的名称。请在此添加其他名称，例如路由器 DNS 名称或反向代理上游名称。添加名称后，设备皮肤、API 和文档端口上使用同一主机名的浏览器页面也会被信任并可调用 API。请只添加您能控制的名称。';

  @override
  String get saveHostNames => '保存主机名';

  @override
  String get apiTokens => 'API 令牌';

  @override
  String get createAndRevokeExtensionsManageTokens =>
      '创建和撤销 extensions:manage 令牌';

  @override
  String get cafAndCommercialDeviceProvisioning => '咖啡馆和商用设备部署';

  @override
  String get securingATabletOnASharedOr => '保护共享或商用网络中的平板电脑';

  @override
  String get autoConnectMachine => '自动连接咖啡机';

  @override
  String get autoConnectScale => '自动连接秤';

  @override
  String get unableToSaveScalePreference => '无法保存秤的偏好设定。';

  @override
  String get autoConnectGrinder => '自动连接磨豆机';

  @override
  String get otherDeviceSettings => '其他设备设定';

  @override
  String get noAutoConnect => '不自动连接';

  @override
  String get noUsbSerialNumber => '无 USB 序列号';

  @override
  String noCurrentlyKnownConnectToDevicesFirst(Object emptyLabel) {
    return '目前没有已知的$emptyLabel。请先连接设备，再返回此处设定偏好。';
  }

  @override
  String batteryDeviceReported(Object batteryLevel) {
    return '电池：$batteryLevel%（设备报告）';
  }

  @override
  String get deviceSettings => '设备设定';

  @override
  String get unableToOpenDeviceSettings => '无法打开设备设定。';

  @override
  String get preferenceSavedTakesEffectOnNextApp => '偏好已保存。下次启动应用时生效。';

  @override
  String get looksUpThePublishedDe1StableFirmware =>
      '查询已发布的 DE1 正式版固件。不会读取您的咖啡机，也无法安装固件。';

  @override
  String get checkingForPublishedFirmware2 => '正在检查已发布的固件';

  @override
  String get checkingForPublishedFirmware3 => '正在检查已发布的固件...';

  @override
  String publishedRelease(Object releaseVersion) {
    return '已发布版本 $releaseVersion';
  }

  @override
  String get thisCheckDoesNotTellYouWhat => '此检查无法告诉您咖啡机上安装的是哪个固件。';

  @override
  String get noFirmwarePublishedForDe1Stable => 'DE1 正式版没有已发布的固件。';

  @override
  String get previouslyObservedNoFirmwarePublished => '先前结果：没有已发布的固件';

  @override
  String previouslyObservedRelease(Object releaseVersion) {
    return '先前结果：版本 $releaseVersion';
  }

  @override
  String checked2(Object checkedAt) {
    return '检查于 $checkedAt';
  }

  @override
  String get thisEarlierResultIsNotCurrent => '这是较早的结果，并非最新。';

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
      '您的 DE1 运行的固件早于 1337。旧固件偶尔会跳过曲线的第一步，而内置曲线已不再包含相应的规避措施。请将您的 DE1 更新到固件 1358 或更高版本。';

  @override
  String get savedNotificationsCouldNotBeLoadedStored =>
      '无法加载已保存的通知。已存储的数据保持原样。';

  @override
  String get notificationsCouldNotBeSavedPleaseTry => '无法保存通知。请重试。';

  @override
  String get couldNotOpenNotificationAction => '无法打开通知操作';

  @override
  String get yourDecentAccountUsesPasswordSignIn =>
      '您的 Decent 账户使用密码登录。请改为在 Decent 网站上用您喜欢的方式进行浏览器登录，这样无需在 Decaid 中保存密码。在您切换之前，当前登录仍可使用。';

  @override
  String get updateSignIn => '更新登录方式';

  @override
  String updateAvailable2(Object version) {
    return '有可用更新：$version';
  }

  @override
  String get couldNotCheckForUpdatesPleaseTry => '无法检查更新。请重试。';

  @override
  String get checking2 => '正在检查...';

  @override
  String get closeNotificationList => '关闭通知列表';

  @override
  String get goToNotificationCenter => '前往通知中心';

  @override
  String get noNotifications => '没有通知';

  @override
  String get awaitingConfirmation => '等待确认';

  @override
  String notificationsUnread(Object count) {
    return '通知（$count 条未读）';
  }

  @override
  String get signInUnderDecentAccountToSend => '请先在“Decent 账户”中登录再发送反馈。';

  @override
  String get sendFeedback2 => '发送反馈';

  @override
  String get pleaseEnterADescription => '请输入描述。';

  @override
  String get saveFeedbackReport => '保存反馈报告';

  @override
  String reportSavedTo(Object result) {
    return '报告已保存到：$result';
  }

  @override
  String failedToExportReport(Object error) {
    return '导出报告失败：$error';
  }

  @override
  String get youMustBeLoggedInToYour =>
      '您必须登录 Decent 账户才能提交反馈。请在“Decent 账户”中登录。反馈将作为公开的 GitHub 问题提交。Decent 支持团队会收到问题链接。公开问题中只会加入支持消息 ID（如有）。';

  @override
  String get type => '种类';

  @override
  String get selectType => '选择类型...';

  @override
  String get description => '解说';

  @override
  String get describeYourFeedback => '描述您的反馈...';

  @override
  String get includeApplicationLogs => '附上应用日志';

  @override
  String get logsWillBeUploadedAsAPrivate => '日志将作为私密 Gist 上传';

  @override
  String get includeSystemInformation => '附上系统信息';

  @override
  String get appVersionPlatformAndOsVersion => '应用版本、平台和操作系统版本';

  @override
  String screenshots(Object count, Object maxScreenshots) {
    return '截图 ($count/$maxScreenshots)';
  }

  @override
  String get attach => '添加附件';

  @override
  String get exportAsHtmlInstead => '改为导出 HTML';

  @override
  String get feedbackSubmitted => '反馈已提交！';

  @override
  String issue(Object issueNumber) {
    return '问题 #$issueNumber';
  }

  @override
  String get viewOnGithub => '在 GitHub 上查看';

  @override
  String get submit => '提交';

  @override
  String unableToSkipStep(Object error) {
    return '无法跳过步骤：$error';
  }

  @override
  String timeS(Object shotStartTime) {
    return '时间：$shotStartTime 秒';
  }

  @override
  String gt(Object groupTemperature) {
    return '冲煮头：$groupTemperature℃';
  }

  @override
  String wfGS(Object weightFlow) {
    return '重量流速：$weightFlow 克/秒';
  }

  @override
  String get preheat => '预热';

  @override
  String get unknown => '未知';

  @override
  String step(Object lastFrame) {
    return '步骤 $lastFrame';
  }

  @override
  String freqMs(Object difference) {
    return '频率：$difference 毫秒';
  }

  @override
  String profile(Object title) {
    return '曲线：$title';
  }

  @override
  String targetWeightG(Object targetYield) {
    return '目标重量：$targetYield 克';
  }

  @override
  String get stopShot => '停止萃取';

  @override
  String get skipStep => '跳过步骤';

  @override
  String step2(Object step) {
    return '步骤：$step';
  }

  @override
  String get failedToExtendSteamDuration => '延长蒸汽时间失败';

  @override
  String st(Object steamTemperature) {
    return '蒸汽温度：$steamTemperature℃';
  }

  @override
  String get stopSteam => '停止蒸汽';

  @override
  String remainingSeconds(Object remainingTime) {
    return '剩余：$remainingTime 秒';
  }

  @override
  String steamFlowMlS(Object steamFlow) {
    return '蒸汽流量：$steamFlow 毫升/秒';
  }

  @override
  String failedToRetireStaleMachine(Object machine) {
    return '无法停用旧的咖啡机连接 $machine。';
  }

  @override
  String failedToRetireStaleScale(Object scale) {
    return '无法停用旧的秤连接 $scale。';
  }

  @override
  String attachedMachineFailedToConnect(Object id) {
    return '已接入的咖啡机 $id 连接失败。';
  }

  @override
  String get makeSureTheMachineIsPoweredOn => '请确认咖啡机已开机且 USB 线已插好，然后重试。';

  @override
  String get bluetoothIsTurnedOff => '蓝牙已关闭。';

  @override
  String get turnBluetoothOnToScanForBluetooth => '请开启蓝牙以扫描蓝牙设备。';

  @override
  String get bluetoothPermissionWasDenied => '蓝牙权限被拒绝。';

  @override
  String get goToSettingsPrivacySecurityBluetoothAnd =>
      '请前往“设置 > 隐私与安全性 > 蓝牙”，为 Decaid 开启权限。';

  @override
  String machineDidNotRespondWithinS(Object machine, Object connectTimeout) {
    return '咖啡机 $machine 在 $connectTimeout 秒内未响应。';
  }

  @override
  String machineFailedToConnect(Object machine) {
    return '咖啡机 $machine 连接失败。';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower => '请重试。如果问题持续，请将咖啡机断电后重新开机。';

  @override
  String get makeSureTheDe1IsPoweredOn => '请确认 DE1 已开机并在范围内，然后重试。';

  @override
  String scaleDidNotRespondWithinS(Object scale, Object connectTimeout) {
    return '秤 $scale 在 $connectTimeout 秒内未响应。';
  }

  @override
  String scaleFailedToConnect(Object scale) {
    return '秤 $scale 连接失败。';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower2 => '请重试。如果问题持续，请将秤关机后重新开机。';

  @override
  String get wakeTheScaleAndTryAgainIf => '请唤醒秤后重试。如果问题持续，请关闭再开启蓝牙。';

  @override
  String get machineDisconnectedUnexpectedly => '咖啡机意外断开连接。';

  @override
  String get checkTheMachineIsPoweredOnAnd => '请确认咖啡机已开机并在范围内，然后重新连接。';

  @override
  String get scaleDisconnectedUnexpectedly => '秤意外断开连接。';

  @override
  String get theScaleMayHavePoweredOffOr => '秤可能已关机或超出范围。请唤醒秤并重新连接。';

  @override
  String get failedToStartBluetoothScan => '无法开始蓝牙扫描。';

  @override
  String get grantBluetoothPermissionInSystemSettingsAnd => '请在系统设置中授予蓝牙权限后重试。';

  @override
  String get checkThatBluetoothIsEnabledAndRetry => '请确认蓝牙已开启后重试。';

  @override
  String get couldNotReadTheGithubCredentialOpen =>
      '无法读取 GitHub 凭据。请打开“高阶”设定进行替换或移除。';

  @override
  String get couldNotVerifyYourDecentAccountCheck =>
      '无法验证您的 Decent 账户。请检查连接后重试。';

  @override
  String get youMustBeLoggedInToYour2 => '您必须登录 Decent 账户才能提交反馈。';

  @override
  String get feedbackServiceIsNotConfiguredOpenAdvanced =>
      '反馈服务未配置。请打开“高阶”设定添加 GitHub 令牌，或使用内置反馈令牌的版本。';

  @override
  String get failedToCreateGithubIssue => '创建 GitHub 问题失败';

  @override
  String get githubRejectedTheConfiguredCredentialOpenAdvanced =>
      'GitHub 拒绝了所配置的凭据。请打开“高阶”设定进行替换或移除。';

  @override
  String get githubResponseRejectedForSecurityReasons =>
      '出于安全原因，已拒绝 GitHub 的响应。';

  @override
  String get startup => '启动';

  @override
  String get aNewerVersion => '更新的版本';

  @override
  String get actionLoad => '加载';

  @override
  String get actionUnload => '卸载';

  @override
  String get actionReload => '重新加载';

  @override
  String get actionRemove => '移除';

  @override
  String get actionSettings => '设定';

  @override
  String get scopeRead => '读取';

  @override
  String get unknownValue => '未知';

  @override
  String pluginRequiresDecaid(Object minimum, Object current) {
    return '此插件需要 Decaid $minimum 或更高版本。您正在运行 $current。';
  }

  @override
  String get sendFeedbackAction => '发送反馈';

  @override
  String get wordMachines => '咖啡机';

  @override
  String get wordScales => '秤';

  @override
  String get wordGrinders => '磨豆机';

  @override
  String get wordDevices => '设备';

  @override
  String get wordClean => '无改动';

  @override
  String get wordDirty => '有改动';

  @override
  String get afterARestart => '重新启动后。';

  @override
  String get afterAReconnect => '重新连接后。';

  @override
  String get inAnEarlierVerification => '先前验证。';

  @override
  String get wordProfiles => '曲线';

  @override
  String get wordShots => '萃取记录';

  @override
  String get wordEntities => '咖啡豆和磨豆机';

  @override
  String get wordBackup => '备份';

  @override
  String get pluginHoldsSecrets => '此插件保存有密码或令牌';

  @override
  String get skinRepoFormat => 'GitHub 仓库格式无效。请使用：owner/repo';

  @override
  String get skinNoZipAsset => '发布版本中未找到 .zip 资源';

  @override
  String get skinCannotAdopt => '无法沿用所选的皮肤安装。';

  @override
  String get skinNoSafeDirectory => '此皮肤没有可用的安全安装目录。';

  @override
  String get skinUnsafeId => '皮肤 ID 不安全：必须是单个安全的路径名称';

  @override
  String get skinInvalidArchive => '该文件不是有效的皮肤压缩包。';

  @override
  String get skinDamagedArchive => '皮肤压缩包已损坏，无法解压。';

  @override
  String get skinEmptyArchive => '皮肤压缩包中没有任何文件。';

  @override
  String get skinReservedId => '皮肤包声明了保留的皮肤 ID。';

  @override
  String get skinNoIndex => '皮肤包中没有 index.html 文件。';

  @override
  String get skinManifestNotJson => '皮肤清单不是有效的 JSON。';

  @override
  String get backupInvalidArchive => '服务器返回的备份压缩包无效。';

  @override
  String get backupCannotAccess => '无法访问所选文件。';

  @override
  String get backupTooLarge => '服务器返回的内容过大。';

  @override
  String serialNumberValue(Object serial) {
    return '序列号 $serial';
  }

  @override
  String installedBuildValue(Object build) {
    return '已安装构建 $build';
  }

  @override
  String addsPermissions(Object permissions) {
    return '新增 $permissions';
  }

  @override
  String skinAssetNotFound(Object asset) {
    return '未找到资源：$asset';
  }

  @override
  String skinNotFound(Object skin) {
    return '未找到皮肤：$skin';
  }

  @override
  String skinNotManaged(Object skin) {
    return '皮肤“$skin”不是受管理的本地安装。';
  }

  @override
  String skinAlreadyHasSource(Object skin) {
    return '皮肤“$skin”已关联到某个来源。';
  }

  @override
  String skinBundledCannotAdopt(Object skin) {
    return '无法沿用内置皮肤“$skin”。';
  }

  @override
  String skinAdoptManifestOnly(Object skin, Object manifestId) {
    return '只有声明清单 ID 为“$manifestId”的皮肤包才能沿用皮肤“$skin”。';
  }

  @override
  String skinDeclaresOther(Object skin, Object manifestId, Object received) {
    return '皮肤“$skin”声明的是“$manifestId”，但下载的皮肤包声明的是“$received”。';
  }

  @override
  String skinReservedOther(Object skin, Object source) {
    return '皮肤“$skin”保留给另一个内置来源，$source 无法沿用。';
  }

  @override
  String skinReservedMismatch(Object skin, Object manifestId, Object reserved) {
    return '皮肤“$skin”声明的是“$manifestId”，与其保留的清单 ID“$reserved”不符。';
  }

  @override
  String skinReservedBundled(Object skin, Object source) {
    return '皮肤“$skin”保留给内置来源，$source 无法沿用。';
  }

  @override
  String skinProvidesOther(Object source, Object manifestId, Object expected) {
    return '$source 提供的清单 ID 是“$manifestId”，而不是“$expected”。';
  }

  @override
  String skinSourceInUse(Object source, Object skin) {
    return '$source 已关联到已安装的皮肤“$skin”。';
  }

  @override
  String skinChangedDuringInstall(Object skin) {
    return '安装完成前，已安装的皮肤“$skin”发生了变化。';
  }

  @override
  String skinSourceAmbiguous(Object source, Object skins, Object advice) {
    return '$source 是多个已安装皮肤（$skins）的来源，因此无法确定要更新哪一个。$advice';
  }

  @override
  String skinSourceIdMismatch(
    Object source,
    Object skin,
    Object received,
    Object advice,
  ) {
    return '$source 提供已安装的皮肤“$skin”，但下载的皮肤包声明了不同的皮肤 ID（“$received”）。$advice';
  }

  @override
  String skinCrossSource(
    Object skin,
    Object source,
    Object rejected,
    Object advice,
  ) {
    return '皮肤“$skin”已从 $source 安装，因此未进行替换（$rejected）。两个来源不能提供相同的皮肤 ID：$advice';
  }

  @override
  String skinManifestInvalidValue(Object field) {
    return '皮肤清单中的“$field”值无效。';
  }

  @override
  String get unitGrams => '克';

  @override
  String get unitMinutes => '分钟';

  @override
  String get pluginAutoFlowCalDescription =>
      '让咖啡机的流量估算与您的秤一致，可自动校准，或为每条曲线设定手动值。请留意校准的变更。';

  @override
  String get pluginAutoFlowCalEnabledLabel => '启用流量校准';

  @override
  String get pluginAutoFlowCalEnabledHelp =>
      '允许对已连接的 DE1 进行自动和手动流量校准。请在两次萃取之间更改，并等待每次更改完成。';

  @override
  String get pluginDcampDescription => '在 Decaid 中使用 dcamp 论坛';

  @override
  String get pluginDecentProfileDescription =>
      '根据咖啡豆和研磨特性生成优化的特浓咖啡曲线。请按您当前的咖啡豆进行设定，然后连接 profileGenerated WebSocket 事件以接收计算出的曲线。界面也可以将生成的曲线上传到您的曲线库，并加载到已连接的咖啡机。http://localhost:8080/api/v1/plugins/decent-profile.reaplugin/ui';

  @override
  String get pluginDecentProfileRoastDegreeLabel => '烘焙度';

  @override
  String get pluginDecentProfileRoastDegreeHelp =>
      '烘焙度。可选项：Light Roast, Medium-Light Roast, Medium Roast, Medium-Dark Roast, Dark Roast';

  @override
  String get pluginDecentProfileRoastQualityLabel => '烘焙质量';

  @override
  String get pluginDecentProfileRoastQualityHelp =>
      '烘焙质量。可选项：Underdevelopped, Smoky or overroasted, Outstanding, I have no idea';

  @override
  String get pluginDecentProfileOriginLabel => '咖啡豆产地';

  @override
  String get pluginDecentProfileOriginHelp =>
      '咖啡豆产地。可选项：Kenya, Ethiopia, Other Africa, Colombia, Other America, Other';

  @override
  String get pluginDecentProfileHighlightLabel => '想突出的风味';

  @override
  String get pluginDecentProfileHighlightHelp =>
      '想突出的风味。可选项：Body / Mouthfeel, Sweetness and acidity, Floral and fruity flavors, Chocolate and nuts flavors, I\'m not sure';

  @override
  String get pluginDecentProfileAvoidLabel => '想避免的风味';

  @override
  String get pluginDecentProfileAvoidHelp =>
      '想避免的风味。可选项：Sourness or high acidity, Bitterness or astringency, Nothing in particular';

  @override
  String get pluginDecentProfileStrengthLabel => '目标浓度';

  @override
  String get pluginDecentProfileStrengthHelp =>
      '目标浓度。可选项：Allongé (4.5 - 5.5% TDS), Low intensity (7.0 - 7.5% TDS), 7.5 - 8.0% TDS, 8.0 - 8.5% TDS, 8.5 - 9.0% TDS, Average intensity (9.0 - 9.5% TDS), 9.5 - 10% TDS, 10.5 - 11.5% TDS, High intensity (11.5 - 12.5% TDS)';

  @override
  String get pluginDecentProfileBasketLabel => '粉碗类型';

  @override
  String get pluginDecentProfileBasketHelp =>
      '粉碗类型。可选项：High precision double (Decent, VST), Single (Decent 7g, LM Strada 7g), High precision + paper filter below the puck, Reneka Micro-Sieve or IMS Super Fine';

  @override
  String get pluginDecentProfileDoseLabel => '咖啡豆重';

  @override
  String get pluginDecentProfileDoseHelp =>
      '咖啡豆重。可选项：9 g, 9,5 g, 10 g, 11 g, 12 g, 13 g, 14 g, 15 g, 16 g, 17 g, 18 g, 19 g, 20 g, 21 g, 22 g, 23 g, 24 g';

  @override
  String get pluginDecentProfilePuckPrepLabel => '布粉质量';

  @override
  String get pluginDecentProfilePuckPrepHelp =>
      '布粉质量。可选项：Can be improved, OK, I am not sure';

  @override
  String get pluginDecentProfileProfileTitleLabel => '曲线标题';

  @override
  String get pluginDecentProfileProfileTitleHelp =>
      '输出文件中使用的曲线标题（默认：\"Your Next Decent Profile\"）';

  @override
  String get pluginDecentProfileProfileFormatLabel => '输出格式';

  @override
  String get pluginDecentProfileProfileFormatHelp =>
      '输出格式：legacy-tcl 或 json-v2（默认：legacy-tcl）';

  @override
  String get pluginDecentProfileLayoutLabel => '界面布局';

  @override
  String get pluginDecentProfileLayoutHelp =>
      '界面布局。可选项：baseline（双栏、Inter 字体、橙色）或 decent（单栏堆叠、绿色）。默认：decent';

  @override
  String get pluginDye2Description => 'Decent 咖啡机的咖啡豆、磨豆机和设备管理';

  @override
  String get pluginSettingsDescription =>
      '在可嵌入的 HTML 页面中显示 Decent 应用和咖啡机设定。http://localhost:8080/api/v1/plugins/settings.reaplugin/ui';

  @override
  String get pluginSettingsRefreshIntervalLabel => '自动刷新间隔';

  @override
  String get pluginSettingsRefreshIntervalHelp => '自动刷新间隔（秒，0 为停用）';

  @override
  String get pluginShotUploadDescription =>
      '将您的萃取记录上传到 decentespresso.com 的 Decent 账户，并在咖啡机闲置时补传符合条件的本地萃取记录。优先使用记录中的咖啡机身份，旧记录则使用已连接的真实咖啡机。默认关闭：启用自动上传萃取记录即可开始使用。';

  @override
  String get pluginShotUploadAutoUploadHelp => '萃取完成后自动上传（需主动开启，默认关闭）';

  @override
  String get pluginShotUploadLengthThresholdHelp => '仅上传超过此秒数的萃取记录（跳过冲洗）';

  @override
  String get pluginTimeToReadyDescription => '检查咖啡机当前状态，并估算还需多久可以开始冲煮';

  @override
  String get pluginTimeToReadyStabilisationLabel => '稳定时间';

  @override
  String get pluginTimeToReadyStabilisationHelp =>
      '咖啡机加热完成后，到真正就绪所需的分钟数。此处仅作示例';

  @override
  String get pluginVisualizerDescription => '将萃取记录上传到 Visualizer，并同步回您编辑过的萃取信息';

  @override
  String get pluginVisualizerUsernameLabel => 'Visualizer 用户名';

  @override
  String get pluginVisualizerUsernameHelp => 'Visualizer 用户名';

  @override
  String get pluginVisualizerPasswordLabel => 'Visualizer 密码';

  @override
  String get pluginVisualizerPasswordHelp => 'Visualizer 密码';

  @override
  String get pluginVisualizerAutoUploadLabel => '自动上传萃取记录';

  @override
  String get pluginVisualizerLengthThresholdLabel => '最短萃取时长';

  @override
  String get pluginVisualizerLengthThresholdHelp => '仅上传超过此时长（秒）的萃取记录';

  @override
  String get pluginVisualizerBackSyncLabel => '从 Visualizer 同步编辑内容';

  @override
  String get pluginVisualizerBackSyncHelp =>
      '将您在 Visualizer 上编辑的信息（备注、TDS、EY、喜好度、咖啡豆/磨豆机）同步回本地萃取记录。只会更改您自己上传的萃取记录。';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsLabel => '回传同步检查间隔';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsHelp =>
      '检查 Visualizer 回传更改的频率（秒，最少 60）';

  @override
  String get optionNone => '没有';

  @override
  String get githubStorageFailed => '无法存储 GitHub 凭据。请检查设备的安全存储后重试。';

  @override
  String get updateChangedReview => '更新已发生变化。请重新查看其权限。';

  @override
  String get selectReapluginFolder => '请选择以 .reaplugin 结尾的文件夹。';

  @override
  String get folderAccessDenied => '无法访问所选文件夹。请重新选择并允许文件访问。';

  @override
  String get serverInvalidResponse => '服务器返回的响应无效。';

  @override
  String get wordSensor => '感应器';

  @override
  String get wordReplay => '回放';

  @override
  String get feedbackLinkUnfinished =>
      '反馈已创建，但与 Decent 支持团队的关联未完成。请检查网络连接；问题可在 GitHub 上查看。';

  @override
  String get feedbackCredentialRejected =>
      '反馈已创建，但 GitHub 拒绝了所配置的凭据。请打开“高阶”设定进行替换或移除。';

  @override
  String get feedbackLinkCannotRead =>
      '反馈已创建，但关联 Decent 支持团队时无法读取该问题。请检查 GitHub Issues 权限；问题可在 GitHub 上查看。';

  @override
  String get feedbackLinkCannotUpdate =>
      '反馈已创建，但关联 Decent 支持团队时无法更新该问题。请检查 GitHub Issues 权限；问题可在 GitHub 上查看。';

  @override
  String get feedbackInvalidAttachment => 'GitHub 返回的附件网址无效。请重试，或取消勾选日志/移除截图。';

  @override
  String feedbackAttachmentsFailed(Object advice) {
    return '无法上传附件。请检查 Gists 写入权限，然后重试，或取消勾选日志/移除截图。$advice';
  }

  @override
  String get translation => '翻译';

  @override
  String get flagWrongTranslations => '标记错误翻译';

  @override
  String get flagWrongTranslationsHelp =>
      '在大多数页面上显示标记按钮。点击按钮，再点击要更正的文字。按钮挡住内容时可以拖动。在皮肤、萃取、蒸汽和咖啡机调试页面上以及咖啡机运行时隐藏。关闭应用后自动关闭。';

  @override
  String get tapTheWrongText => '请点击有误的文字';

  @override
  String get thatTextCantBeSelected =>
      '无法报告该文字。此处只能更正应用自身的文字，不包括名称、账户信息或输入的内容。';

  @override
  String get suggestATranslation => '建议更好的翻译';

  @override
  String get suggestATranslationNotice =>
      '将作为公开的 GitHub 问题发送：以下显示的全部内容都会公开。您必须登录 Decent 账户。';

  @override
  String get englishText => '英文原文';

  @override
  String get currentTranslation => '当前文字';

  @override
  String get betterTranslation => '更好的文字';

  @override
  String get enterADifferentTranslation => '请输入与当前不同的文字。';

  @override
  String keepThesePartsUnchanged(String parts) {
    return '请保留这些部分不变：$parts';
  }

  @override
  String get selectYourMachine => '选择您的咖啡机';

  @override
  String get machineNeedsAccountToBeIdentified =>
      '此咖啡机未提供序列号或型号。请关联您的 Decent 账户，以便 Decaid 识别它。';

  @override
  String get linkAccount => '关联账户';

  @override
  String get pluginSetUpSurface => '设置';

  @override
  String get pluginDiagnosticsSurface => '诊断';

  @override
  String unableToOpenPluginSurface(Object pluginName) {
    return '无法打开 $pluginName';
  }

  @override
  String get pluginNeedsSetup => '需要设置';

  @override
  String machineControlReviewTitle(Object pluginName) {
    return '允许 $pluginName 控制机器？';
  }

  @override
  String get machineControlReviewBody =>
      '它将能够开始和停止萃取，并更改机器设定和校准。您可以稍后在“设定 > 插件”中更改。';
}

/// The translations for Chinese, using the Han script (`zh_Hant`).
class AppLocalizationsZhHant extends AppLocalizationsZh {
  AppLocalizationsZhHant() : super('zh_Hant');

  @override
  String get appTitle => 'Decaid';

  @override
  String get settings => '設定';

  @override
  String get devices => '裝置';

  @override
  String get data => '資料';

  @override
  String get skins => '皮膚';

  @override
  String get account => '帳戶';

  @override
  String get plugins => '外掛';

  @override
  String get advanced => '高階';

  @override
  String get notifications => '通知';

  @override
  String get cancel => '取消';

  @override
  String get close => '關閉';

  @override
  String get later => '稍後';

  @override
  String get returnToSkin => '返回皮膚';

  @override
  String get openInYourBrowser => '在瀏覽器中開啟';

  @override
  String get browserHeroDescription =>
      '此裝置內建的網頁檢視不穩定，因此介面不會在應用程式內顯示。請改用瀏覽器開啟：點擊下方的「開啟瀏覽器」，或用手機或筆記型電腦掃描 QR 碼。';

  @override
  String webUiQrLabel(String url) {
    return '用於開啟 WebUI 的 QR 碼：$url';
  }

  @override
  String get copyUrl => '複製網址';

  @override
  String get urlCopied => '網址已複製';

  @override
  String get openBrowser => '開啟瀏覽器';

  @override
  String get connectYourMachine => '連接您的咖啡機';

  @override
  String get noMachineConnected => '未連接咖啡機。請掃描以尋找並連接您的 Decent 咖啡機。';

  @override
  String get scanForDevices => '掃描裝置';

  @override
  String get pickASkin => '選擇皮膚';

  @override
  String get exportLogs => '匯出日誌';

  @override
  String get sendFeedback => '傳送回饋';

  @override
  String get webUiNotRunning => 'WebUI 未執行';

  @override
  String get webViewNotAvailable => 'WebView 無法使用';

  @override
  String get skinFailedToLoad => '皮膚載入失敗';

  @override
  String get webUiNotRunningDescription => '目前沒有正在執行的皮膚。請選擇一個皮膚開始使用，或透過瀏覽器連接。';

  @override
  String get webViewNotAvailableDescription =>
      '此平台不支援應用程式內 WebView。請在其他裝置上使用瀏覽器存取完整介面。';

  @override
  String get skinFailedToLoadDescription => '載入皮膚時發生錯誤。請嘗試選擇其他皮膚，或匯出日誌以排查問題。';

  @override
  String get noMachine => '未連接咖啡機';

  @override
  String get noScale => '未連接秤';

  @override
  String get connected => '已連接';

  @override
  String get connecting => '連接中';

  @override
  String get machineStateConnecting => '連接中';

  @override
  String get machineStateIdle => '待機';

  @override
  String get machineStateHeating => '加熱中';

  @override
  String get machineStateSleep => '休眠';

  @override
  String get machineStateEspresso => '特濃咖啡';

  @override
  String get machineStateHotWater => '熱水';

  @override
  String get machineStateFlush => '灌水';

  @override
  String get machineStateSteam => '蒸汽';

  @override
  String get machineStateSteamRinse => '蒸汽沖洗';

  @override
  String get machineStateNeedsWater => '需要加水';

  @override
  String get machineStateError => '錯誤';

  @override
  String get machineStatePumpZeroing => '泵歸零中';

  @override
  String get machineStateNoAc => '無交流電源';

  @override
  String get machineStateFrontSwitchOff => '前方開關已關閉';

  @override
  String get showWebUiQr => '顯示 WebUI QR 碼';

  @override
  String get scanToConnect => '掃描以連接';

  @override
  String get general => '一般';

  @override
  String get language => '語言';

  @override
  String get systemDefault => '跟隨系統';

  @override
  String get appearance => '外觀';

  @override
  String get skinNavigationGuide => '皮膚導覽指引';

  @override
  String get skinNavigationGuideDescription => '開啟皮膚時顯示如何返回主面板';

  @override
  String get updates => '更新';

  @override
  String get updateChannel => '更新通道';

  @override
  String get automaticContentUpdates => '自動更新皮膚和外掛';

  @override
  String get automaticUpdateChecks => '自動更新檢查';

  @override
  String get automaticContentUpdatesDescription => '每 12 小時檢查一次皮膚和外掛更新';

  @override
  String get automaticUpdateChecksDescription => '每 12 小時檢查一次更新';

  @override
  String get checkForUpdates => '檢查更新';

  @override
  String get power => '電源';

  @override
  String get batteryAndCharging => '電池與充電';

  @override
  String get sleepAndWake => '休眠與喚醒';

  @override
  String get keepScreenAwake => '保持螢幕開啟';

  @override
  String get keepScreenAwakeDescription => '應用程式執行時防止平板電腦螢幕關閉';

  @override
  String get security => '安全性';

  @override
  String get about => '關於';

  @override
  String get themeSystem => '系統';

  @override
  String get themeLight => '淺色';

  @override
  String get themeDark => '深色';

  @override
  String get systemTheme => '系統主題';

  @override
  String get lightTheme => '淺色主題';

  @override
  String get darkTheme => '深色主題';

  @override
  String get stable => '正式版';

  @override
  String get beta => '公測版';

  @override
  String get stableDescription => '僅限正式發布版本';

  @override
  String get betaDescription => '正式版本和預先發布版本';

  @override
  String get chargingAlways => '一律充電';

  @override
  String get chargingLifespan => '延長壽命';

  @override
  String get chargingBalanced => '平衡';

  @override
  String get chargingAlwaysReady => '隨時可用';

  @override
  String get disabled => '已停用';

  @override
  String sleepAfterMinutes(int minutes) {
    return '$minutes 分鐘後休眠';
  }

  @override
  String get noSleepTimeout => '已啟用，不自動休眠';

  @override
  String get version => '版本';

  @override
  String get build => '組建';

  @override
  String get commit => '提交';

  @override
  String get branch => '分支';

  @override
  String get license => '授權';

  @override
  String get licensedUnderGpl => '依據 GNU 通用公共授權條款 v3.0 授權';

  @override
  String get viewGplLicense => '檢視 GPL v3 授權';

  @override
  String get autoUpdateUnavailable => '無法使用自動更新';

  @override
  String get autoUpdateUnavailableDescription =>
      '無法在此 Mac 上設定內建更新程式。請從 GitHub Releases 下載最新的 Decaid 版本。';

  @override
  String get openReleasesButton => '開啟發布頁面';

  @override
  String get openReleases => '開啟發布頁面';

  @override
  String get checkingForUpdates => '正在檢查更新...';

  @override
  String get onLatestVersion => '您使用的是最新版本';

  @override
  String get rateLimitedTryLater => '已達到 GitHub 請求限制。請稍後再試，或從發布頁面下載更新。';

  @override
  String rateLimitedResumesAt(String time) {
    return '已達到 GitHub 請求限制。更新檢查將於 $time 恢復，您也可以從發布頁面下載更新。';
  }

  @override
  String noMappingFor(Object device) {
    return '$device 沒有對應的頁面';
  }

  @override
  String get accountServiceNotAvailable => '帳戶服務不可用';

  @override
  String get recoveryPackageSaved => '恢復資料包已儲存。';

  @override
  String couldNotSaveTheRecoveryPackage(Object error) {
    return '無法儲存恢復資料包：$error';
  }

  @override
  String get resetLocalDatabase => '要重置本地資料庫嗎？';

  @override
  String get thisWillRemoveTheLocalDatabaseIts =>
      '這會刪除本地資料庫及其 WAL 和 SHM 檔案，以及本地 Hive 儲存。';

  @override
  String get noRecoveryPackageHasBeenSavedThis => '本次執行尚未儲存恢復資料包。這些資料可能無法恢復。';

  @override
  String get resetLocalDatabase2 => '重置本地資料庫';

  @override
  String get resetWithoutASavedCopy => '不儲存副本直接重置';

  @override
  String get dataClearedCloseAndReopenDecaid => '資料已清除。請關閉並重新開啟 Decaid。';

  @override
  String couldNotResetTheLocalDatabase(Object error) {
    return '無法重置本地資料庫：$error';
  }

  @override
  String couldNotRename(Object renameFailures) {
    return '無法重新命名：$renameFailures';
  }

  @override
  String couldNotDelete(Object leftovers) {
    return '無法刪除：$leftovers';
  }

  @override
  String couldNotClearAllData(Object details) {
    return '無法清除所有資料：$details';
  }

  @override
  String get theLocalDatabaseCouldNotBeSafely => '無法安全地開啟或更新本地資料庫';

  @override
  String get decaidStoppedBecauseItsLocalDatabaseCould =>
      '由於無法開啟或更新本地資料庫，Decaid 已停止。您的現有資料保持原樣，未作更改。';

  @override
  String diagnostic(Object detail) {
    return '診斷資訊：$detail';
  }

  @override
  String logFile(Object logFilePath) {
    return '日誌檔案：$logFilePath';
  }

  @override
  String get pleasePreserveYourDataAndShareYour =>
      '請保留您的資料，並將日誌（以及資料包，如有）傳送給 Decent 支援團隊，然後使用更新版本的 Decaid 或在協助下修復後再重試。';

  @override
  String get saveRecoveryPackage => '儲存恢復資料包';

  @override
  String get decaidCouldNotStart => 'Decaid 無法啟動';

  @override
  String get decaidStoppedBeforeStartingItsNormalServices =>
      'Decaid 在啟動正常服務之前已停止，並且沒有以精簡模式啟動。';

  @override
  String get decaidHasNotStartedItsNormalServices => 'Decaid 尚未啟動正常服務。';

  @override
  String get doNotClearAppDataOrReinstall =>
      '顯示此訊息時，請勿清除應用程式資料或重新安裝 Decaid。恢復記錄與應用程式儲存在一起，清除應用程式資料會將其刪除。';

  @override
  String get recoveryStatus => '恢復狀態';

  @override
  String get preparingThisDecaidForANewOwner => '正在為新使用者準備此 Decaid';

  @override
  String get preparedForANewOwner => '已為新使用者準備就緒';

  @override
  String get readyToStartForItsNewOwner => '可以為新使用者啟動';

  @override
  String get decaidRecoveryStateCouldNotBeRead => '無法讀取 Decaid 恢復狀態';

  @override
  String get aResetToHandThisDeviceTo =>
      '將此裝置移交給新使用者的重置已開始但未完成。只有在重置繼續並透過驗證後，Decaid 才會繼續執行，因此不會顯示新舊使用者混合的狀態。';

  @override
  String get theResetFinishedNormalStartupStaysBlocked =>
      '重置已完成。在確認移交之前，正常啟動將保持阻止狀態。';

  @override
  String get closeDecaidThisProcessMustNotConsume =>
      '請關閉 Decaid。當前程序不能處理自己發起的移交。';

  @override
  String get anEarlierProcessPreparedThisDeviceSo =>
      '此裝置已由先前的程序準備好，可以進行受保護的客戶啟動。Decaid 不會自行開始客戶設定，因為僅憑該標記無法證明前任使用者的資料已被清除。';

  @override
  String get theNewOwnerRecoveryRecordIsUnreadable =>
      '新使用者恢復記錄無法讀取或含義不明。為安全起見，Decaid 不會在所有權未知的情況下啟動。';

  @override
  String get flow => '流量';

  @override
  String get pressure => '壓力';

  @override
  String get targetFlow => '目標流量';

  @override
  String get targetPressure => '目標壓力';

  @override
  String get groupTemp => '衝煮頭溫度';

  @override
  String get mixTemp => '混合水溫';

  @override
  String get targetGroupTemp => '目標衝煮頭溫度';

  @override
  String get targetMixTemp => '目標混合水溫';

  @override
  String get steamTemp => '蒸汽溫度';

  @override
  String get weight => '重量';

  @override
  String get weightFlow => '重量流速';

  @override
  String get aSecureConnectionCouldNotBeEstablished => '無法建立安全連線。請稍後重試。';

  @override
  String get theConnectionTookTooLongTryAgain => '連線超時。請重試。';

  @override
  String get checkYourInternetConnectionAndTryAgain => '請檢查網路連線後重試。';

  @override
  String couldnt(Object action) {
    return '無法$action。';
  }

  @override
  String get someUpdatesCouldntBeCompleted => '部分更新未能完成。';

  @override
  String get checkTheAffectedItemsAndTryAgain => '請檢查受影響的專案後重試。';

  @override
  String get theDownloadedDataOrPackageIsInvalid => '下載的資料或安裝包無效。請檢查來源後重試。';

  @override
  String get checkStorageSpaceAndFilePermissionsThen => '請檢查儲存空間和檔案權限後重試。';

  @override
  String get tryAgain => '請重試。';

  @override
  String get bugReport => '錯誤報告';

  @override
  String get featureRequest => '功能建議';

  @override
  String get question => '問題';

  @override
  String get other => '其他';

  @override
  String get decaidCouldNotStartItsServices => 'Decaid 無法啟動其服務';

  @override
  String get theNativePluginsThisAppRunsOn =>
      '此應用程式所需的原生外掛未能註冊，因此 Decaid 已停止，而不是以精簡狀態啟動。請重新啟動 Decaid；如果問題重複出現，請傳送以下日誌檔案。';

  @override
  String get aboutDecaid => '關於 Decaid';

  @override
  String get quitDecaid => '退出 Decaid';

  @override
  String get view => '顯示';

  @override
  String get backToDashboard => '返回主面板';

  @override
  String get useNativeMacosWebview => '使用 macOS 原生 WebView';

  @override
  String get androidSetup => 'Android 設定';

  @override
  String get welcome => '歡迎';

  @override
  String get welcomeScreen => '歡迎螢幕';

  @override
  String get welcomeToDecaid => '歡迎使用 Decaid';

  @override
  String get controlYourDecentEspressoMachineManageProfiles =>
      '控制您的 Decent 咖啡機、管理曲線並追蹤每次萃取，就在這裡，或使用網路中的任何裝置。';

  @override
  String get comingFromDe1appYouCanImportYour => '從 De1App 轉來？下一步可以匯入您的資料。';

  @override
  String get getStarted => '開始使用';

  @override
  String get whiteDe1OnASunlitWoodenTable => '陽光下木桌上的白色 DE1';

  @override
  String get decentAccount => 'Decent 帳戶';

  @override
  String get shotUpload => '萃取上傳';

  @override
  String get permissions => '權限';

  @override
  String get importData => '匯入資料';

  @override
  String get connectDevices => '連線裝置';

  @override
  String get hidden => '隱藏';

  @override
  String get notStarted => '未開始';

  @override
  String get viewed => '已檢視';

  @override
  String get completed => '已完成';

  @override
  String get skipped => '已跳過';

  @override
  String get blocked => '已阻止';

  @override
  String get needsAttention => '需要處理';

  @override
  String get setupStep => '設定步驟';

  @override
  String get back => '返回';

  @override
  String get setupCouldNotContinueTryAgain => '設定無法繼續。請重試。';

  @override
  String get retry => '重試';

  @override
  String get storingShots => '正在儲存萃取紀錄';

  @override
  String get storageError => '儲存錯誤';

  @override
  String get profileImportError => '曲線匯入錯誤';

  @override
  String get settingsImportError => '設定匯入錯誤';

  @override
  String get parseError => '解析錯誤';

  @override
  String storageError2(Object entity) {
    return '$entity儲存錯誤';
  }

  @override
  String get scanQrCodeToVisitWithYour => '掃描QR 碼，用您的裝置訪問';

  @override
  String get thisWillOpenWebuiInTheBrowser => '這將在您裝置的瀏覽器中開啟 WebUI';

  @override
  String get quickGlance => '快速概覽';

  @override
  String get quickSettings => '快速設定';

  @override
  String get ipAddress => 'IP 地址：';

  @override
  String get webuiError => 'WebUI 錯誤：';

  @override
  String get dismiss => '關閉';

  @override
  String get startingWebui => '正在啟動 WebUI';

  @override
  String get starting => '正在啟動...';

  @override
  String get open => '開啟';

  @override
  String get startWebui => '啟動 WebUI';

  @override
  String noFound(Object label) {
    return '未找到$label。';
  }

  @override
  String id(Object deviceId) {
    return 'ID：$deviceId';
  }

  @override
  String get selectAMachineFromTheList => '從列表中選擇咖啡機';

  @override
  String get skipDeviceSetup => '跳過裝置設定';

  @override
  String get youCanConnectYourMachineLaterFrom => '您可以稍後在主面板中連線咖啡機。';

  @override
  String get headsUp => '請注意';

  @override
  String get androidCompatibilityWarning => 'Android 相容性警告';

  @override
  String get yourAndroidVersionMayHaveReducedPerformance =>
      '您的 Android 版本可能效能較低，並存在 WebView 問題。完整體驗在 Android 12 及更高版本上效果最佳。';

  @override
  String get youCanKeepGoingSomeScreensMay => '您可以繼續使用，只是部分畫面可能會較慢。';

  @override
  String get continueLabel => '繼續';

  @override
  String get startingDecaid => '正在啟動 Decaid';

  @override
  String error(Object error) {
    return '錯誤：$error';
  }

  @override
  String get decaidIsStarting => 'Decaid 正在啟動...';

  @override
  String get checkingInternetConnection => '正在檢查網路連線';

  @override
  String get linkYourDecentAccount => '關聯您的 Decent 帳戶';

  @override
  String get linkYourDecentAccount2 => '關聯您的 Decent 帳戶';

  @override
  String get syncYourProfilesBeansAndShotsAcross => '在多臺裝置間同步曲線、咖啡豆和萃取紀錄。';

  @override
  String get skipForNow => '暫時跳過';

  @override
  String get connectToTheInternet => '連線到網際網路';

  @override
  String get internetConnectionUnavailable => '無法連線網際網路';

  @override
  String get accountLoginCloudSyncAndSkinDownloads =>
      '帳戶登入、雲同步和皮膚下載需要網路連線。離線時仍可控制咖啡機和使用已安裝的皮膚。';

  @override
  String get checkAgain => '再次檢查';

  @override
  String get continueOffline => '離線繼續';

  @override
  String get noDe1appDataFound => '未找到 De1App 資料';

  @override
  String get zipImportFailed => 'ZIP 匯入失敗';

  @override
  String get fatalError => '嚴重錯誤';

  @override
  String get copyingFilesFromSelectedFolder => '正在從所選資料夾複製檔案';

  @override
  String get preparingImport => '正在準備匯入';

  @override
  String copyingFiles(Object filesCopied, Object filesToCopy) {
    return '正在複製檔案... $filesCopied / $filesToCopy';
  }

  @override
  String get preparingImport2 => '正在準備匯入...';

  @override
  String get scanningFolder => '正在掃描資料夾';

  @override
  String get scanningFolder2 => '正在掃描資料夾...';

  @override
  String get requestingPermissions => '正在請求權限';

  @override
  String get requestingPermissions2 => '正在請求權限...';

  @override
  String get uploadYourShotHistoryToYourAccount =>
      '將您的萃取歷史上傳到 decentespresso.com 帳戶，輕鬆回顧、比較和分享。';

  @override
  String get youCanChangeThisLaterInSettings => '您可以稍後在“設定”中更改。';

  @override
  String get couldNotCheckYourAccountTryAgain => '無法檢查您的帳戶。請重試。';

  @override
  String get couldNotLoadYourShotUploadSetting => '無法載入萃取上傳設定。請重試。';

  @override
  String get couldNotSaveYourChoiceTryAgain => '無法儲存您的選擇。請重試。';

  @override
  String get notNow => '暫不';

  @override
  String get uploadMyShots => '上傳我的萃取紀錄';

  @override
  String get photoUnavailable => '照片不可用';

  @override
  String get isYourMachinePoweredOn => '咖啡機已開機嗎？';

  @override
  String get makeSureYourDecentEspressoMachineIs =>
      '請確認您的 Decent 咖啡機已開機並完成啟動過程。';

  @override
  String get yesItsOn => '是的，已開機';

  @override
  String get bluetoothPermissionRequired => '需要藍牙權限';

  @override
  String get isBluetoothEnabled => '藍牙已開啟嗎？';

  @override
  String get decaidNeedsBluetoothPermissionToDiscoverYour =>
      'Decaid 需要藍牙權限才能找到您的咖啡機。請前往“設定 > 隱私與安全性 > 藍牙”，為 Decaid 開啟權限。';

  @override
  String bluetoothAdapterState(Object adapterState) {
    return '藍牙介面卡狀態：$adapterState';
  }

  @override
  String get openSettings => '開啟設定';

  @override
  String get isAnotherAppConnected => '是否有其他應用程式已連線？';

  @override
  String get onlyOneAppCanConnectToYour =>
      '同一時間只能有一個應用程式透過藍牙連線咖啡機。請關閉其他已連線咖啡機的應用程式（例如 De1App），然後重試。';

  @override
  String get iveClosedOtherApps => '我已關閉其他應用程式';

  @override
  String get checkSystemBluetoothSettings => '檢查系統藍牙設定';

  @override
  String get onMacosIfYourDe1AppearsAs =>
      '在 macOS 上，如果您的 DE1 在“系統設定 > 藍牙”中顯示為“已連線”，系統可能不會讓應用程式掃描到它。請在那裡斷開連線，然後重新掃描。';

  @override
  String get iveChecked => '我已檢查';

  @override
  String get continueToDashboard => '前往主面板';

  @override
  String get scanAgain => '重新掃描';

  @override
  String get tryDemoMode => '試用演示模式';

  @override
  String get troubleshoot => '排查問題';

  @override
  String get exportLogs2 => '匯出日誌';

  @override
  String get noBluetoothDevicesFound => '未找到藍牙裝置';

  @override
  String get noBluetoothDevicesWereDetectedAtAll => '未檢測到任何藍牙裝置';

  @override
  String get connectionFailed => '連線失敗';

  @override
  String foundButConnectionFailed(Object deviceName, Object error) {
    return '已找到 $deviceName，但連線失敗：$error';
  }

  @override
  String get preferredMachineNotFound => '未找到首選咖啡機';

  @override
  String get yourPreferredMachineWasntFoundDuringThe => '掃描時未找到您的首選咖啡機';

  @override
  String get noDecentMachinesFound => '未找到 Decent 咖啡機';

  @override
  String bleDevicesFoundButNoneMatchedA(Object totalBleDevicesSeen) {
    return '找到 $totalBleDevicesSeen 臺藍牙裝置，但沒有 Decent 咖啡機';
  }

  @override
  String steps(Object count) {
    return '$count 個步驟';
  }

  @override
  String stepOf(Object index, Object count) {
    return '第 $index 步，共 $count 步';
  }

  @override
  String get setupProgress => '設定進度';

  @override
  String get current => '當前';

  @override
  String get controlYourDecentEspressoMachineManageProfiles2 =>
      '控制您的 Decent 咖啡機、管理曲線並追蹤每次萃取。';

  @override
  String get someDeviceServicesDidNotStart => '部分裝置服務未能啟動。';

  @override
  String get androidForegroundServiceDidNotStart => 'Android 前臺服務未能啟動。';

  @override
  String get retryForegroundService => '重試前臺服務';

  @override
  String get readyToImport => '可以匯入';

  @override
  String get foundInYourDe1appFolder => '在您的 De1App 資料夾中找到：';

  @override
  String shots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 條萃取紀錄',
    );
    return '$_temp0';
  }

  @override
  String profiles(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 條曲線',
    );
    return '$_temp0';
  }

  @override
  String get grinderSpecsDye => '磨豆機規格 (DYE)';

  @override
  String get appSettings => '應用程式設定';

  @override
  String get importAll => '全部匯入';

  @override
  String get importingYourData => '正在匯入您的資料...';

  @override
  String get importProgress => '匯入進度';

  @override
  String ofLabel(Object current, Object total, Object phase) {
    return '$phase $current / $total';
  }

  @override
  String shotsProcessed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已處理 $count 條萃取紀錄',
    );
    return '$_temp0';
  }

  @override
  String profilesImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已匯入 $count 條曲線',
    );
    return '$_temp0';
  }

  @override
  String coffeesAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已新增 $count 種咖啡',
    );
    return '$_temp0';
  }

  @override
  String grindersAdded(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已新增 $count 臺磨豆機',
    );
    return '$_temp0';
  }

  @override
  String get selectYourDe1plusFolder => '選擇您的 de1plus 資料夾';

  @override
  String get selectAZipBackupFile => '選擇 .zip 備份檔案';

  @override
  String get importYourData => '匯入您的資料';

  @override
  String get bringYourDataFromDe1appOrRestore => '從 De1App 匯入資料，或恢復 Decaid 備份。';

  @override
  String get importFromDe1app => '從 De1App 匯入';

  @override
  String get importDecaidBackup => '匯入 Decaid 備份';

  @override
  String get importCompleteWithIssues => '匯入完成（有問題）';

  @override
  String get importComplete => '匯入完成';

  @override
  String shotsImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已匯入 $count 條萃取紀錄',
    );
    return '$_temp0';
  }

  @override
  String shotsSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳過 $count 條萃取紀錄',
    );
    return '$_temp0';
  }

  @override
  String profilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳過 $count 條曲線',
    );
    return '$_temp0';
  }

  @override
  String coffeesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳過 $count 種咖啡',
    );
    return '$_temp0';
  }

  @override
  String grindersSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已跳過 $count 臺磨豆機',
    );
    return '$_temp0';
  }

  @override
  String get settingsApplied => '已套用設定';

  @override
  String errors(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count 個錯誤',
    );
    return '$_temp0';
  }

  @override
  String get hideDetails => '隱藏詳情';

  @override
  String get showDetails => '顯示詳情';

  @override
  String get shareReport => '分享報告';

  @override
  String get saveImportReport => '儲存匯入報告';

  @override
  String failedToShareReport(Object error) {
    return '無法分享報告：$error';
  }

  @override
  String get githubRelease => 'GitHub 發布版本';

  @override
  String get githubBranch => 'GitHub 分支';

  @override
  String get zipFile => 'ZIP 檔案';

  @override
  String get folderSnapshot => '資料夾快照';

  @override
  String get anotherDecaidAppIsRunning => '另一個 Decaid 應用程式正在執行';

  @override
  String portIsAlreadyInUseOnlyOne(Object port) {
    return '埠 $port 已被佔用。Decaid 應用程式共用同一個埠，因此同一時間只能執行一個。';
  }

  @override
  String get closeTheOtherDecaidAppThenOpen =>
      '請關閉另一個 Decaid 應用程式，然後重新開啟此應用程式。';

  @override
  String portIsFreeNowCloseThisApp(Object port) {
    return '埠 $port 現已可用。請關閉此應用程式並重新開啟。';
  }

  @override
  String portIsStillInUse(Object port) {
    return '埠 $port 仍被佔用。';
  }

  @override
  String get checking => '正在檢查…';

  @override
  String get closeThisApp => '關閉此應用程式';

  @override
  String get bengleDetails => 'Bengle 詳情';

  @override
  String get de1Details => 'DE1 詳情';

  @override
  String get setState => '設定狀態';

  @override
  String get machineControllerUnavailable => '咖啡機控制器不可用';

  @override
  String get calibration => '校準';

  @override
  String get machineConnectionFailed => '咖啡機連線失敗';

  @override
  String get shotSnapshot => '萃取快照';

  @override
  String get connecting2 => '正在連線…';

  @override
  String get waitingForData => '正在等待資料';

  @override
  String get state => '狀態';

  @override
  String get targetMix => '目標混合水溫';

  @override
  String get targetHead => '目標衝煮頭溫度';

  @override
  String get targetPress => '目標壓力';

  @override
  String get updateFreq => '更新頻率';

  @override
  String get shotSettings => '萃取設定';

  @override
  String get steamSetting => '蒸汽設定';

  @override
  String get targetGroup => '目標衝煮頭溫度';

  @override
  String get waterLevels => '水位';

  @override
  String get waterLevel => '水位';

  @override
  String get threshold => '閾值';

  @override
  String get machineInfo => '咖啡機資訊';

  @override
  String firmware(Object version) {
    return '韌體：$version';
  }

  @override
  String get updateFromFile => '從檔案更新';

  @override
  String get checkStableFirmware => '檢查正式版韌體';

  @override
  String get checkBetaFirmware => '檢查測試版韌體';

  @override
  String get updatingFirmware => '正在更新韌體…';

  @override
  String get aFirmwareUpdateIsAlreadyInProgress => '韌體更新已在進行中';

  @override
  String get firmwareUpdateFailed => '韌體更新失敗';

  @override
  String get ok => '確定';

  @override
  String get sendRawCommand => '傳送原始命令：';

  @override
  String get characteristicForBle => '特徵值（用於藍牙）：';

  @override
  String get eG0000ff01 => '例如 0000ff01-...';

  @override
  String get payload => '資料內容：';

  @override
  String get hexOrAscii => '十六進位制或 ASCII';

  @override
  String get send => '傳送';

  @override
  String get theInstallCouldNotBePrepared => '無法準備安裝。';

  @override
  String get couldNotPrepareThisUpdateNothingWas => '無法準備此更新。未寫入任何內容。';

  @override
  String get noInstallWasStartedThePreparedRelease => '未開始安裝。準備好的版本與此咖啡機不匹配。';

  @override
  String get betaFirmware => '測試版韌體';

  @override
  String get stableFirmware => '正式版韌體';

  @override
  String get installNow => '立即安裝';

  @override
  String releaseBuild(
    Object releaseVersion,
    Object expectedBuild,
    Object model,
    Object wireName,
  ) {
    return '版本 $releaseVersion · 構建 $expectedBuild · $model ($wireName)';
  }

  @override
  String get closingThisDoesNotCancelTheUpload => '關閉此視窗不會取消上傳。';

  @override
  String get theMachineChangedNothingWasPreparedOr => '咖啡機已更換。未在其上準備或安裝任何內容。';

  @override
  String get closeThisAndOpenItAgainOn => '請關閉此視窗，並在您要更新的咖啡機上重新開啟。';

  @override
  String get thisMachineHasNotReportedWhichMachine =>
      '此咖啡機尚未報告其身份。未在其上準備或安裝任何內容。';

  @override
  String get reconnectItThenOpenThisAgain => '請重新連線，然後再次開啟此視窗。';

  @override
  String get checkForFirmware => '檢查韌體';

  @override
  String get checksForAReleaseWithoutDownloadingIt => '僅檢查是否有新版本，不會下載。';

  @override
  String get checkingForPublishedFirmware => '正在檢查已發布的韌體…';

  @override
  String get theFirmwareCheckCouldNotRun => '無法檢查韌體。';

  @override
  String get downloadingAndCheckingTheFirmware => '正在下載並檢查韌體…';

  @override
  String get cancelPreparation => '取消準備';

  @override
  String thisScreenIsBoundToSerialBut(Object bound, Object serial) {
    return '此畫面繫結的序列號為 $bound，但咖啡機報告的序列號為 $serial。';
  }

  @override
  String verifiedRunningBuildSource(
    Object releaseTag,
    Object build,
    Object sourceCommit,
    Object sourceClean,
    Object value,
  ) {
    return '已驗證執行：$releaseTag · 構建 $build · 原始碼 $sourceCommit ($sourceClean) $value';
  }

  @override
  String get theFirmwareSourceReturnedAnUnreadableAnswer => '韌體來源返回了無法讀取的內容。';

  @override
  String get prepareInstall => '準備安裝';

  @override
  String get downloadsAndVerifiesTheUpdateInstallationComes =>
      '下載並驗證更新，之後再進行安裝。';

  @override
  String get noFirmwareIsPublishedForThisMachine => '沒有適用於此咖啡機的已發布韌體。';

  @override
  String get theCheckDidNotFinish => '檢查未完成。';

  @override
  String get theFirmwareSourceIsUnavailable => '韌體來源不可用。';

  @override
  String get theNewestPublishedReleaseCouldNotBe => '無法讀取最新發布的版本。';

  @override
  String release(Object releaseVersion) {
    return '版本 $releaseVersion';
  }

  @override
  String firmwareBuildPrerelease(Object build) {
    return '韌體構建 $build · 預發布版';
  }

  @override
  String firmwareBuild(Object build) {
    return '韌體構建 $build';
  }

  @override
  String build2(Object installed, Object expectedBuild) {
    return '構建 $installed → $expectedBuild';
  }

  @override
  String get warningsNoneReported => '警告：無';

  @override
  String warnings(Object warnings) {
    return '警告：$warnings';
  }

  @override
  String previewValidUntil(Object expiresAt) {
    return '預覽有效期至 $expiresAt。';
  }

  @override
  String get iUnderstandTheseWarningsAndWantTo => '我瞭解這些警告，並希望安裝此版本。';

  @override
  String get restartTheMachineAfterTheTransferFinishes => '傳輸完成後請重新啟動咖啡機。';

  @override
  String get couldNotStartTheInstall => '無法開始安裝。';

  @override
  String get nothingWasWrittenToTheMachine => '未向咖啡機寫入任何內容。';

  @override
  String get theTransferDidNotStart => '傳輸未開始。';

  @override
  String get firmwareStagedRestartTheMachineToFinish => '韌體已就緒。請重新啟動咖啡機以完成更新。';

  @override
  String stagedBuild(Object expectedBuild) {
    return '就緒的構建：$expectedBuild';
  }

  @override
  String get afterRestartingReconnectToCheckTheRunning =>
      '重新啟動後，請重新連線以檢查正在執行的構建。';

  @override
  String get theInstallOutcomeIsUnknown => '安裝結果未知。';

  @override
  String get firmwareMayHaveBeenErasedOrOnly => '韌體可能已被擦除或只寫入了一部分。檢查咖啡機之前請勿重試。';

  @override
  String get managedFirmwareInstallInProgress => '正在安裝韌體';

  @override
  String get decaidCouldNotVerifyAllCompatibilityRequirements =>
      'Decaid 無法驗證此更新的所有相容性要求。如果不確定，請先聯絡 Decent 支援團隊。';

  @override
  String get thisReleaseIsTheBuildTheMachine => '此版本就是咖啡機當前執行的構建。';

  @override
  String get thisReleaseIsOlderThanTheBuild => '此版本比咖啡機當前執行的構建更舊。';

  @override
  String get decaidCouldNotReadTheInstalledBuild => 'Decaid 無法讀取已安裝的構建。';

  @override
  String get decaidCouldNotReadTheInstalledSource => 'Decaid 無法讀取已安裝的原始碼版本。';

  @override
  String get decaidCouldNotReadTheMachineSerial => 'Decaid 無法讀取咖啡機序列號。';

  @override
  String get decaidCouldNotVerifyCompatibility => 'Decaid 無法驗證相容性。';

  @override
  String get waitingForTheUploadToStart => '正在等待上傳開始…';

  @override
  String get estimating => '正在估算…';

  @override
  String sRemaining(Object remaining) {
    return '剩餘 $remaining 秒';
  }

  @override
  String mSRemaining(Object inMinutes, Object remaining) {
    return '剩餘 $inMinutes 分 $remaining 秒';
  }

  @override
  String get uploadSentWaitingForTheMachineTo => '上傳已傳送。正在等待咖啡機驗證。';

  @override
  String get thisScreenIsNotConnectedToThe => '此畫面未連線到開啟時對應的咖啡機。';

  @override
  String get theMachineHasNoActiveConnectionTo => '咖啡機沒有可用於安裝的有效連線。';

  @override
  String get theMachineDidNotAnswerItsOwn => '咖啡機未回應身份讀取。';

  @override
  String get theConnectionChangedDuringTheMachineIdentity => '檢查咖啡機身份時連線發生了變化。';

  @override
  String get theMachineDidNotReportItsSerial => '咖啡機未報告其序列號。';

  @override
  String get theMachineDidNotReportThatIt => '咖啡機未報告自己是 Bengle。';

  @override
  String thisConnectionReportedSerialWhenItConnected(
    Object cachedSerial,
    Object serial,
  ) {
    return '此連線建立時報告的序列號為 $cachedSerial，但現在為 $serial。未寫入任何內容。';
  }

  @override
  String get theConnectionWasReplacedSinceThisScreen => '開啟此畫面後連線已被替換。未寫入任何內容。';

  @override
  String thisScreenWasOpenedForSerialBut(
    Object boundSerial,
    Object boundModel,
    Object serial,
    Object model,
  ) {
    return '此畫面是為序列號 $boundSerial ($boundModel) 開啟的，但咖啡機報告的序列號為 $serial ($model)。未寫入任何內容。';
  }

  @override
  String get theMachineDidNotReportWhichFirmware =>
      '咖啡機未報告正在執行的韌體構建，因此無法確定此次操作會帶來的變更。未寫入任何內容。';

  @override
  String get theMachineDidNotReportWhatIt => '咖啡機未報告當前狀態，因此無法確定其處於待機。未寫入任何內容。';

  @override
  String theMachineReportsSoItIsNot(Object state) {
    return '咖啡機報告狀態為 $state，並非待機。請等它穩定後重試；未寫入任何內容。';
  }

  @override
  String get whatThisAppRecordedForThisMachine => '無法讀取此應用程式為該咖啡機儲存的記錄。';

  @override
  String anEarlierInstallOnSerialIsRecorded(Object serial, Object wireName) {
    return '序列號 $serial 之前的安裝記錄為 $wireName。請重新啟動咖啡機並再次開啟此視窗，然後再開始新的安裝。';
  }

  @override
  String get debugDevices => '除錯裝置';

  @override
  String get scanning => '正在掃描…';

  @override
  String get scan => '掃描';

  @override
  String get noDevicesDiscovered => '未發現裝置';

  @override
  String get tapScanToSearchForNearbyDevices => '點選“掃描”以搜尋附近的裝置';

  @override
  String get machines => '咖啡機';

  @override
  String get scales => '秤';

  @override
  String get sensors => '感測器';

  @override
  String get connect => '連接';

  @override
  String get scaleDebug => '秤除錯';

  @override
  String get disconnect => '斷開';

  @override
  String get unableToConnectToScale => '無法連線到秤';

  @override
  String battery(Object batteryLevel) {
    return '電池：$batteryLevel%';
  }

  @override
  String msAgo(Object inMilliseconds) {
    return '$inMilliseconds 毫秒前';
  }

  @override
  String get tare => '歸零';

  @override
  String get wake => '喚醒';

  @override
  String get sleep => '休眠';

  @override
  String get timer => '計時器';

  @override
  String get start => '開始';

  @override
  String get stop => '停止';

  @override
  String get reset => '重設';

  @override
  String get refreshCalibration => '重新整理校準';

  @override
  String get factoryLabel => '原廠';

  @override
  String get reported => '報告值';

  @override
  String get measured => '實測值';

  @override
  String writeCalibration(Object toLowerCase) {
    return '寫入$toLowerCase校準';
  }

  @override
  String get calibrationReadFailed => '讀取校準失敗';

  @override
  String get enterValidReportedAndMeasuredValues => '請輸入有效的報告值和實測值';

  @override
  String get calibrationWriteFailed => '寫入校準失敗';

  @override
  String calibrationUpdated(Object target) {
    return '$target校準已更新';
  }

  @override
  String get calibrationRefreshFailed => '重新整理校準失敗';

  @override
  String unavailable(Object source) {
    return '$source：不可用';
  }

  @override
  String reportedMeasured(
    Object source,
    Object de1ReportedValue,
    Object measuredValue,
  ) {
    return '$source：報告值 $de1ReportedValue，實測值 $measuredValue';
  }

  @override
  String get temperature => '溫度';

  @override
  String get machine => '咖啡機';

  @override
  String get scale => '重量計';

  @override
  String get decentMachine => 'Decent 咖啡機';

  @override
  String get decentScale => 'Decent 秤';

  @override
  String get scanningIsTakingLongerThanUsualCheck => '掃描時間比平時長。請確認裝置已開機並在範圍內。';

  @override
  String get scanningForYourDecentMachineAndScale => '正在掃描您的 Decent 咖啡機和秤...';

  @override
  String foundDevicesStillScanning(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已找到 $count 臺裝置，仍在掃描...',
    );
    return '$_temp0';
  }

  @override
  String get scanningForDevices => '正在掃描裝置';

  @override
  String devicesFoundButNotYourPreferredOne(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '找到 $count 臺裝置，但沒有您的首選裝置。',
    );
    return '$_temp0';
  }

  @override
  String get stillScanning => '仍在掃描...';

  @override
  String get viewFoundDevices => '檢視已找到的裝置';

  @override
  String get thisIsTakingAWhile => '需要一些時間...';

  @override
  String get connectingToYourMachine => '正在連線您的咖啡機...';

  @override
  String get connectingToYourScale => '正在連線您的秤...';

  @override
  String get connectingToDevice => '正在連線裝置';

  @override
  String get yourPreferredMachineWasntFoundButWe => '未找到您的首選咖啡機，但發現了以下裝置：';

  @override
  String get yourPreferredScaleWasntFoundButWe => '未找到您的首選秤，但發現了以下裝置：';

  @override
  String get rescan => '重新掃描';

  @override
  String get selectAMachine => '選擇咖啡機';

  @override
  String get connecting3 => '正在連線...';

  @override
  String get connectionError => '連線錯誤';

  @override
  String get anUnknownErrorOccurred => '發生未知錯誤。';

  @override
  String get bluetoothUnavailable => '藍牙不可用';

  @override
  String get bluetoothIsUnavailableUsbDevicesRemainAvailable =>
      '藍牙不可用。USB 裝置仍可使用。';

  @override
  String get bluetoothUnavailable2 => '藍牙不可用';

  @override
  String get tryAgain2 => '重試';

  @override
  String viewFoundDevices2(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '檢視找到的 $count 臺裝置',
    );
    return '$_temp0';
  }

  @override
  String get reStartScan => '重新開始掃描';

  @override
  String get noLogsFound => '未找到日誌';

  @override
  String get logFileDoesNotExistYet => '日誌檔案尚不存在。';

  @override
  String get chooseWhereToSaveLogs => '選擇日誌儲存位置';

  @override
  String get logsExported => '日誌已匯出';

  @override
  String logsHaveBeenSuccessfullyExportedTo(Object outputFile) {
    return '日誌已成功匯出到：\n$outputFile';
  }

  @override
  String get exportFailed => '匯出失敗';

  @override
  String failedToExportLogs(Object error) {
    return '匯出日誌失敗：$error';
  }

  @override
  String get theSkinDidNotFinishLoadingWithin => '皮膚未能在 30 秒內載入完成。';

  @override
  String get theEmbeddedBrowserDidNotStartWithin => '內嵌瀏覽器未能在 30 秒內啟動。';

  @override
  String get webviewError => 'WebView 錯誤';

  @override
  String get openInBrowser => '在瀏覽器中開啟';

  @override
  String get goToDashboard => '前往主面板';

  @override
  String get dashboardContainsAppSettingsAndSkinSelection =>
      '主面板包含應用程式設定和皮膚選擇。';

  @override
  String get swipeInwardFromEitherScreenEdgeTo =>
      '從螢幕左側或右側邊緣向內滑動即可開啟。如果使用按鍵導航，請先顯示導航欄，再點選返回鍵。';

  @override
  String get swipeRightFromTheLeftScreenEdge => '從螢幕左側邊緣向右滑動即可開啟。';

  @override
  String get pressDOrUseViewBackTo => '按 ⌘D 或使用“顯示 → 返回主面板”即可開啟。';

  @override
  String get openTheWindowsSystemMenuFromThe =>
      '點選視窗圖示或右鍵點選標題欄開啟 Windows 系統選單，然後選擇“返回主面板”。';

  @override
  String get useSystemBackNavigationToOpenIt => '使用系統返回操作即可開啟。';

  @override
  String get aSkinSwitchIsAlreadyInProgress => '正在切換皮膚';

  @override
  String skinNotInstalled(Object skinId) {
    return '皮膚未安裝：$skinId';
  }

  @override
  String couldNotSwitchToKeptThePrevious(Object skinId) {
    return '無法切換到 $skinId，已保留之前的皮膚';
  }

  @override
  String couldNotSwitchToAndCouldNot(Object skinId) {
    return '無法切換到 $skinId，也無法恢復之前的皮膚';
  }

  @override
  String switchedToForNowSavingItAs(Object skinId) {
    return '已暫時切換到 $skinId，但未能將其儲存為預設皮膚';
  }

  @override
  String get cameraAccess => '相機訪問';

  @override
  String allowToReceiveImagesFromYourCamera(Object skinName) {
    return '允許“$skinName”接收您相機的影象嗎？';
  }

  @override
  String get deny => '拒絕';

  @override
  String get allow => '允許';

  @override
  String get cameraPermissionCouldNotBeSaved => '無法儲存相機權限。';

  @override
  String get liveCameraAccess => '實時相機訪問';

  @override
  String get ask => '詢問';

  @override
  String get cameraPermissionCouldNotBeLoaded => '無法載入相機權限。';

  @override
  String failedToRecoverSkinServer(Object error) {
    return '恢復皮膚伺服器失敗：$error';
  }

  @override
  String failedToReloadSkin(Object error) {
    return '重新載入皮膚失敗：$error';
  }

  @override
  String get dontShowAgain => '不再顯示';

  @override
  String failedToLoadSkin(Object error) {
    return '載入皮膚失敗：$error';
  }

  @override
  String get webviewNotSupported => '不支援 WebView';

  @override
  String yourDeviceHasKnownCompatibilityIssuesWith(Object reason) {
    return '您的裝置與內嵌網頁檢視存在已知的相容性問題。\n\n$reason';
  }

  @override
  String get androidVersionTooOld => 'Android 版本過舊';

  @override
  String yourAndroidVersionDoesNotSupportThe(Object reason) {
    return '您的 Android 版本不支援所需的 WebView 功能。\n\n$reason';
  }

  @override
  String get webviewTestFailed => 'WebView 測試失敗';

  @override
  String theWebviewCompatibilityTestFailedOnYour(Object reason) {
    return '您的裝置未透過 WebView 相容性測試。\n\n$reason';
  }

  @override
  String get webviewNotAvailable => 'WebView 不可用';

  @override
  String unableToInitializeWebviewOnYourDevice(Object reason) {
    return '無法在您的裝置上初始化 WebView。\n\n$reason';
  }

  @override
  String get webview2RuntimeMissing => '缺少 WebView2 Runtime';

  @override
  String get microsoftEdgeWebview2RuntimeIsRequiredTo =>
      '在 Windows 上顯示皮膚需要 Microsoft Edge WebView2 Runtime。請安裝後重新啟動應用程式。';

  @override
  String get compatibilityIssue => '相容性問題';

  @override
  String get youCanUseAnExternalBrowserInstead => '您可以改用外部瀏覽器：';

  @override
  String get dashboard => '主面板';

  @override
  String get showAddress => '顯示地址';

  @override
  String get installWebview2 => '安裝 WebView2';

  @override
  String get retryCompatibilityCheck => '重新檢查相容性';

  @override
  String get ignoreAndLoadAnyway => '忽略並繼續載入';

  @override
  String unableToOpenBrowserPleaseOpenManually(Object url) {
    return '無法開啟瀏覽器。請手動開啟 $url。';
  }

  @override
  String errorOpeningBrowser(Object error) {
    return '開啟瀏覽器時出錯：$error';
  }

  @override
  String get checkingDeviceCompatibility => '正在檢查裝置相容性...';

  @override
  String get reloadingSkin => '正在重新載入皮膚...';

  @override
  String get webInterface => '網頁介面';

  @override
  String get skinActions => '皮膚操作';

  @override
  String get checkingForSkinUpdates => '正在檢查皮膚更新';

  @override
  String get installSkin => '安裝皮膚';

  @override
  String get goToSkin => '前往皮膚';

  @override
  String get activeSkin => '啟動皮膚';

  @override
  String get chooseAndManageYourSkins => '選擇和管理您的皮膚';

  @override
  String get skinServerRunning => '皮膚伺服器正在執行';

  @override
  String get skinServerStopped => '皮膚伺服器已停止';

  @override
  String get openInBrowser2 => '在瀏覽器中開啟';

  @override
  String get stopServer => '停止伺服器';

  @override
  String get startServer => '啟動伺服器';

  @override
  String remove(Object skin) {
    return '移除 $skin';
  }

  @override
  String get liveEditFromFolder => '從資料夾實時編輯...';

  @override
  String get saveTheSelectedSkin => '儲存所選皮膚';

  @override
  String get removeSkin => '要移除皮膚嗎？';

  @override
  String removeThisCannotBeUndone(Object skin) {
    return '要移除“$skin”嗎？此操作無法撤銷。';
  }

  @override
  String get remove2 => '移除';

  @override
  String get skinRemovedButTheSkinServerCould => '皮膚已移除，但皮膚伺服器無法重新啟動';

  @override
  String failedToRemoveSkin(Object error) {
    return '移除皮膚失敗：$error';
  }

  @override
  String get fullStorageAccessGranted => '已授予完整儲存訪問權限';

  @override
  String get grantFullStorageAccessToLiveEdit =>
      '授予完整儲存訪問權限，即可直接從外部資料夾實時編輯皮膚，無需複製。';

  @override
  String get grantStorageAccess => '授予儲存訪問權限';

  @override
  String get noDefaultSkinIsSaved => '未儲存預設皮膚';

  @override
  String isStillTheSavedDefault(Object savedDefault) {
    return '$savedDefault 仍是已儲存的預設皮膚';
  }

  @override
  String butSavingItAsTheDefaultSkin(Object servedMessage, Object savedState) {
    return '$servedMessage，但未能將其儲存為預設皮膚；$savedState';
  }

  @override
  String skinServerRestartedWith(Object skin) {
    return '皮膚伺服器已使用 $skin 重新啟動';
  }

  @override
  String failedToRestartSkinServer(Object error) {
    return '重新啟動皮膚伺服器失敗：$error';
  }

  @override
  String get pleaseSelectASkinFirst => '請先選擇皮膚';

  @override
  String skinServerStartedWith(Object skin) {
    return '皮膚伺服器已使用 $skin 啟動';
  }

  @override
  String failedToStartSkinServer(Object error) {
    return '啟動皮膚伺服器失敗：$error';
  }

  @override
  String get customSkinInstalled => '自訂皮膚已安裝';

  @override
  String get customSkinInstalledAndLoaded => '自訂皮膚已安裝並載入';

  @override
  String get installTheSkin => '安裝皮膚';

  @override
  String get installFromGithubRelease => '從 GitHub 發布版本安裝';

  @override
  String get installFromGithubBranch => '從 GitHub 分支安裝';

  @override
  String get repository => '儲存庫';

  @override
  String get assetNameOptional => '資源名稱（可選）';

  @override
  String get installationTarget => '安裝目標';

  @override
  String get installAsANewCopy => '安裝為新副本';

  @override
  String adopt(Object skin, Object id) {
    return '沿用 $skin ($id)';
  }

  @override
  String get install => '安裝';

  @override
  String get skinInstalledFromGithub => '已從 GitHub 安裝皮膚';

  @override
  String liveEditingFrom(Object selectedDirectory) {
    return '正在從 $selectedDirectory 實時編輯';
  }

  @override
  String get indexHtmlNotFoundInSelectedFolder => '所選資料夾中未找到 index.html';

  @override
  String get skinUpdatesCompleted => '皮膚更新已完成';

  @override
  String get checkForSkinUpdates => '檢查皮膚更新';

  @override
  String get local => '本地';

  @override
  String githubRelease2(Object group, Object group2) {
    return 'GitHub 發布版本 $group/$group2';
  }

  @override
  String githubBranch2(Object group, Object group2, Object group3) {
    return 'GitHub 分支 $group/$group2@$group3';
  }

  @override
  String url(Object redacted) {
    return '網址 $redacted';
  }

  @override
  String get bundled => '內建';

  @override
  String get userInstalled => '使用者安裝';

  @override
  String get shotPublishing => '發布萃取紀錄';

  @override
  String get noSkinCanPublishShotsWithoutAsking =>
      '任何皮膚都不能擅自發布萃取紀錄。每次發布都會請求確認。';

  @override
  String get theseSkinsCanMakeYourShotsPublic =>
      '以下皮膚無需詢問即可在 decentespresso.com 上公開您的萃取紀錄。';

  @override
  String get revoke => '撤銷';

  @override
  String get passwordSignInIsNoLongerAvailable => '此帳戶已不能使用密碼登入。';

  @override
  String get signInIsTemporarilyUnavailableRestartDecaid =>
      '登入暫時不可用。請重新啟動 Decaid 後重試。';

  @override
  String get email => '電子郵件';

  @override
  String get password => '密碼';

  @override
  String get login => '登入';

  @override
  String get signInWithDecent => '使用 Decent 登入';

  @override
  String get decaidCouldNotSecurelySaveYourSign =>
      'Decaid 無法安全儲存您的登入資訊。請檢查應用程式安裝。';

  @override
  String get signedInSomePreviousAccountCredentialsCould =>
      '已登入。部分舊帳戶憑據暫時無法刪除，Decaid 將在下次啟動時重試。';

  @override
  String get noWebBrowserIsAvailableInstallOr => '沒有可用的網頁瀏覽器。請安裝或開啟瀏覽器後重試。';

  @override
  String get port8721IsUsedByAnotherApp => '埠 8721 正被其他應用程式佔用。請關閉該應用程式後重試。';

  @override
  String get signInTimedOutTryAgain => '登入超時。請重試。';

  @override
  String get signInMayNotHaveCompletedCheck => '登入可能未完成。請先檢查您的帳戶再重試。';

  @override
  String get signInWasCancelledTryAgain => '登入已取消。請重試。';

  @override
  String get signInCouldNotBeCompletedTry => '無法完成登入。請重試。';

  @override
  String get anotherDecentAccountIsLinkedUnlinkIt =>
      '已關聯另一個 Decent 帳戶。請先取消關聯再重新登入。';

  @override
  String get yourLinkedAccountCouldNotBeVerified =>
      '無法驗證您關聯的帳戶，因此未作任何更改。請重試或取消關聯帳戶。';

  @override
  String get loginFailedCheckYourEmailAndPassword => '登入失敗。請檢查您的電子郵件和密碼。';

  @override
  String get networkErrorCheckYourConnectionAndTry => '網路錯誤。請檢查連線後重試。';

  @override
  String get thisTokenCanInstallReplaceConfigureAnd =>
      '此權杖可以安裝、替換、配置和移除外掛與皮膚，並批准新的外掛權限。任何持有它的人都能在此裝置上執行程式碼。它透過未加密的 HTTP 傳送，因此只應在您信任的網路中使用。';

  @override
  String get pluginAndSkinManagement => '外掛和皮膚管理';

  @override
  String get readWrite => '讀取 + 寫入';

  @override
  String get newApiToken => '新建 API 權杖';

  @override
  String get name => '名字';

  @override
  String get eGMyLaptop => '例如 my-laptop';

  @override
  String get managePluginsAndSkins => '管理外掛和皮膚';

  @override
  String get insteadOfAccountProxyAccessExtensionsManage =>
      '代替帳戶代理訪問 (extensions:manage)。';

  @override
  String get allowWriteAccess => '允許寫入';

  @override
  String get permitPostPutThroughTheProxy => '允許透過代理進行 POST/PUT。';

  @override
  String get create => '建立';

  @override
  String get copyYourTokenNow => '請立即複製您的權杖';

  @override
  String get thisIsTheOnlyTimeTheToken => '權杖只會顯示這一次。請妥善儲存。';

  @override
  String get copy => '複製';

  @override
  String get done => '完成';

  @override
  String revoke2(Object label) {
    return '要撤銷“$label”嗎？';
  }

  @override
  String get clientsUsingThisTokenWillStopWorking => '使用此權杖的客戶端將無法繼續工作。';

  @override
  String get apiAccessTokens => 'API 訪問權杖';

  @override
  String get namedTokensLetScriptsAndExternalTools =>
      '命名權杖可讓指令碼和外部工具在看不到您憑據的情況下呼叫帳戶代理，或管理外掛和皮膚。';

  @override
  String get noTokensYet => '尚無權杖。';

  @override
  String get decaidCouldNotConfirmThisAccountWas =>
      'Decaid 無法確認此帳戶已從裝置中移除。關聯帳戶前請重試。';

  @override
  String get accountUnlinkedFromDecaidSignOutOf =>
      '帳戶已與 Decaid 取消關聯。請在 Decaid 開啟的瀏覽器中退出 Decent 網站，然後返回這裡。Decaid 無法確認網站是否已退出。';

  @override
  String get accountUnlinkedFromDecaidButNoBrowser =>
      '帳戶已與 Decaid 取消關聯，但沒有瀏覽器開啟 Decent 網站的退出頁面，因此網站可能仍處於登入狀態。';

  @override
  String get accountUnlinkedFromDecaidYourDecentWebsite =>
      '帳戶已與 Decaid 取消關聯。您的 Decent 網站會話未更改，可單獨退出網站。下次登入 Decaid 時需要重新驗證身份。';

  @override
  String get accountUnlinkedFromDecaid => '帳戶已與 Decaid 取消關聯。';

  @override
  String get retryUnlink => '重試取消關聯';

  @override
  String get signOutOfDecentWebsite => '退出 Decent 網站';

  @override
  String get accountNeedsSigningInAgain => '帳戶需要重新登入';

  @override
  String get unlinkAccount => '取消關聯帳戶';

  @override
  String get browserSignIn => '瀏覽器登入';

  @override
  String get moveThisAccountToBrowserSignIn =>
      '將此帳戶改為瀏覽器登入。使用同一帳戶登入會保留您已註冊的咖啡機。在此之前，現有會話仍可使用。';

  @override
  String get decentAccount2 => 'Decent 帳戶';

  @override
  String get loggedIn => '已登入';

  @override
  String get linkYourAccount => '關聯您的帳戶';

  @override
  String get linkYourDecentEspressoAccountToVerify =>
      '關聯您的 Decent Espresso 帳戶，以驗證咖啡機序列號並使用更多功能。';

  @override
  String get shareAppLogsWithDecentSupport => '與 Decent 支援團隊共享應用程式日誌';

  @override
  String get sendsAppLogsFromThePrevious24 =>
      '傳送過去 24 小時的應用程式日誌，之後每小時傳送一次，幫助我們解決問題並改進咖啡機。內容包括咖啡機的序列號、型號、電壓設定和預熱時間。7 天后自動停止共享。';

  @override
  String get supportLogs => '支援日誌';

  @override
  String get uploading => '正在上傳';

  @override
  String get uploadNow => '立即上傳';

  @override
  String get publishShot => '要發布萃取紀錄嗎？';

  @override
  String wantsToMakeAShotPublicOn(Object skinLabel) {
    return '$skinLabel 想在 decentespresso.com 上公開一條萃取紀錄。';
  }

  @override
  String get alwaysAllow => '始終允許';

  @override
  String get publish => '發布';

  @override
  String machineShot(Object serial, Object shotId) {
    return '咖啡機 $serial，萃取 $shotId';
  }

  @override
  String get anyoneWithTheLinkWillBeAble => '任何擁有連結的人都能檢視此萃取紀錄。';

  @override
  String alwaysAllowLetsPublishFutureShotsWithout(Object skinLabel) {
    return '“始終允許”可讓 $skinLabel 今後無需詢問即可發布萃取紀錄。您可以在“帳戶”頁面撤銷。';
  }

  @override
  String get decentAccountAccess => 'Decent 帳戶訪問';

  @override
  String wantsToUseYourLinkedDecentAccount(Object callerLabel) {
    return '$callerLabel 想使用您關聯的 Decent 帳戶。';
  }

  @override
  String get thisRequestMayComeFromAnotherDevice => '此請求可能來自本地網路中的其他裝置。';

  @override
  String get logLevel => '日誌等級';

  @override
  String get warning => '警告';

  @override
  String get info => '資訊';

  @override
  String get fine => '詳細';

  @override
  String get finest => '最詳細';

  @override
  String get pluginDispatchTiming => '外掛排程計時';

  @override
  String get sharesTimingStatisticsViaTheLocalApi =>
      '透過本地 API 共享計時統計，直到停用或重新啟動。';

  @override
  String get gatewayMode => '網關模式';

  @override
  String get skinCompositionDiagnostic => '皮膚合成（診斷）';

  @override
  String get hcDefault => 'HC（預設）';

  @override
  String get tlhcHcFallback => 'TLHC（HC 備用）';

  @override
  String get compositionSettingCouldNotBeSaved => '無法儲存合成設定。';

  @override
  String get experimentalFeatures => '實驗性功能';

  @override
  String get smartStepAdvance => '智慧步驟推進';

  @override
  String get whenAProfileStepHasBothA =>
      '當曲線步驟同時設有重量和韌體退出條件時，延後基於重量的推進，以免與 DE1 衝突而跳過步驟。如果步驟行為異常，請停用。';

  @override
  String get useMtuValueOf517 => '使用 517 的 MTU 值';

  @override
  String get willTryToNegotiateALargerMtu => '將嘗試為藍牙連線協商更大的 MTU 值。';

  @override
  String get firmware2 => '韌體';

  @override
  String get simulatedDevices => '模擬裝置';

  @override
  String get mockDe1GhcOn => '模擬 DE1：GHC 開啟';

  @override
  String get simulatedWebviews => '模擬 WebView';

  @override
  String get simulatedDevice => '模擬的裝置';

  @override
  String get nativeWebview => '原生 WebView';

  @override
  String get debugView => '除錯檢視';

  @override
  String get exitDecaid => '退出 Decaid';

  @override
  String get resetOnboarding => '重置初始設定';

  @override
  String get runTheSetupScreensAgainOnThe =>
      '下次冷啟動時重新執行設定畫面。您的帳戶、授權、外掛、裝置、皮膚和資料都會保留。';

  @override
  String get resetOnboarding2 => '要重置初始設定嗎？';

  @override
  String get setupScreensWillRunOnTheNext =>
      '設定畫面將在下次冷啟動 Decaid 時執行。您的帳戶、授權選擇、外掛、裝置、皮膚、曲線和資料都會保留，本次會話會持續執行到您關閉應用程式為止。';

  @override
  String get couldNotSaveTheOnboardingResetTry => '無法儲存初始設定的重置。請重試。';

  @override
  String get setupScreensWillRunOnTheNext2 => '設定畫面將在下次冷啟動時執行。';

  @override
  String get resizeTheWindowAndSpoofViewportTouch =>
      '調整視窗大小並模擬視口/觸控 API，以預覽皮膚在 Decent 平板電腦上的效果。';

  @override
  String get useThisMachinesRealWebviewNoSpoofing => '使用此電腦的真實 WebView，不進行模擬。';

  @override
  String get full => '完全';

  @override
  String get tracking => '追蹤';

  @override
  String get controlHowExternalSkinsInteractWithThe => '控制外部皮膚如何與咖啡機互動';

  @override
  String get learnMore => '瞭解更多';

  @override
  String get externalSkinsControlTheMachineThisApp =>
      '由外部皮膚控制咖啡機。此應用程式會追蹤重量，並在達到目標時停止萃取。（大多數皮膚使用此模式。）';

  @override
  String get externalSkinsFullyControlTheMachineIncluding =>
      '外部皮膚完全控制咖啡機，包括停止萃取。此應用程式僅顯示狀態。';

  @override
  String get thisAppControlsTheMachineDirectlyExternal =>
      '由此應用程式直接控制咖啡機，外部皮膚無法控制。（舊版模式。）';

  @override
  String get dataManagement => '資料管理';

  @override
  String get exportBackup => '匯出與備份';

  @override
  String get createBackupsOfYourDataOrExport => '建立資料備份或匯出特定專案';

  @override
  String get exportFullBackup => '匯出完整備份';

  @override
  String get exportShots => '匯出萃取紀錄';

  @override
  String get importRestore => '匯入與恢復';

  @override
  String get restoreDataFromAPreviousBackup => '從以前的備份恢復資料';

  @override
  String get importFullBackup => '匯入完整備份';

  @override
  String get importShotsJson => '匯入萃取紀錄 (JSON)';

  @override
  String get useImportShotsJsonForLegacyShot =>
      '“匯入萃取紀錄 (JSON)”用於舊版萃取匯出檔案，即單個 JSON 檔案或萃取紀錄陣列。';

  @override
  String get privacyFeedback => '隱私與反饋';

  @override
  String get controlDataSharingAndSendFeedback => '控制資料共享併傳送反饋';

  @override
  String get anonymousCrashReporting => '匿名崩潰報告';

  @override
  String get shareAnonymizedCrashReportsAndDiagnosticsTo =>
      '共享匿名崩潰報告和診斷資訊，幫助解決連線問題';

  @override
  String get preparingFullBackup => '正在準備完整備份...';

  @override
  String get backupShared => '備份已分享';

  @override
  String get fullBackupExportedSuccessfully => '完整備份匯出成功';

  @override
  String failedToExportFullBackup(Object value) {
    return '匯出完整備份失敗：$value';
  }

  @override
  String get saveTheBackupToThisDeviceOr => '將備份儲存到此裝置，或分享到其他應用程式';

  @override
  String get share => '分享…';

  @override
  String get saveToDevice => '儲存到裝置';

  @override
  String get chooseWhereToSaveBackup => '選擇備份儲存位置';

  @override
  String get preparingLogs => '正在準備日誌...';

  @override
  String get noLogFilesFound => '未找到日誌檔案';

  @override
  String get logsExportedSuccessfully => '日誌匯出成功';

  @override
  String get preparingShotsExport => '正在準備匯出萃取紀錄...';

  @override
  String failedToExportShots(Object error) {
    return '匯出萃取紀錄失敗：$error';
  }

  @override
  String get chooseWhereToSaveShots => '選擇萃取紀錄儲存位置';

  @override
  String get shotsExportedSuccessfully => '萃取紀錄匯出成功';

  @override
  String get importBackup => '匯入備份';

  @override
  String get chooseHowToHandleDataThatAlready => '選擇如何處理已存在的資料';

  @override
  String get skipExisting => '跳過現有資料';

  @override
  String get overwriteExisting => '覆蓋現有資料';

  @override
  String get importingBackup => '正在匯入備份...';

  @override
  String failedToImportBackup(Object error) {
    return '匯入備份失敗：$error';
  }

  @override
  String get selectShotsJsonFile => '選擇萃取紀錄 JSON 檔案';

  @override
  String get failedToAccessFile => '無法訪問檔案';

  @override
  String get importingShots => '正在匯入萃取紀錄...';

  @override
  String successfullyImportedShots(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '已成功匯入 $count 條萃取紀錄',
    );
    return '$_temp0';
  }

  @override
  String importFailed(Object error) {
    return '匯入失敗：$error';
  }

  @override
  String get copyingFiles2 => '正在複製檔案...';

  @override
  String get selectTheDe1appFolder => '選擇 De1App 資料夾';

  @override
  String scanFailed(Object error) {
    return '掃描失敗：$error';
  }

  @override
  String get noDe1appDataFoundInThisFolder => '此資料夾中未找到 De1App 資料';

  @override
  String get importing => '正在匯入...';

  @override
  String get pleaseWait => '請稍候...';

  @override
  String importedSkipped(Object key, Object imported, Object skipped) {
    return '$key：已匯入 $imported，已跳過 $skipped';
  }

  @override
  String error2(Object error) {
    return '  錯誤：$error';
  }

  @override
  String warning2(Object warning) {
    return '  警告：$warning';
  }

  @override
  String get gotIt => '知道了';

  @override
  String get useGatewayModeWhenYouDriveThe =>
      '當您使用外部皮膚（網頁面板、瀏覽器或另一臺平板電腦）操作咖啡機時，請使用閘道模式。';

  @override
  String get mon => '週一';

  @override
  String get tue => '週二';

  @override
  String get wed => '週三';

  @override
  String get thu => '週四';

  @override
  String get fri => '週五';

  @override
  String get sat => '週六';

  @override
  String get sun => '週日';

  @override
  String get enterANumberOfMinutes => '請輸入分鐘數';

  @override
  String get autoSleepWake => '自動休眠與喚醒';

  @override
  String get letTheMachineSleepWhenIdleAnd => '讓咖啡機在閒置時休眠，並按計劃喚醒。';

  @override
  String get putTheMachineToSleepAfterA =>
      '閒置一段時間後讓咖啡機休眠（0 = 停用）。每次使用咖啡機都會重新計時。';

  @override
  String get setLabel => '設定';

  @override
  String get wakeSchedule => '喚醒計劃';

  @override
  String get scheduleTimesForTheMachineToAutomatically =>
      '設定咖啡機自動喚醒的時間，讓咖啡機在您開始一天時準備就緒。';

  @override
  String keepingAwakeUntil(Object context) {
    return '保持喚醒至 $context';
  }

  @override
  String get addSchedule => '新增日程';

  @override
  String get everyDay => '每天';

  @override
  String get keepAwakeFor => '保持喚醒時長';

  @override
  String get maximumIs720Minutes12Hours => '最長 720 分鐘（12 小時）';

  @override
  String get howLongToKeepTheMachineOn =>
      '喚醒後咖啡機保持開啟的時長，即使沒有人使用。超過此時間後，由常規休眠時間決定何時休眠。';

  @override
  String get tapToSelectSpecificDays => '點選以選擇特定日期';

  @override
  String get displayOff => '顯示關閉';

  @override
  String get manualControlOnlyNoAutomaticPowerManagement => '僅手動控制，不自動管理電源';

  @override
  String get turnOffScaleDisplayWhenMachineSleeps => '咖啡機休眠時關閉秤的顯示屏';

  @override
  String get disconnectScaleCompletelyWhenMachineSleeps => '咖啡機休眠時完全斷開秤的連線';

  @override
  String get theSelectedFileDoesNotAppearTo =>
      '所選檔案似乎不是正常的 Decaid 備份。如果是 De1App 資料，請解壓歸檔，使用“從 De1App 匯入”並選擇 de1plus 資料夾。';

  @override
  String theServerReturnedStatus(Object statusCode) {
    return '伺服器返回狀態 $statusCode。';
  }

  @override
  String get importPartiallyComplete => '匯入部分完成';

  @override
  String get importCompletedWithErrors => '匯入完成，但有錯誤';

  @override
  String get updateAvailable => '有可用更新';

  @override
  String version2(Object version) {
    return '版本 $version';
  }

  @override
  String currentVersion(Object currentVersion) {
    return '當前版本：$currentVersion';
  }

  @override
  String get preRelease => '預發布版';

  @override
  String get whatsNew => '更新內容';

  @override
  String get thisUpdateIsNoLongerAvailable => '此更新已不再可用。';

  @override
  String get installationIsNotAuthorizedAllowDecaidTo =>
      '未獲安裝授權。請允許 Decaid 安裝應用程式，然後重試。';

  @override
  String get downloadingUpdate => '正在下載更新…';

  @override
  String downloadingUpdate2(Object progress) {
    return '正在下載更新… $progress%';
  }

  @override
  String get installingUpdate => '正在安裝更新...';

  @override
  String get updateInstallationStartedFollowTheOnScreen => '已開始安裝更新。請按照螢幕提示操作。';

  @override
  String get download => '下載';

  @override
  String get downloadTheAppUpdate => '下載應用程式更新';

  @override
  String get updateInstallationStartedPleaseFollowTheOn => '已開始安裝更新。請按照螢幕提示操作。';

  @override
  String get installTheAppUpdate => '安裝應用程式更新';

  @override
  String update(Object version) {
    return '更新到 $version';
  }

  @override
  String get installingUpdate2 => '正在安裝更新…';

  @override
  String get copyright20252026DecentEspresso =>
      '版權所有 © 2025-2026 Decent Espresso';

  @override
  String get checkForAppUpdates => '檢查應用程式更新';

  @override
  String get downloadTheSkins => '下載皮膚';

  @override
  String get chargingMode => '充電模式';

  @override
  String get smartChargingManagesTheBatteryLevelTo =>
      '智慧充電會管理電量以延長電池壽命。它不會一直充到 100%，而是將電量保持在目標範圍內。';

  @override
  String get maximizeBatteryLifespan4555 => '最大限度延長電池壽命 (45–55%)';

  @override
  String get balanced4080 => '均衡 (40–80%)';

  @override
  String get alwaysReady8095 => '隨時可用 (80–95%)';

  @override
  String get overnightCharging => '夜間充電';

  @override
  String get topUpBeforeBedtimeThenPauseCharging => '睡前充好電，夜間暫停充電以減少電池損耗。';

  @override
  String get bedtime => '就寢時間';

  @override
  String get wakeUpTime => '起床時間';

  @override
  String get n2HoursBeforeSleepHoverAt80 =>
      '就寢前 2 小時：保持在 80%。就寢前 30 分鐘：充到 95%。就寢到早晨：不充電。';

  @override
  String get lowBatteryProtection => '低電量保護';

  @override
  String get ifTheBatteryDropsTo15Or => '如果電量降至 15% 或更低，無論上述設定如何，都會自動開始充電。';

  @override
  String theNoChargeWindowIsHoursThe(Object hours) {
    return '不充電時段為 $hours 小時。在此期間平板電腦的電量可能會大幅下降。';
  }

  @override
  String get theTabletWillChargeNormallyWheneverConnected =>
      '平板電腦接通電源時會正常充電，不進行電池管理。';

  @override
  String get bestForBatteryLifespanKeepsTheBattery =>
      '最有利於電池壽命。將電量保持在 45% 到 55% 之間，減少深度迴圈造成的損耗。';

  @override
  String get aGoodBalanceBetweenBatteryHealthAnd =>
      '在電池健康和可用性之間取得良好平衡。充到 80% 後停止，直到降至 40%。';

  @override
  String get keepsTheBatteryToppedUpBetween80 =>
      '將電量保持在 80% 到 95% 之間。適合需要隨時拔下電源使用平板電腦的情況。';

  @override
  String get enterAGithubPersonalAccessTokenBefore => '儲存前請輸入 GitHub 個人訪問權杖。';

  @override
  String get pastedTokenNotSaved => '已貼上的權杖（未儲存）';

  @override
  String get savedToken => '已儲存的權杖';

  @override
  String get couldNotTestTokenTryAgain => '無法測試權杖。請重試。';

  @override
  String get checkingSecureStorage => '正在檢查安全儲存…';

  @override
  String get storedTokenCannotBeRead => '無法讀取已儲存的權杖';

  @override
  String get unknownStorageUnavailable => '未知（儲存不可用）';

  @override
  String get configured => '已配置';

  @override
  String get notConfigured => '未配置';

  @override
  String get githubPersonalAccessToken => 'GitHub 個人訪問權杖';

  @override
  String get optionalStoredSecurelyOnThisDeviceAnd =>
      '可選。安全儲存在此裝置上，用於 Decaid 的所有 GitHub API 請求。反饋問題和附件 Gist 會歸於權杖所有者名下。';

  @override
  String status(Object status) {
    return '狀態：$status';
  }

  @override
  String get personalAccessToken => '個人訪問權杖';

  @override
  String get pasteATokenItWillNotBe => '貼上權杖；之後不會再次顯示';

  @override
  String get replace => '替換';

  @override
  String get save => '儲存';

  @override
  String get testingToken => '正在測試權杖...';

  @override
  String get testToken => '測試權杖';

  @override
  String get forDecaidFeedbackCreateAPersonalAccess =>
      '如需傳送 Decaid 反饋，請建立個人訪問權杖 (classic)：public_repo 用於公開問題，僅在需要附加日誌/截圖時再加上 gist。範圍更廣的 repo 也可以使用，但會授予私有儲存庫訪問權限，Decaid 並不需要。如果您不是成員，GitHub 會限制 fine-grained 權杖對公開組織儲存庫的寫入。此類權杖可以驗證身份和讀取後設資料，但通常不適合外部貢獻者建立 Decaid 問題。檢查公開的應用程式、皮膚和外掛更新時，權杖是可選的。反饋會以您的 GitHub 帳戶發布。請設定有效期並妥善保管權杖。';

  @override
  String get createClassicToken => '建立 classic 權杖';

  @override
  String get tokenDocumentation => '權杖文件';

  @override
  String versionIsAvailable(Object version) {
    return '版本 $version 可用';
  }

  @override
  String get couldNotCheckForUpdates => '無法檢查更新';

  @override
  String get pluginActions => '外掛操作';

  @override
  String get checkingForPluginUpdates => '正在檢查外掛更新';

  @override
  String get installPlugin => '安裝外掛';

  @override
  String get refreshPlugins => '重新整理外掛';

  @override
  String get pluginsUnavailable => '外掛不可用';

  @override
  String get noPluginsInstalled => '未安裝外掛';

  @override
  String byV(Object author, Object version) {
    return '作者：$author • v$version';
  }

  @override
  String get unload => '解除安裝';

  @override
  String get load => '載入';

  @override
  String get reload => '重新載入';

  @override
  String get permissions2 => '權限：';

  @override
  String get pluginWillAutoLoadOnStartup => '外掛將在啟動時自動載入';

  @override
  String get pluginWillNotAutoLoadOnStartup => '外掛不會在啟動時自動載入';

  @override
  String failedToSetAutoLoad(Object error) {
    return '設定自動載入失敗：$error';
  }

  @override
  String get autoLoadOnStartup => '啟動時自動載入';

  @override
  String mayNowControlTheMachine(Object plugin) {
    return '$plugin 現在可以控制咖啡機';
  }

  @override
  String canNoLongerControlTheMachine(Object plugin) {
    return '$plugin 不再能控制咖啡機';
  }

  @override
  String failedToChangeMachineControl(Object error) {
    return '更改咖啡機控制權限失敗：$error';
  }

  @override
  String get allowMachineControlStartStopShotsChange =>
      '允許控制咖啡機（開始/停止萃取、更改咖啡機設定和校準）';

  @override
  String get pluginLoadedSuccessfully => '外掛載入成功';

  @override
  String get pluginUnloaded => '外掛已解除安裝';

  @override
  String get pluginReloaded => '外掛已重新載入';

  @override
  String failedToPlugin(Object action, Object error) {
    return '外掛$action失敗：$error';
  }

  @override
  String githubRelease3(Object repo, Object releaseTag) {
    return 'GitHub 發布版本 $repo @ $releaseTag';
  }

  @override
  String githubBranch3(Object repo, Object branch, Object commit) {
    return 'GitHub 分支 $repo@$branch ($commit)';
  }

  @override
  String get localZipSnapshot => '本地 ZIP 快照';

  @override
  String get localFolderSnapshot => '本地資料夾快照';

  @override
  String get localSourceWrite => '本地源寫入';

  @override
  String checked(Object checked) {
    return ' • 檢查於 $checked';
  }

  @override
  String lastUpdateFailed(Object lastError) {
    return '上次更新失敗：$lastError';
  }

  @override
  String updateToIsUnavailable(Object version, Object value) {
    return '無法更新到 $version：$value';
  }

  @override
  String bundledUpdateToIsUnavailable(Object bundledVersion, Object update) {
    return '無法使用內建更新 $bundledVersion：$update';
  }

  @override
  String updateToNeedsApproval(Object version, Object pending) {
    return '更新到 $version 需要批准：$pending';
  }

  @override
  String get review => '檢視';

  @override
  String updateTo(Object plugin, Object version) {
    return '要將 $plugin 更新到 $version 嗎？';
  }

  @override
  String get thisUpdateRequestsNewPermissions => '此更新請求新的權限：';

  @override
  String currentPermissions(Object wireName) {
    return '當前權限：$wireName';
  }

  @override
  String get approveAndUpdate => '批准並更新';

  @override
  String get pluginUpdated => '外掛已更新';

  @override
  String get updateThePlugin => '更新外掛';

  @override
  String get pluginUpdateCheckDone => '外掛更新檢查完成';

  @override
  String get checkForPluginUpdates => '檢查外掛更新';

  @override
  String get pluginInstalled => '外掛已安裝';

  @override
  String get installThePlugin => '安裝外掛';

  @override
  String get pluginInstalledSuccessfully => '外掛安裝成功';

  @override
  String allowToManagePluginsAndSkins(Object candidate) {
    return '要允許 $candidate 管理外掛和皮膚嗎？';
  }

  @override
  String get allowAndInstall => '允許並安裝';

  @override
  String removedSettings(Object removed) {
    return '已移除的設定：$removed';
  }

  @override
  String replaceWith(Object installed, Object version, Object version2) {
    return '要將 $installed $version 替換為 $version2 嗎？';
  }

  @override
  String get thisVersionComesFromADifferentSource => '此版本的來源與已安裝的版本不同。';

  @override
  String get itRequestsNewPermissions => '它請求新的權限：';

  @override
  String get theInstalledManifestCannotBeReadRepair =>
      '無法讀取已安裝的清單。請修復清單，或清除所有設定（包括密碼）以替換此外掛。';

  @override
  String get replaceAndClearAllSettings => '替換並清除所有設定';

  @override
  String clearPasswords(Object approve) {
    return '$approve，清除密碼';
  }

  @override
  String keepPasswords(Object approve) {
    return '$approve，保留密碼';
  }

  @override
  String get removePlugin => '移除外掛';

  @override
  String areYouSureYouWantToRemove(Object pluginId) {
    return '確定要移除外掛“$pluginId”嗎？';
  }

  @override
  String get pluginRemovedSuccessfully => '外掛移除成功';

  @override
  String get removeThePlugin => '移除外掛';

  @override
  String get thisPluginHasNoConfigurableSettings => '此外掛沒有可配置的設定';

  @override
  String settings2(Object manifest) {
    return '$manifest 設定';
  }

  @override
  String get valueSaved => '值已儲存';

  @override
  String get enterSecureValue => '輸入安全值...';

  @override
  String get clearSavedValue => '清除已儲存的值';

  @override
  String get enabled => '啟用';

  @override
  String get enterANumber => '輸入數字...';

  @override
  String get selectAValue => '選擇一個值...';

  @override
  String get enterValue => '輸入值...';

  @override
  String defaultLabel(Object defaultValue) {
    return '預設：$defaultValue';
  }

  @override
  String get settingsSaved => '設定已儲存';

  @override
  String failedToSaveSettings(Object error) {
    return '儲存設定失敗：$error';
  }

  @override
  String get checkingAccountStatus => '正在檢查帳戶狀態';

  @override
  String get accountStatusUnavailable => '帳戶狀態不可用';

  @override
  String get notLoggedIn => '未登入';

  @override
  String get accountSettings => '帳戶設定';

  @override
  String get thePluginHoldsStoredPasswordsOrTokens =>
      '此外掛儲存有密碼或權杖。您可以為新版本保留它們，或清除後重新設定外掛。';

  @override
  String get manageExtensionsLetsThisPluginInstallReplace =>
      'manage.extensions 可讓此外掛在此裝置上安裝、替換、配置和移除外掛與皮膚（包括按遠端伺服器的指令操作），並批准任何外掛（包括其自身）的新權限。請僅對您完全信任的外掛授予此權限。';

  @override
  String get enterUpTo32HostNamesSuch => '最多輸入 32 個主機名，例如 decent.lan。';

  @override
  String get allowedHostNamesSaved => '允許的主機名已儲存。';

  @override
  String get couldNotSaveTheHostNames => '無法儲存主機名。';

  @override
  String get couldNotSaveTheSecuritySettingTry => '無法儲存安全設定。請重試。';

  @override
  String get protectedModeOn => '保護模式（開啟）';

  @override
  String get compatibilityModeOff => '相容模式（關閉）';

  @override
  String get requireAuthorizationForExtensionManagement => '管理擴充套件需要授權';

  @override
  String get requireAnExtensionsManageApiTokenOr =>
      '更改擴充套件和擴充套件設定之前，需要 extensions:manage API 權杖或已批准的外掛授權。';

  @override
  String get anyoneCanManageExtensions => '任何人都可以管理擴充套件';

  @override
  String get whileProtectionIsOffAnyoneWhoCan =>
      '保護關閉時，任何能在此裝置的網路中訪問管理 API 的人，或獲准呼叫該 API 的外掛，都可以安裝、修改、批准和移除擴充套件、批准權限提升，以及更改擴充套件設定。';

  @override
  String get compatibilityModeKeepsHomeAssistantMcpClients =>
      '相容模式讓 Home Assistant、MCP 客戶端、皮膚和其他現有整合無需權杖即可繼續工作。這是為相容性作出的取捨，並非安全保證。';

  @override
  String get upgradeNotice => '升級須知';

  @override
  String get decaid093RemovesTheAlways =>
      'Decaid 0.9.3 對新安裝和現有安裝都移除了 0.9.2 中始終開啟的擴充套件管理保護。管理多臺裝置或咖啡館的使用者應開啟此設定，並設定網路限制。';

  @override
  String get whatProtectedModeCovers => '保護模式涵蓋的內容';

  @override
  String get installingUpdatingRemovingApprovingPermissionEscalationsAnd =>
      '安裝、更新、移除、批准權限提升以及更改擴充套件設定，都需要有效的 extensions:manage API 權杖或已批准的外掛授權。';

  @override
  String get theSameTokenIsRequiredForRaw =>
      '透過 API 直接訪問咖啡機、更新韌體、校準、更改高階咖啡機設定和重置咖啡機設定時，也需要同一權杖，因此保護開啟時皮膚無法使用這些畫面。';

  @override
  String get tokensAreBearerCredentialsSentOverPlain =>
      '權杖是透過埠 8080 以明文 HTTP 傳送的持有者憑據，同一網路中的任何人都可能看到；網頁伺服器的 HTTPS 支援已在 #925 中提出。其他 REST 和 WebSocket API 不受此設定保護，可選的完整 API 身份驗證在 #1135 中跟進。';

  @override
  String get allowedHostNames => '允許的主機名';

  @override
  String get theApiAndSkinsAnswerTheDevice =>
      'API 和皮膚會回應裝置 IP 地址、localhost、.local 名稱以及此裝置自己的名稱。請在此新增其他名稱，例如路由器 DNS 名稱或反向代理上游名稱。新增名稱後，裝置皮膚、API 和文件埠上使用同一主機名的瀏覽器頁面也會被信任並可呼叫 API。請只新增您能控制的名稱。';

  @override
  String get saveHostNames => '儲存主機名';

  @override
  String get apiTokens => 'API 權杖';

  @override
  String get createAndRevokeExtensionsManageTokens =>
      '建立和撤銷 extensions:manage 權杖';

  @override
  String get cafAndCommercialDeviceProvisioning => '咖啡館和商用裝置部署';

  @override
  String get securingATabletOnASharedOr => '保護共享或商用網路中的平板電腦';

  @override
  String get autoConnectMachine => '自動連線咖啡機';

  @override
  String get autoConnectScale => '自動連線秤';

  @override
  String get unableToSaveScalePreference => '無法儲存秤的偏好設定。';

  @override
  String get autoConnectGrinder => '自動連線磨豆機';

  @override
  String get otherDeviceSettings => '其他裝置設定';

  @override
  String get noAutoConnect => '不自動連線';

  @override
  String get noUsbSerialNumber => '無 USB 序列號';

  @override
  String noCurrentlyKnownConnectToDevicesFirst(Object emptyLabel) {
    return '目前沒有已知的$emptyLabel。請先連線裝置，再返回此處設定偏好。';
  }

  @override
  String batteryDeviceReported(Object batteryLevel) {
    return '電池：$batteryLevel%（裝置報告）';
  }

  @override
  String get deviceSettings => '裝置設定';

  @override
  String get unableToOpenDeviceSettings => '無法開啟裝置設定。';

  @override
  String get preferenceSavedTakesEffectOnNextApp => '偏好已儲存。下次啟動應用程式時生效。';

  @override
  String get looksUpThePublishedDe1StableFirmware =>
      '查詢已發布的 DE1 正式版韌體。不會讀取您的咖啡機，也無法安裝韌體。';

  @override
  String get checkingForPublishedFirmware2 => '正在檢查已發布的韌體';

  @override
  String get checkingForPublishedFirmware3 => '正在檢查已發布的韌體...';

  @override
  String publishedRelease(Object releaseVersion) {
    return '已發布版本 $releaseVersion';
  }

  @override
  String get thisCheckDoesNotTellYouWhat => '此檢查無法告訴您咖啡機上安裝的是哪個韌體。';

  @override
  String get noFirmwarePublishedForDe1Stable => 'DE1 正式版沒有已發布的韌體。';

  @override
  String get previouslyObservedNoFirmwarePublished => '先前結果：沒有已發布的韌體';

  @override
  String previouslyObservedRelease(Object releaseVersion) {
    return '先前結果：版本 $releaseVersion';
  }

  @override
  String checked2(Object checkedAt) {
    return '檢查於 $checkedAt';
  }

  @override
  String get thisEarlierResultIsNotCurrent => '這是較早的結果，並非最新。';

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
      '您的 DE1 執行的韌體早於 1337。舊韌體偶爾會跳過曲線的第一步，而內建曲線已不再包含相應的規避措施。請將您的 DE1 更新到韌體 1358 或更高版本。';

  @override
  String get savedNotificationsCouldNotBeLoadedStored =>
      '無法載入已儲存的通知。已儲存的資料保持原樣。';

  @override
  String get notificationsCouldNotBeSavedPleaseTry => '無法儲存通知。請重試。';

  @override
  String get couldNotOpenNotificationAction => '無法開啟通知操作';

  @override
  String get yourDecentAccountUsesPasswordSignIn =>
      '您的 Decent 帳戶使用密碼登入。請改為在 Decent 網站上用您喜歡的方式進行瀏覽器登入，這樣無需在 Decaid 中儲存密碼。在您切換之前，當前登入仍可使用。';

  @override
  String get updateSignIn => '更新登入方式';

  @override
  String updateAvailable2(Object version) {
    return '有可用更新：$version';
  }

  @override
  String get couldNotCheckForUpdatesPleaseTry => '無法檢查更新。請重試。';

  @override
  String get checking2 => '正在檢查...';

  @override
  String get closeNotificationList => '關閉通知列表';

  @override
  String get goToNotificationCenter => '前往通知中心';

  @override
  String get noNotifications => '沒有通知';

  @override
  String get awaitingConfirmation => '等待確認';

  @override
  String notificationsUnread(Object count) {
    return '通知（$count 條未讀）';
  }

  @override
  String get signInUnderDecentAccountToSend => '請先在“Decent 帳戶”中登入再傳送反饋。';

  @override
  String get sendFeedback2 => '傳送回饋';

  @override
  String get pleaseEnterADescription => '請輸入描述。';

  @override
  String get saveFeedbackReport => '儲存反饋報告';

  @override
  String reportSavedTo(Object result) {
    return '報告已儲存到：$result';
  }

  @override
  String failedToExportReport(Object error) {
    return '匯出報告失敗：$error';
  }

  @override
  String get youMustBeLoggedInToYour =>
      '您必須登入 Decent 帳戶才能提交反饋。請在“Decent 帳戶”中登入。反饋將作為公開的 GitHub 問題提交。Decent 支援團隊會收到問題連結。公開問題中只會加入支援訊息 ID（如有）。';

  @override
  String get type => '種類';

  @override
  String get selectType => '選擇型別...';

  @override
  String get description => '解說';

  @override
  String get describeYourFeedback => '描述您的反饋...';

  @override
  String get includeApplicationLogs => '附上應用程式日誌';

  @override
  String get logsWillBeUploadedAsAPrivate => '日誌將作為私密 Gist 上傳';

  @override
  String get includeSystemInformation => '附上系統資訊';

  @override
  String get appVersionPlatformAndOsVersion => '應用程式版本、平臺和作業系統版本';

  @override
  String screenshots(Object count, Object maxScreenshots) {
    return '截圖 ($count/$maxScreenshots)';
  }

  @override
  String get attach => '新增附件';

  @override
  String get exportAsHtmlInstead => '改為匯出 HTML';

  @override
  String get feedbackSubmitted => '反饋已提交！';

  @override
  String issue(Object issueNumber) {
    return '問題 #$issueNumber';
  }

  @override
  String get viewOnGithub => '在 GitHub 上檢視';

  @override
  String get submit => '提交';

  @override
  String unableToSkipStep(Object error) {
    return '無法跳過步驟：$error';
  }

  @override
  String timeS(Object shotStartTime) {
    return '時間：$shotStartTime 秒';
  }

  @override
  String gt(Object groupTemperature) {
    return '衝煮頭：$groupTemperature℃';
  }

  @override
  String wfGS(Object weightFlow) {
    return '重量流速：$weightFlow 克/秒';
  }

  @override
  String get preheat => '預熱';

  @override
  String get unknown => '未知';

  @override
  String step(Object lastFrame) {
    return '步驟 $lastFrame';
  }

  @override
  String freqMs(Object difference) {
    return '頻率：$difference 毫秒';
  }

  @override
  String profile(Object title) {
    return '曲線：$title';
  }

  @override
  String targetWeightG(Object targetYield) {
    return '目標重量：$targetYield 克';
  }

  @override
  String get stopShot => '停止萃取';

  @override
  String get skipStep => '跳過步驟';

  @override
  String step2(Object step) {
    return '步驟：$step';
  }

  @override
  String get failedToExtendSteamDuration => '延長蒸汽時間失敗';

  @override
  String st(Object steamTemperature) {
    return '蒸汽溫度：$steamTemperature℃';
  }

  @override
  String get stopSteam => '停止蒸汽';

  @override
  String remainingSeconds(Object remainingTime) {
    return '剩餘：$remainingTime 秒';
  }

  @override
  String steamFlowMlS(Object steamFlow) {
    return '蒸汽流量：$steamFlow 毫升/秒';
  }

  @override
  String failedToRetireStaleMachine(Object machine) {
    return '無法停用舊的咖啡機連線 $machine。';
  }

  @override
  String failedToRetireStaleScale(Object scale) {
    return '無法停用舊的秤連線 $scale。';
  }

  @override
  String attachedMachineFailedToConnect(Object id) {
    return '已接入的咖啡機 $id 連線失敗。';
  }

  @override
  String get makeSureTheMachineIsPoweredOn => '請確認咖啡機已開機且 USB 線已插好，然後重試。';

  @override
  String get bluetoothIsTurnedOff => '藍牙已關閉。';

  @override
  String get turnBluetoothOnToScanForBluetooth => '請開啟藍牙以掃描藍牙裝置。';

  @override
  String get bluetoothPermissionWasDenied => '藍牙權限被拒絕。';

  @override
  String get goToSettingsPrivacySecurityBluetoothAnd =>
      '請前往“設定 > 隱私與安全性 > 藍牙”，為 Decaid 開啟權限。';

  @override
  String machineDidNotRespondWithinS(Object machine, Object connectTimeout) {
    return '咖啡機 $machine 在 $connectTimeout 秒內未回應。';
  }

  @override
  String machineFailedToConnect(Object machine) {
    return '咖啡機 $machine 連線失敗。';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower => '請重試。如果問題持續，請將咖啡機斷電後重新開機。';

  @override
  String get makeSureTheDe1IsPoweredOn => '請確認 DE1 已開機並在範圍內，然後重試。';

  @override
  String scaleDidNotRespondWithinS(Object scale, Object connectTimeout) {
    return '秤 $scale 在 $connectTimeout 秒內未回應。';
  }

  @override
  String scaleFailedToConnect(Object scale) {
    return '秤 $scale 連線失敗。';
  }

  @override
  String get tryAgainIfTheProblemPersistsPower2 => '請重試。如果問題持續，請將秤關機後重新開機。';

  @override
  String get wakeTheScaleAndTryAgainIf => '請喚醒秤後重試。如果問題持續，請關閉再開啟藍牙。';

  @override
  String get machineDisconnectedUnexpectedly => '咖啡機意外斷開連線。';

  @override
  String get checkTheMachineIsPoweredOnAnd => '請確認咖啡機已開機並在範圍內，然後重新連線。';

  @override
  String get scaleDisconnectedUnexpectedly => '秤意外斷開連線。';

  @override
  String get theScaleMayHavePoweredOffOr => '秤可能已關機或超出範圍。請喚醒秤並重新連線。';

  @override
  String get failedToStartBluetoothScan => '無法開始藍牙掃描。';

  @override
  String get grantBluetoothPermissionInSystemSettingsAnd => '請在系統設定中授予藍牙權限後重試。';

  @override
  String get checkThatBluetoothIsEnabledAndRetry => '請確認藍牙已開啟後重試。';

  @override
  String get couldNotReadTheGithubCredentialOpen =>
      '無法讀取 GitHub 憑據。請開啟“高階”設定進行替換或移除。';

  @override
  String get couldNotVerifyYourDecentAccountCheck =>
      '無法驗證您的 Decent 帳戶。請檢查連線後重試。';

  @override
  String get youMustBeLoggedInToYour2 => '您必須登入 Decent 帳戶才能提交反饋。';

  @override
  String get feedbackServiceIsNotConfiguredOpenAdvanced =>
      '反饋服務未配置。請開啟“高階”設定新增 GitHub 權杖，或使用內建反饋權杖的版本。';

  @override
  String get failedToCreateGithubIssue => '建立 GitHub 問題失敗';

  @override
  String get githubRejectedTheConfiguredCredentialOpenAdvanced =>
      'GitHub 拒絕了所配置的憑據。請開啟“高階”設定進行替換或移除。';

  @override
  String get githubResponseRejectedForSecurityReasons =>
      '出於安全原因，已拒絕 GitHub 的回應。';

  @override
  String get startup => '啟動';

  @override
  String get aNewerVersion => '較新的版本';

  @override
  String get actionLoad => '載入';

  @override
  String get actionUnload => '卸載';

  @override
  String get actionReload => '重新載入';

  @override
  String get actionRemove => '移除';

  @override
  String get actionSettings => '設定';

  @override
  String get scopeRead => '讀取';

  @override
  String get unknownValue => '未知';

  @override
  String pluginRequiresDecaid(Object minimum, Object current) {
    return '此外掛需要 Decaid $minimum 或更高版本。您正在執行 $current。';
  }

  @override
  String get sendFeedbackAction => '傳送回饋';

  @override
  String get wordMachines => '咖啡機';

  @override
  String get wordScales => '秤';

  @override
  String get wordGrinders => '磨豆機';

  @override
  String get wordDevices => '裝置';

  @override
  String get wordClean => '無改動';

  @override
  String get wordDirty => '有改動';

  @override
  String get afterARestart => '重新啟動後。';

  @override
  String get afterAReconnect => '重新連線後。';

  @override
  String get inAnEarlierVerification => '先前驗證。';

  @override
  String get wordProfiles => '曲線';

  @override
  String get wordShots => '萃取紀錄';

  @override
  String get wordEntities => '咖啡豆和磨豆機';

  @override
  String get wordBackup => '備份';

  @override
  String get pluginHoldsSecrets => '此外掛儲存有密碼或權杖';

  @override
  String get skinRepoFormat => 'GitHub 儲存庫格式無效。請使用：owner/repo';

  @override
  String get skinNoZipAsset => '發布版本中未找到 .zip 資源';

  @override
  String get skinCannotAdopt => '無法沿用所選的皮膚安裝。';

  @override
  String get skinNoSafeDirectory => '此皮膚沒有可用的安全安裝目錄。';

  @override
  String get skinUnsafeId => '皮膚 ID 不安全：必須是單個安全的路徑名稱';

  @override
  String get skinInvalidArchive => '該檔案不是有效的皮膚壓縮包。';

  @override
  String get skinDamagedArchive => '皮膚壓縮包已損壞，無法解壓。';

  @override
  String get skinEmptyArchive => '皮膚壓縮包中沒有任何檔案。';

  @override
  String get skinReservedId => '皮膚包宣告瞭保留的皮膚 ID。';

  @override
  String get skinNoIndex => '皮膚包中沒有 index.html 檔案。';

  @override
  String get skinManifestNotJson => '皮膚清單不是有效的 JSON。';

  @override
  String get backupInvalidArchive => '伺服器返回的備份壓縮包無效。';

  @override
  String get backupCannotAccess => '無法訪問所選檔案。';

  @override
  String get backupTooLarge => '伺服器返回的內容過大。';

  @override
  String serialNumberValue(Object serial) {
    return '序列號 $serial';
  }

  @override
  String installedBuildValue(Object build) {
    return '已安裝構建 $build';
  }

  @override
  String addsPermissions(Object permissions) {
    return '新增 $permissions';
  }

  @override
  String skinAssetNotFound(Object asset) {
    return '未找到資源：$asset';
  }

  @override
  String skinNotFound(Object skin) {
    return '未找到皮膚：$skin';
  }

  @override
  String skinNotManaged(Object skin) {
    return '皮膚“$skin”不是受管理的本地安裝。';
  }

  @override
  String skinAlreadyHasSource(Object skin) {
    return '皮膚“$skin”已關聯到某個來源。';
  }

  @override
  String skinBundledCannotAdopt(Object skin) {
    return '無法沿用內建皮膚“$skin”。';
  }

  @override
  String skinAdoptManifestOnly(Object skin, Object manifestId) {
    return '只有宣告清單 ID 為“$manifestId”的皮膚包才能沿用皮膚“$skin”。';
  }

  @override
  String skinDeclaresOther(Object skin, Object manifestId, Object received) {
    return '皮膚“$skin”宣告的是“$manifestId”，但下載的皮膚包宣告的是“$received”。';
  }

  @override
  String skinReservedOther(Object skin, Object source) {
    return '皮膚“$skin”保留給另一個內建來源，$source 無法沿用。';
  }

  @override
  String skinReservedMismatch(Object skin, Object manifestId, Object reserved) {
    return '皮膚“$skin”宣告的是“$manifestId”，與其保留的清單 ID“$reserved”不符。';
  }

  @override
  String skinReservedBundled(Object skin, Object source) {
    return '皮膚“$skin”保留給內建來源，$source 無法沿用。';
  }

  @override
  String skinProvidesOther(Object source, Object manifestId, Object expected) {
    return '$source 提供的清單 ID 是“$manifestId”，而不是“$expected”。';
  }

  @override
  String skinSourceInUse(Object source, Object skin) {
    return '$source 已關聯到已安裝的皮膚“$skin”。';
  }

  @override
  String skinChangedDuringInstall(Object skin) {
    return '安裝完成前，已安裝的皮膚“$skin”發生了變化。';
  }

  @override
  String skinSourceAmbiguous(Object source, Object skins, Object advice) {
    return '$source 是多個已安裝皮膚（$skins）的來源，因此無法確定要更新哪一個。$advice';
  }

  @override
  String skinSourceIdMismatch(
    Object source,
    Object skin,
    Object received,
    Object advice,
  ) {
    return '$source 提供已安裝的皮膚“$skin”，但下載的皮膚包宣告瞭不同的皮膚 ID（“$received”）。$advice';
  }

  @override
  String skinCrossSource(
    Object skin,
    Object source,
    Object rejected,
    Object advice,
  ) {
    return '皮膚“$skin”已從 $source 安裝，因此未進行替換（$rejected）。兩個來源不能提供相同的皮膚 ID：$advice';
  }

  @override
  String skinManifestInvalidValue(Object field) {
    return '皮膚清單中的“$field”值無效。';
  }

  @override
  String get unitGrams => '克';

  @override
  String get unitMinutes => '分鐘';

  @override
  String get pluginAutoFlowCalDescription =>
      '讓咖啡機的流量估算與您的秤一致，可自動校準，或為每條曲線設定手動值。請留意校準的變更。';

  @override
  String get pluginAutoFlowCalEnabledLabel => '啟用流量校準';

  @override
  String get pluginAutoFlowCalEnabledHelp =>
      '允許對已連線的 DE1 進行自動和手動流量校準。請在兩次萃取之間更改，並等待每次更改完成。';

  @override
  String get pluginDcampDescription => '在 Decaid 中使用 dcamp 論壇';

  @override
  String get pluginDecentProfileDescription =>
      '根據咖啡豆和研磨特性生成最佳化的特濃咖啡曲線。請按您當前的咖啡豆進行設定，然後連線 profileGenerated WebSocket 事件以接收計算出的曲線。介面也可以將生成的曲線上傳到您的曲線庫，並載入到已連線的咖啡機。http://localhost:8080/api/v1/plugins/decent-profile.reaplugin/ui';

  @override
  String get pluginDecentProfileRoastDegreeLabel => '烘焙度';

  @override
  String get pluginDecentProfileRoastDegreeHelp =>
      '烘焙度。可選項：Light Roast, Medium-Light Roast, Medium Roast, Medium-Dark Roast, Dark Roast';

  @override
  String get pluginDecentProfileRoastQualityLabel => '烘焙質量';

  @override
  String get pluginDecentProfileRoastQualityHelp =>
      '烘焙質量。可選項：Underdevelopped, Smoky or overroasted, Outstanding, I have no idea';

  @override
  String get pluginDecentProfileOriginLabel => '咖啡豆產地';

  @override
  String get pluginDecentProfileOriginHelp =>
      '咖啡豆產地。可選項：Kenya, Ethiopia, Other Africa, Colombia, Other America, Other';

  @override
  String get pluginDecentProfileHighlightLabel => '想突出的風味';

  @override
  String get pluginDecentProfileHighlightHelp =>
      '想突出的風味。可選項：Body / Mouthfeel, Sweetness and acidity, Floral and fruity flavors, Chocolate and nuts flavors, I\'m not sure';

  @override
  String get pluginDecentProfileAvoidLabel => '想避免的風味';

  @override
  String get pluginDecentProfileAvoidHelp =>
      '想避免的風味。可選項：Sourness or high acidity, Bitterness or astringency, Nothing in particular';

  @override
  String get pluginDecentProfileStrengthLabel => '目標濃度';

  @override
  String get pluginDecentProfileStrengthHelp =>
      '目標濃度。可選項：Allongé (4.5 - 5.5% TDS), Low intensity (7.0 - 7.5% TDS), 7.5 - 8.0% TDS, 8.0 - 8.5% TDS, 8.5 - 9.0% TDS, Average intensity (9.0 - 9.5% TDS), 9.5 - 10% TDS, 10.5 - 11.5% TDS, High intensity (11.5 - 12.5% TDS)';

  @override
  String get pluginDecentProfileBasketLabel => '粉碗型別';

  @override
  String get pluginDecentProfileBasketHelp =>
      '粉碗型別。可選項：High precision double (Decent, VST), Single (Decent 7g, LM Strada 7g), High precision + paper filter below the puck, Reneka Micro-Sieve or IMS Super Fine';

  @override
  String get pluginDecentProfileDoseLabel => '咖啡豆重';

  @override
  String get pluginDecentProfileDoseHelp =>
      '咖啡豆重。可選項：9 g, 9,5 g, 10 g, 11 g, 12 g, 13 g, 14 g, 15 g, 16 g, 17 g, 18 g, 19 g, 20 g, 21 g, 22 g, 23 g, 24 g';

  @override
  String get pluginDecentProfilePuckPrepLabel => '布粉質量';

  @override
  String get pluginDecentProfilePuckPrepHelp =>
      '布粉質量。可選項：Can be improved, OK, I am not sure';

  @override
  String get pluginDecentProfileProfileTitleLabel => '曲線標題';

  @override
  String get pluginDecentProfileProfileTitleHelp =>
      '輸出檔案中使用的曲線標題（預設：\"Your Next Decent Profile\"）';

  @override
  String get pluginDecentProfileProfileFormatLabel => '輸出格式';

  @override
  String get pluginDecentProfileProfileFormatHelp =>
      '輸出格式：legacy-tcl 或 json-v2（預設：legacy-tcl）';

  @override
  String get pluginDecentProfileLayoutLabel => '介面佈局';

  @override
  String get pluginDecentProfileLayoutHelp =>
      '介面佈局。可選項：baseline（雙欄、Inter 字型、橙色）或 decent（單欄堆疊、綠色）。預設：decent';

  @override
  String get pluginDye2Description => 'Decent 咖啡機的咖啡豆、磨豆機和裝置管理';

  @override
  String get pluginSettingsDescription =>
      '在可嵌入的 HTML 頁面中顯示 Decent 應用程式和咖啡機設定。http://localhost:8080/api/v1/plugins/settings.reaplugin/ui';

  @override
  String get pluginSettingsRefreshIntervalLabel => '自動重新整理間隔';

  @override
  String get pluginSettingsRefreshIntervalHelp => '自動重新整理間隔（秒，0 為停用）';

  @override
  String get pluginShotUploadDescription =>
      '將您的萃取紀錄上傳到 decentespresso.com 的 Decent 帳戶，並在咖啡機閒置時補傳符合條件的本地萃取紀錄。優先使用記錄中的咖啡機身份，舊記錄則使用已連線的真實咖啡機。預設關閉：啟用自動上傳萃取紀錄即可開始使用。';

  @override
  String get pluginShotUploadAutoUploadHelp => '萃取完成後自動上傳（需主動開啟，預設關閉）';

  @override
  String get pluginShotUploadLengthThresholdHelp => '僅上傳超過此秒數的萃取紀錄（跳過沖洗）';

  @override
  String get pluginTimeToReadyDescription => '檢查咖啡機當前狀態，並估算還需多久可以開始衝煮';

  @override
  String get pluginTimeToReadyStabilisationLabel => '穩定時間';

  @override
  String get pluginTimeToReadyStabilisationHelp =>
      '咖啡機加熱完成後，到真正就緒所需的分鐘數。此處僅作示例';

  @override
  String get pluginVisualizerDescription => '將萃取紀錄上傳到 Visualizer，並同步回您編輯過的萃取資訊';

  @override
  String get pluginVisualizerUsernameLabel => 'Visualizer 使用者名稱';

  @override
  String get pluginVisualizerUsernameHelp => 'Visualizer 使用者名稱';

  @override
  String get pluginVisualizerPasswordLabel => 'Visualizer 密碼';

  @override
  String get pluginVisualizerPasswordHelp => 'Visualizer 密碼';

  @override
  String get pluginVisualizerAutoUploadLabel => '自動上傳萃取紀錄';

  @override
  String get pluginVisualizerLengthThresholdLabel => '最短萃取時長';

  @override
  String get pluginVisualizerLengthThresholdHelp => '僅上傳超過此時長（秒）的萃取紀錄';

  @override
  String get pluginVisualizerBackSyncLabel => '從 Visualizer 同步編輯內容';

  @override
  String get pluginVisualizerBackSyncHelp =>
      '將您在 Visualizer 上編輯的資訊（備註、TDS、EY、喜好度、咖啡豆/磨豆機）同步回本地萃取紀錄。只會更改您自己上傳的萃取紀錄。';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsLabel => '回傳同步檢查間隔';

  @override
  String get pluginVisualizerBackSyncIntervalSecondsHelp =>
      '檢查 Visualizer 回傳更改的頻率（秒，最少 60）';

  @override
  String get optionNone => '無';

  @override
  String get githubStorageFailed => '無法儲存 GitHub 憑據。請檢查裝置的安全儲存後重試。';

  @override
  String get updateChangedReview => '更新已發生變化。請重新檢視其權限。';

  @override
  String get selectReapluginFolder => '請選擇以 .reaplugin 結尾的資料夾。';

  @override
  String get folderAccessDenied => '無法訪問所選資料夾。請重新選擇並允許檔案訪問。';

  @override
  String get serverInvalidResponse => '伺服器返回的回應無效。';

  @override
  String get wordSensor => '感應器';

  @override
  String get wordReplay => '回放';

  @override
  String get feedbackLinkUnfinished =>
      '反饋已建立，但與 Decent 支援團隊的關聯未完成。請檢查網路連線；問題可在 GitHub 上檢視。';

  @override
  String get feedbackCredentialRejected =>
      '反饋已建立，但 GitHub 拒絕了所配置的憑據。請開啟“高階”設定進行替換或移除。';

  @override
  String get feedbackLinkCannotRead =>
      '反饋已建立，但關聯 Decent 支援團隊時無法讀取該問題。請檢查 GitHub Issues 權限；問題可在 GitHub 上檢視。';

  @override
  String get feedbackLinkCannotUpdate =>
      '反饋已建立，但關聯 Decent 支援團隊時無法更新該問題。請檢查 GitHub Issues 權限；問題可在 GitHub 上檢視。';

  @override
  String get feedbackInvalidAttachment => 'GitHub 返回的附件網址無效。請重試，或取消勾選日誌/移除截圖。';

  @override
  String feedbackAttachmentsFailed(Object advice) {
    return '無法上傳附件。請檢查 Gists 寫入權限，然後重試，或取消勾選日誌/移除截圖。$advice';
  }

  @override
  String get translation => '翻譯';

  @override
  String get flagWrongTranslations => '標記錯誤翻譯';

  @override
  String get flagWrongTranslationsHelp =>
      '在大多數頁面上顯示標記按鈕。點擊按鈕，再點擊要更正的文字。按鈕擋住內容時可以拖動。在皮膚、萃取、蒸汽和咖啡機偵錯頁面上以及咖啡機運作時隱藏。關閉應用程式後自動關閉。';

  @override
  String get tapTheWrongText => '請點擊有誤的文字';

  @override
  String get thatTextCantBeSelected =>
      '無法回報該文字。此處只能更正應用程式本身的文字，不包括名稱、帳戶資訊或輸入的內容。';

  @override
  String get suggestATranslation => '建議更好的翻譯';

  @override
  String get suggestATranslationNotice =>
      '將作為公開的 GitHub 問題傳送：以下顯示的全部內容都會公開。您必須登入 Decent 帳戶。';

  @override
  String get englishText => '英文原文';

  @override
  String get currentTranslation => '目前文字';

  @override
  String get betterTranslation => '更好的文字';

  @override
  String get enterADifferentTranslation => '請輸入與目前不同的文字。';

  @override
  String keepThesePartsUnchanged(String parts) {
    return '請保留這些部分不變：$parts';
  }

  @override
  String get selectYourMachine => '選擇您的咖啡機';

  @override
  String get machineNeedsAccountToBeIdentified =>
      '此咖啡機未提供序號或型號。請關聯您的 Decent 帳戶，以便 Decaid 識別它。';

  @override
  String get linkAccount => '關聯帳戶';

  @override
  String get pluginSetUpSurface => '初始設定';

  @override
  String get pluginDiagnosticsSurface => '診斷';

  @override
  String unableToOpenPluginSurface(Object pluginName) {
    return '無法開啟 $pluginName';
  }

  @override
  String get pluginNeedsSetup => '需要設定';

  @override
  String machineControlReviewTitle(Object pluginName) {
    return '允許 $pluginName 控制機器？';
  }

  @override
  String get machineControlReviewBody =>
      '它將能夠開始和停止萃取，並變更機器設定和校正。您可以稍後在「設定 > 外掛」中變更。';
}
