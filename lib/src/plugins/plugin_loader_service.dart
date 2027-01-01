import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/storage/app_directories.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/storage_operation_coordinator.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/plugins/plugin_device_service.dart';

import 'plugin_ble_registry.dart';
import '../notifications/notification_center.dart';
import '../notifications/native_notification.dart';

import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_runtime.dart';
import 'package:reaprime/src/plugins/plugin_version.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/util/safe_path.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

const shotUploadPluginSettingsPreferenceKey =
    'plugin.settings.shot-upload.reaplugin';

Future<bool?> persistedShotUploadAutoUploadSetting() async {
  final raw = (await SharedPreferences.getInstance()).getString(
    shotUploadPluginSettingsPreferenceKey,
  );
  if (raw == null) return null;
  final decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw const FormatException('shot upload settings are not an object');
  }
  if (!decoded.containsKey('AutoUpload')) return null;
  final autoUpload = decoded['AutoUpload'];
  if (autoUpload is! bool) {
    throw const FormatException('shot upload AutoUpload is not a boolean');
  }
  return autoUpload;
}

Future<bool> persistedShotUploadAutoUploadEnabled() async {
  try {
    return await persistedShotUploadAutoUploadSetting() ?? false;
  } catch (_) {
    return false;
  }
}

class PluginSettingsValidationException implements Exception {
  final String message;
  PluginSettingsValidationException(this.message);

  @override
  String toString() => message;
}

class PluginDowngradeException implements UserFacingException {
  @override
  final String message;
  PluginDowngradeException(this.message);

  @override
  String toString() => message;
}

/// An update was prepared against provenance that an install, source write or
/// removal has replaced since.
class PluginSourceChangedException implements UserFacingException {
  PluginSourceChangedException(this.pluginId);

  final String pluginId;

  @override
  String get message =>
      'Plugin $pluginId changed while this update was prepared; nothing was '
      'installed. Check for updates again';

  @override
  String toString() => message;
}

enum PluginLoaderLifecycle { active, disposing, disposed }

/// What a replacement does with the plugin's secrets.
typedef _SecureSettingsPlan = ({
  bool? keep,
  PluginReplacement? replacement,
  PluginReplacementDecision? decision,
  Set<String>? legacyKeys,
});

typedef _PersistedSettings = ({
  bool machineControl,
  bool rollbackMachineControl,
  List<String> removed,
  Map<String, dynamic> ordinary,
  Map<String, dynamic> secure,
  String? credentialScope,
});

/// Ids a new plugin may take. Existing installs with other ids keep working.
final _newPluginIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

class PluginLoaderService {
  static const _loadTimeout = Duration(seconds: 1);
  static const _maxConsecutiveLoadFailures = 3;
  static const _loadingPluginKey = 'plugin.watchdog.loading';
  static const _autoFlowId = 'auto-flow-cal.reaplugin';
  static const _stagingSuffix = '.staged';
  static const _backupSuffix = '.previous';

  final PluginManager pluginManager;
  DeviceOperationAdmission get admission => pluginManager.admission;
  final KeyValueStoreService pluginStorageStore;
  final PluginStorageOwnershipRegistry ownershipRegistry;
  final String hostVersion;
  final CredentialStore? _credentialStore;
  final AccountConsentStore? _accountConsentStore;
  late final StreamSubscription<void>? _accountSubscription;
  final Future<bool> Function(String pluginId, String? scope)?
  _credentialScopeWriter;
  final _log = Logger('PluginLoaderService');

  late Directory _pluginsDir;
  late SharedPreferences _prefs;
  final Map<String, PluginManifest> _availablePluginsCache = {};
  final Map<String, PluginBlockedHeader> _blockedPlugins = {};
  final Map<String, PluginBlockedBundleUpdate> _blockedBundleUpdates = {};
  Map<String, Map<String, dynamic>> _volatileSecureSettings = {};
  Future<void> _pluginLoadQueue = Future.value();
  final Map<String, Future<void>> _pluginSettingsLocks = {};
  final Map<String, Future<void>> _pluginMutationLocks = {};
  Future<void>? _initialization;
  Future<void>? _ownershipInitialization;
  Future<void>? _disposeFuture;
  PluginLoaderLifecycle _lifecycle = PluginLoaderLifecycle.active;

  PluginLoaderService({
    required KeyValueStoreService kvStore,
    NotificationCenter? notifications,
    PluginStorageOwnershipRegistry? ownershipRegistry,
    DecentProxyService? decentProxyService,
    this._credentialStore,
    this._accountConsentStore,
    this._credentialScopeWriter,
    PluginDeviceService? deviceService,
    Stream<void>? decentAccountChanges,
    DeviceOperationAdmission? admission,
    this.hostVersion = BuildInfo.version,
  }) : pluginManager = PluginManager(
         kvStore: kvStore,
         notifications: notifications,
         decentProxyService: decentProxyService,
         deviceService: deviceService,
         bleRegistry: PluginBleRegistry(initiallyReady: false),
         admission: admission,
         hostVersion: hostVersion,
       ),
       pluginStorageStore = kvStore,
       ownershipRegistry =
           ownershipRegistry ??
           PluginStorageOwnershipRegistry(
             namespaceIdentity: kvStore.namespaceIdentity,
           ) {
    pluginManager.isForeignPluginStorage = (namespace, pluginId) {
      // Unknown ownership counts as foreign; the store answers 503 then.
      if (!this.ownershipRegistry.isReady) return true;
      final owner = this.ownershipRegistry.ownerForCanonicalNamespace(
        kvStore.namespaceIdentity(namespace),
      );
      return owner != null && owner != pluginId;
    };
    pluginManager.machineControlGranted = machineControlGranted;
    _accountSubscription = decentAccountChanges?.listen((_) {
      if (_lifecycle == PluginLoaderLifecycle.active) {
        pluginManager.broadcastEvent('decentAccountChanged', const {});
      }
    });
  }

  bool _initialized = false;
  bool _autoFlowGrantCleared = false;
  PluginLoaderLifecycle get lifecycle => _lifecycle;

  void _ensureActive() {
    if (_lifecycle != PluginLoaderLifecycle.active) {
      throw StateError('PluginLoaderService is ${_lifecycle.name}');
    }
  }

  HostOperationLease _acquireLifecycleAdmission() {
    final result = admission.tryAcquireHostOperation(
      HostOperationKind.lifecycleMutation,
    );
    if (result.isRefused) {
      throw const StorageOperationException(StorageErrorCode.maintenance);
    }
    return result.value!;
  }

  Future<T> _withLifecycleAdmission<T>(Future<T> Function() action) {
    return Future.sync(() {
      _ensureActive();
      final lease = _acquireLifecycleAdmission();
      return Future.sync(action).whenComplete(() => admission.release(lease));
    });
  }

  /// Late settings that must reach registered plugins before they load.
  ///
  /// Awaited between the manifest scan and the autoload pass so a plugin never
  /// starts with a value the user has already replaced.
  Future<void> Function()? applyPendingSettings;

  final Set<String> _loadSuppressed = {};

  /// Refuses every later load of [pluginId] for this session.
  void suppressLoad(String pluginId) => _loadSuppressed.add(pluginId);

  bool isLoadSuppressed(String pluginId) => _loadSuppressed.contains(pluginId);

  Future<void> initializeOwnership() {
    _ensureActive();
    return _ownershipInitialization ??= _initializeOwnershipWithRetry();
  }

  Future<void> _initializeOwnershipWithRetry() async {
    try {
      await _initializeOwnership();
    } catch (_) {
      _ownershipInitialization = null;
      rethrow;
    }
  }

  Future<void> initialize() {
    _ensureActive();
    if (_initialized) {
      _log.fine('PluginLoaderService already initialized');
      return Future.value();
    }
    return _initialization ??= _initializeWithRetry();
  }

  Future<void> _initializeWithRetry() async {
    try {
      await _initialize();
    } catch (_) {
      _initialization = null;
      rethrow;
    } finally {
      pluginManager.bleService.registry.finishInitialLoading();
    }
  }

  Future<void> _initializeOwnership() async {
    _pluginsDir = Directory(await AppDirectories.plugins);
    _prefs = await SharedPreferences.getInstance();
    await ownershipRegistry.initialize();
    await _recoverInterruptedPluginLoad();

    if (!_pluginsDir.existsSync()) {
      _pluginsDir.createSync(recursive: true);
      _log.info('Created plugins directory: ${_pluginsDir.path}');
    }

    _settleBackups();
    await _copyBundledPlugins();
    await _scanAvailablePlugins();
    await ownershipRegistry.reconcileInstalled(
      _availablePluginsCache.values
          .where(
            (manifest) =>
                manifest.permissions.contains(PluginPermissions.pluginStorage),
          )
          .map((manifest) => manifest.id),
    );
  }

  Future<void> _initialize() async {
    await initializeOwnership();

    for (final manifest in _availablePluginsCache.values) {
      await _reconcileNotificationPermission(manifest);
    }

    try {
      await applyPendingSettings?.call();
    } catch (e) {
      _log.warning('applyPendingSettings failed', e);
    }

    await _loadAutoLoadPlugins();

    final retainedSources = pluginManager.notifications.value
        .where((notice) => notice.namespace == NotificationNamespace.plugin)
        .map((notice) => notice.sourceId)
        .toSet();
    for (final source in retainedSources) {
      if (!_availablePluginsCache.containsKey(source) ||
          (!isPluginLoaded(source) && !await shouldAutoLoad(source))) {
        await pluginManager.notifications.removeSource(
          NotificationNamespace.plugin,
          source,
        );
      }
    }

    if (_autoFlowGrantCleared) {
      await _notifyAutoFlowGrantCleared();
    }
    _initialized = true;
  }

  Future<void> _notifyAutoFlowGrantCleared() async {
    final manifest = _availablePluginsCache[_autoFlowId];
    if (manifest == null ||
        !manifest.permissions.contains(PluginPermissions.api)) {
      return;
    }
    try {
      await pluginManager.notifications.publish(
        NativeNotification(
          namespace: NotificationNamespace.plugin,
          sourceId: _autoFlowId,
          sourceName: manifest.name,
          id: machineControlNoticeId,
          message:
              'Auto Flow Calibration was updated and can no longer control '
              'the machine. To allow it again, open Plugins on this device, '
              'review Auto Flow Calibration and turn on "Allow machine control".',
        ),
        binding: NotificationBinding(
          isAlive: () => _lifecycle == PluginLoaderLifecycle.active,
        ),
      );
    } catch (e) {
      _log.warning('Could not show Auto Flow machine control notice', e);
    }
  }

  Future<void> addPlugin(String sourcePath) async {
    if (File(sourcePath).existsSync()) {
      throw Exception(
        'File-based plugin installation not yet implemented. Please provide a directory path.',
      );
    }
    final sourceDir = Directory(sourcePath);
    if (!sourceDir.existsSync()) {
      throw Exception('Source does not exist: $sourcePath');
    }

    await installPluginPackage(sourceDir);
  }

  /// Installs the package in [stagedDir], replacing any installed copy.
  ///
  /// [source] is recorded as the plugin's provenance with the new files, and
  /// the review compares it with the installed one. [replacing] is the
  /// provenance an update was prepared against: the install is refused with
  /// [PluginSourceChangedException] when the plugin no longer has it.
  Future<PluginManifest> installPluginPackage(
    Directory stagedDir, {
    bool allowDowngrade = false,
    bool sourceChanged = false,
    PluginSource? source,
    PluginSource? replacing,
    PluginReplacementApprover? approveReplacement,
    void Function(PluginSource? installedSource)? verifyInstalledSource,
  }) => _withLifecycleAdmission(
    () => _installPluginPackage(
      stagedDir,
      allowDowngrade: allowDowngrade,
      sourceChanged: sourceChanged,
      source: source,
      replacing: replacing,
      approveReplacement: approveReplacement,
      verifyInstalledSource: verifyInstalledSource,
    ),
  );

  Future<PluginManifest> _installPluginPackage(
    Directory stagedDir, {
    bool allowDowngrade = false,
    bool sourceChanged = false,
    PluginSource? source,
    PluginSource? replacing,
    PluginReplacementApprover? approveReplacement,
    void Function(PluginSource? installedSource)? verifyInstalledSource,
  }) async {
    final package = resolvePluginPackage(stagedDir, hostVersion: hostVersion);
    final manifest = package.manifest;
    final pluginId = manifest.id;

    return _withPluginMutationLock(pluginId, () async {
      _ensureActive();
      final pluginDir = _pluginDirectory(pluginId);
      if (!allowDowngrade) _ensureNotDowngrade(manifest);

      final installedSource = _sourceOnDisk(pluginDir);
      if (replacing != null &&
          installedSource?.sameInstallAs(replacing) != true) {
        throw PluginSourceChangedException(pluginId);
      }
      verifyInstalledSource?.call(installedSource);
      final changesSource =
          sourceChanged ||
          (source != null
              ? installedSource?.changedBy(source) ?? true
              : File('${pluginDir.path}/$pluginSourceMetadataFileName')
                    .existsSync());

      final backupDir = _backupDirectory(pluginId);
      final previousManifest = _availablePluginsCache[pluginId];
      final previousBlocked = _blockedPlugins[pluginId];
      final previousBlockedBundleUpdate = _blockedBundleUpdates[pluginId];
      final installed = _manifestOnDisk(pluginDir);
      if (replacing != null && installed == null) {
        throw const PluginManualRecoveryRequiredException();
      }
      final secureSettings = await _reviewReplacement(
        installed: installed,
        installedPresent: pluginDir.existsSync(),
        candidate: manifest,
        installedCode: _readText(File('${pluginDir.path}/plugin.js')),
        candidateCode: _readText(File('${package.root.path}/plugin.js')),
        sourceChanged: changesSource,
        approve: approveReplacement,
      );
      final wasLoaded = isPluginLoaded(pluginId);

      if (backupDir.existsSync()) {
        throw PluginPackageException('Backup path is occupied for $pluginId');
      }
      if (wasLoaded) {
        await _unloadPlugin(pluginId, preserveNotifications: true);
      }

      final hadPrevious = pluginDir.existsSync();
      final blockedInstallation =
          hadPrevious && _isBlockedInstallationOnDisk(pluginDir);
      if (hadPrevious) pluginDir.renameSync(backupDir.path);

      _PersistedSettings? settingsSnapshot;
      try {
        await _cutOver(
          manifest,
          secureSettings: secureSettings,
          capture: (snapshot) => settingsSnapshot = snapshot,
          changesPrincipal: changesSource || installed == null,
          blockedInstallation: blockedInstallation,
          install: () async {
            pluginDir.createSync(recursive: true);
            await _copyDirectory(package.root, pluginDir);
            if (source != null) {
              _writeProvenance(
                File('${pluginDir.path}/$pluginSourceMetadataFileName'),
                source,
              );
            }
          },
        );
        await _reconcileStorageOwnership(manifest);

        if (wasLoaded) {
          await _queuedLoad(pluginId);
        }
        await _reconcileNotificationPermission(manifest);
      } catch (e) {
        _log.warning('Rolling back failed install of plugin $pluginId', e);
        if (pluginDir.existsSync()) pluginDir.deleteSync(recursive: true);
        if (hadPrevious) backupDir.renameSync(pluginDir.path);
        // Restore settings before the previous version reloads: the reload
        // re-reads reconciled settings under the settings lock.
        await _restorePersistedSettings(pluginId, settingsSnapshot);
        if (hadPrevious) {
          if (previousManifest == null) {
            _availablePluginsCache.remove(pluginId);
            if (previousBlocked != null) {
              _blockedPlugins[pluginId] = previousBlocked;
            }
          } else {
            _availablePluginsCache[pluginId] = previousManifest;
            if (wasLoaded) {
              try {
                await _queuedLoad(pluginId);
              } catch (e2) {
                _log.warning(
                  'Failed to reload previous version of plugin $pluginId',
                  e2,
                );
              }
            }
          }
        } else {
          _availablePluginsCache.remove(pluginId);
        }
        if (previousBlockedBundleUpdate != null) {
          _blockedBundleUpdates[pluginId] = previousBlockedBundleUpdate;
        }
        rethrow;
      }

      if (hadPrevious && backupDir.existsSync()) {
        backupDir.deleteSync(recursive: true);
      }
      _refreshBlockedBundleUpdate(
        pluginId,
        manifest,
        previousBlockedBundleUpdate,
      );
      if (pluginId == _autoFlowId &&
          source?.kind == PluginSourceKind.githubRelease &&
          source?.repo?.toLowerCase() == bundledPluginRepos[_autoFlowId] &&
          settingsSnapshot!.machineControl &&
          !machineControlGranted(pluginId)) {
        await _notifyAutoFlowGrantCleared();
      }
      final removed = settingsSnapshot!.removed;
      if (removed.isNotEmpty) {
        secureSettings.decision?.onSecureSettingsCleared?.call(removed);
      }
      _log.info('Plugin installed: $pluginId (${manifest.version})');
      return manifest;
    });
  }

  Future<PluginManifest> updatePluginSource(
    String pluginId, {
    required Map<String, dynamic> manifestJson,
    required String pluginJs,
    PluginReplacementApprover? approveReplacement,
  }) => _withLifecycleAdmission(
    () => _updatePluginSource(
      pluginId,
      manifestJson: manifestJson,
      pluginJs: pluginJs,
      approveReplacement: approveReplacement,
    ),
  );

  Future<PluginManifest> _updatePluginSource(
    String pluginId, {
    required Map<String, dynamic> manifestJson,
    required String pluginJs,
    PluginReplacementApprover? approveReplacement,
  }) async {
    if (!isSafePathComponent(pluginId)) {
      throw FormatException(
        'Unsafe plugin id "$pluginId": must be a single safe path component',
      );
    }

    final PluginManifest manifest;
    try {
      final compatibility = evaluatePluginManifestCompatibility(
        manifestJson,
        hostVersion: hostVersion,
        pluginId: pluginId,
      );
      if (!compatibility.compatible) {
        throw PluginIncompatibleException(
          pluginId: pluginId,
          minDecaidVersion: compatibility.minDecaidVersion!,
          hostVersion: hostVersion,
        );
      }
      manifest = PluginManifest.fromJson(manifestJson);
    } on PluginIncompatibleException {
      rethrow;
    } catch (e) {
      throw FormatException('Invalid manifest: $e');
    }
    if (manifest.id != pluginId) {
      throw FormatException(
        'Manifest id "${manifest.id}" does not match plugin id "$pluginId"',
      );
    }

    return _withPluginMutationLock(pluginId, () async {
      _ensureActive();
      final pluginDir = _pluginDirectory(pluginId);
      _ensureNotDowngrade(manifest);

      final previousManifest = _availablePluginsCache[pluginId];
      final previousBlocked = _blockedPlugins[pluginId];
      final previousBlockedBundleUpdate = _blockedBundleUpdates[pluginId];
      final manifestFile = File('${pluginDir.path}/manifest.json');
      final sourceFile = File('${pluginDir.path}/plugin.js');
      final provenanceFile = File(
        '${pluginDir.path}/$pluginSourceMetadataFileName',
      );
      final directoryExisted = pluginDir.existsSync();
      final previousManifestSource = _readText(manifestFile);
      final previousSource = _readText(sourceFile);
      final previousProvenance = _readText(provenanceFile);
      final secureSettings = await _reviewReplacement(
        installed: _manifestOnDisk(pluginDir),
        installedPresent: directoryExisted,
        candidate: manifest,
        installedCode: previousSource,
        candidateCode: pluginJs,
        sourceChanged:
            previousProvenance != null &&
            _sourceOnDisk(pluginDir)?.kind != PluginSourceKind.localSource,
        approve: approveReplacement,
      );
      final wasLoaded = isPluginLoaded(pluginId);

      pluginDir.createSync(recursive: true);
      final stagedManifest = File('${manifestFile.path}$_stagingSuffix');
      final stagedSource = File('${sourceFile.path}$_stagingSuffix');
      try {
        stagedManifest.writeAsStringSync(jsonEncode(manifestJson));
        stagedSource.writeAsStringSync(pluginJs);
      } catch (e) {
        _deleteQuietly(stagedManifest);
        _deleteQuietly(stagedSource);
        if (!directoryExisted && pluginDir.existsSync()) {
          pluginDir.deleteSync(recursive: true);
        }
        rethrow;
      }

      if (wasLoaded) {
        await _unloadPlugin(pluginId, preserveNotifications: true);
      }

      final blockedInstallation =
          directoryExisted && _isBlockedInstallationOnDisk(pluginDir);

      _PersistedSettings? settingsSnapshot;
      try {
        await _cutOver(
          manifest,
          secureSettings: secureSettings,
          capture: (snapshot) => settingsSnapshot = snapshot,
          changesPrincipal: true,
          blockedInstallation: blockedInstallation,
          install: () async {
            _writeProvenance(
              provenanceFile,
              PluginSource(
                kind: PluginSourceKind.localSource,
                installedAt: DateTime.now(),
              ),
            );
            stagedManifest.renameSync(manifestFile.path);
            stagedSource.renameSync(sourceFile.path);
          },
        );
        await _reconcileStorageOwnership(manifest);

        if (wasLoaded) {
          await _queuedLoad(pluginId);
        }
        await _reconcileNotificationPermission(manifest);
      } catch (e) {
        _log.warning('Rolling back failed update of plugin $pluginId', e);
        _deleteQuietly(stagedManifest);
        _deleteQuietly(stagedSource);
        if (directoryExisted) {
          _writeOrDelete(provenanceFile, previousProvenance);
        }
        await _restorePluginSource(
          settingsSnapshot: settingsSnapshot,
          pluginId: pluginId,
          pluginDir: pluginDir,
          directoryExisted: directoryExisted,
          previousManifest: previousManifest,
          previousBlocked: previousBlocked,
          previousBlockedBundleUpdate: previousBlockedBundleUpdate,
          previousManifestSource: previousManifestSource,
          previousSource: previousSource,
          reload: wasLoaded,
        );
        rethrow;
      }

      final removed = settingsSnapshot!.removed;
      if (removed.isNotEmpty) {
        secureSettings.decision?.onSecureSettingsCleared?.call(removed);
      }
      _refreshBlockedBundleUpdate(
        pluginId,
        manifest,
        previousBlockedBundleUpdate,
      );
      _log.info('Plugin source updated: $pluginId (${manifest.version})');
      return manifest;
    });
  }

  Future<void> _restorePluginSource({
    required _PersistedSettings? settingsSnapshot,
    required String pluginId,
    required Directory pluginDir,
    required bool directoryExisted,
    required PluginManifest? previousManifest,
    required PluginBlockedHeader? previousBlocked,
    required PluginBlockedBundleUpdate? previousBlockedBundleUpdate,
    required String? previousManifestSource,
    required String? previousSource,
    required bool reload,
  }) async {
    if (!directoryExisted) {
      if (pluginDir.existsSync()) pluginDir.deleteSync(recursive: true);
      _availablePluginsCache.remove(pluginId);
      await _restorePersistedSettings(pluginId, settingsSnapshot);
      return;
    }

    _writeOrDelete(
      File('${pluginDir.path}/manifest.json'),
      previousManifestSource,
    );
    _writeOrDelete(File('${pluginDir.path}/plugin.js'), previousSource);
    await _restorePersistedSettings(pluginId, settingsSnapshot);

    if (previousManifest == null) {
      _availablePluginsCache.remove(pluginId);
      if (previousBlocked != null) {
        _blockedPlugins[pluginId] = previousBlocked;
      }
    } else {
      _availablePluginsCache[pluginId] = previousManifest;
    }
    if (previousBlockedBundleUpdate != null) {
      _blockedBundleUpdates[pluginId] = previousBlockedBundleUpdate;
    }

    if (!reload || previousManifest == null || previousSource == null) return;
    try {
      await _queuedLoad(pluginId);
    } catch (e) {
      _log.warning('Failed to reload previous version of plugin $pluginId', e);
    }
  }

  Future<void> _reconcileStorageOwnership(PluginManifest manifest) async {
    if (!manifest.permissions.contains(PluginPermissions.pluginStorage)) return;
    await ownershipRegistry.initialize();
    await ownershipRegistry.registerInstalled(manifest.id);
  }

  Future<void> _reconcileNotificationPermission(PluginManifest manifest) async {
    if (!manifest.permissions.contains(PluginPermissions.notifications)) {
      await pluginManager.notifications.removeSource(
        NotificationNamespace.plugin,
        manifest.id,
      );
    }
  }

  static void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  static void _writeOrDelete(File file, String? contents) {
    if (contents == null) {
      if (file.existsSync()) file.deleteSync();
      return;
    }
    file.writeAsStringSync(contents);
  }

  /// Reviews replacing [installed] with [candidate]. [installedPresent] says
  /// the plugin's directory exists: one whose manifest cannot be read is an
  /// unknown installed plugin, not a removed one, so its secrets are not
  /// cleared without a choice.
  Future<_SecureSettingsPlan> _reviewReplacement({
    required PluginManifest? installed,
    required bool installedPresent,
    required PluginManifest candidate,
    required String? installedCode,
    required String? candidateCode,
    required bool sourceChanged,
    required PluginReplacementApprover? approve,
  }) async {
    final unknown = installed == null && installedPresent;
    final legacyKeys = unknown
        ? null
        : installed == null
        ? _secureSettingKeys(candidate)
        : const <String>{};
    final held = await _heldSecureSettings(candidate.id, installed, legacyKeys);
    if (installed == null && !installedPresent) {
      if (held.isNotEmpty) {
        _log.warning(
          'Clearing secure settings left behind by a removed ${candidate.id}',
        );
      }
      return (
        keep: false,
        replacement: null,
        decision: null,
        legacyKeys: legacyKeys,
      );
    }
    final replacement = PluginReplacement(
      installed: installed ?? candidate,
      candidate: candidate,
      addedPermissions: addedPluginPermissions(installed, candidate),
      codeChanged: installed == null || installedCode != candidateCode,
      sourceChanged: sourceChanged,
      holdsSecureSettings: held.isNotEmpty,
      dropsSecureSettings: !_keepsSecureSettings(candidate, held),
      requiresSettingsReset: unknown,
    );
    final changesPrincipal = replacement.codeChanged || sourceChanged;
    if (!replacement.needsReview) {
      return (
        keep: changesPrincipal ? null : true,
        replacement: replacement,
        decision: null,
        legacyKeys: legacyKeys,
      );
    }

    final decision = await approve?.call(replacement);
    if (decision == null || !decision.approves(replacement)) {
      _log.warning(
        'Replacement of ${candidate.id} refused without approval '
        '(added permissions: ${replacement.addedPermissions}, secure '
        'settings handed over: ${replacement.handsOverSecureSettings})',
      );
      throw PluginReplacementApprovalRequiredException(replacement);
    }
    if (!changesPrincipal && !replacement.dropsSecureSettings) {
      return (
        keep: true,
        replacement: replacement,
        decision: decision,
        legacyKeys: legacyKeys,
      );
    }
    final keep = unknown ? false : decision.keepSecureSettings;
    if (keep == null &&
        (await _heldSecureSettings(
          candidate.id,
          installed,
          legacyKeys,
        )).isNotEmpty) {
      return _reviewReplacement(
        installed: installed,
        installedPresent: installedPresent,
        candidate: candidate,
        installedCode: installedCode,
        candidateCode: candidateCode,
        sourceChanged: sourceChanged,
        approve: approve,
      );
    }
    if (keep == false && replacement.holdsSecureSettings) {
      _log.warning(
        'Replacement of ${candidate.id} changes its code or source; clearing '
        'its stored secure settings',
      );
    }
    return (
      keep: keep,
      replacement: replacement,
      decision: decision,
      legacyKeys: legacyKeys,
    );
  }

  /// Whether loading [candidate] keeps every secret in [held]: each is still
  /// a secure setting whose type accepts the stored value.
  bool _keepsSecureSettings(
    PluginManifest candidate,
    Map<String, dynamic> held,
  ) => mapEquals(_keptSecureSettings(candidate, held), held);

  /// The secrets in [held] that loading [candidate] keeps.
  Map<String, dynamic> _keptSecureSettings(
    PluginManifest candidate,
    Map<String, dynamic> held,
  ) {
    final secureKeys = _secureSettingKeys(candidate);
    return _reconcileSecureSettings(candidate, {
      for (final entry in held.entries)
        if (secureKeys.contains(entry.key)) entry.key: entry.value,
    });
  }

  static void _writeProvenance(File file, PluginSource source) =>
      file.writeAsStringSync(jsonEncode(source.toJson()));

  static PluginSource? _sourceOnDisk(Directory pluginDir) {
    try {
      final text = _readText(
        File('${pluginDir.path}/$pluginSourceMetadataFileName'),
      );
      if (text == null) return null;
      return PluginSource.fromJson(jsonDecode(text) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static void _forgetLocalProvenance(Directory pluginDir) {
    final file = File('${pluginDir.path}/$pluginSourceMetadataFileName');
    try {
      final decoded = jsonDecode(_readText(file) ?? 'null');
      if (decoded is Map &&
          decoded['kind'] == PluginSourceKind.localSource.wireName) {
        file.deleteSync();
      }
    } catch (_) {}
  }

  /// The directory [pluginId] is installed in, after refusing any other
  /// directory the path would reach.
  ///
  /// On macOS, iOS and Windows the path resolves case-insensitively, with
  /// Unicode case folding and normalization (`ſ` reaches `s`) and Windows
  /// short names, so an id can open another plugin's directory. Only a
  /// directory listed under exactly this id, whose manifest (when readable)
  /// declares exactly this id, belongs to it. Every install and update path
  /// goes through here before it reviews or writes anything.
  Directory _pluginDirectory(String pluginId) {
    if (_isBackupName(pluginId)) {
      throw PluginPackageException(
        'Plugin id "$pluginId" is reserved for install backups',
      );
    }
    _ensureNoCaseVariant(pluginId);
    final dir = Directory('${_pluginsDir.path}/$pluginId');
    final listed =
        _pluginsDir.existsSync() &&
        _pluginsDir.listSync().any((e) => p.basename(e.path) == pluginId);
    if (dir.existsSync() &&
        (!listed || (_manifestIdOnDisk(dir) ?? pluginId) != pluginId)) {
      throw PluginPackageException(
        'The plugin directory for "$pluginId" belongs to another plugin; '
        'use that plugin\'s exact id',
      );
    }
    if (!listed &&
        !_availablePluginsCache.containsKey(pluginId) &&
        !_newPluginIdPattern.hasMatch(pluginId)) {
      throw PluginPackageException(
        'Plugin id "$pluginId" is not allowed: new plugin ids use only ASCII '
        'letters, digits, ".", "_" and "-"',
      );
    }
    return dir;
  }

  /// Where an install keeps the previous copy of [pluginId] until the new one
  /// has loaded. The leading dot keeps it out of the plugin id namespace, so no
  /// operation on another plugin can reach it.
  Directory _backupDirectory(String pluginId) =>
      Directory('${_pluginsDir.path}/.$pluginId$_backupSuffix');

  static bool _isBackupName(String name) =>
      name.startsWith('.') && name.toLowerCase().endsWith(_backupSuffix);

  /// Settles backups an interrupted install left behind: one whose plugin
  /// directory is missing is restored, any other is deleted. Older builds kept
  /// the backup at `<id>.previous`, a name a plugin can have, so such a
  /// directory counts as a backup only while its manifest declares `<id>`.
  void _settleBackups() {
    for (final dir in _pluginsDir.listSync().whereType<Directory>()) {
      final name = p.basename(dir.path);
      if (!name.endsWith(_backupSuffix)) continue;
      final legacyId = name.substring(0, name.length - _backupSuffix.length);
      final pluginId = legacyId.startsWith('.')
          ? legacyId.substring(1)
          : legacyId;
      if (!isSafePathComponent(pluginId) ||
          _manifestIdOnDisk(dir) != pluginId) {
        continue;
      }
      try {
        final pluginDir = Directory('${_pluginsDir.path}/$pluginId');
        if (pluginDir.existsSync()) {
          dir.deleteSync(recursive: true);
        } else {
          dir.renameSync(pluginDir.path);
          _log.warning(
            'Restored plugin $pluginId after an interrupted install',
          );
        }
      } catch (e) {
        _log.warning('Failed to settle plugin backup $name', e);
      }
    }
  }

  static Object? _manifestIdOnDisk(Directory pluginDir) {
    try {
      final decoded = jsonDecode(
        _readText(File('${pluginDir.path}/manifest.json')) ?? 'null',
      );
      return decoded is Map ? decoded['id'] : null;
    } catch (_) {
      return null;
    }
  }

  void _ensureNoCaseVariant(String pluginId) {
    final key = pluginId.toLowerCase();
    final names = {
      ..._availablePluginsCache.keys,
      if (_pluginsDir.existsSync())
        for (final dir in _pluginsDir.listSync().whereType<Directory>())
          p.basename(dir.path),
    };
    for (final name in names) {
      if (name != pluginId && name.toLowerCase() == key) {
        throw PluginPackageException(
          'Plugin id "$pluginId" differs from the installed "$name" only in '
          'letter case; remove "$name" first or use its exact id',
        );
      }
    }
  }

  bool requiresManualRecovery(String pluginId) {
    if (!_initialized || !isSafePathComponent(pluginId)) return false;
    if (_blockedPlugins.containsKey(pluginId)) return false;
    final dir = Directory('${_pluginsDir.path}/$pluginId');
    if (!dir.existsSync()) return false;
    try {
      final text = _readText(File('${dir.path}/manifest.json'));
      if (text == null) return true;
      final manifestJson = jsonDecode(text) as Map<String, dynamic>;
      final header = readPluginManifestHeader(manifestJson);
      final compatibility = evaluatePluginCompatibility(
        minDecaidVersion: header.minDecaidVersion,
        hostVersion: hostVersion,
        pluginId: header.id,
      );
      if (!compatibility.compatible) return false;
      PluginManifest.fromJson(manifestJson);
      return false;
    } catch (_) {
      return true;
    }
  }

  PluginManifest? _manifestOnDisk(Directory pluginDir) {
    try {
      final text = _readText(File('${pluginDir.path}/manifest.json'));
      if (text == null) return null;
      final manifestJson = jsonDecode(text) as Map<String, dynamic>;
      final header = readPluginManifestHeader(manifestJson);
      final compatibility = evaluatePluginCompatibility(
        minDecaidVersion: header.minDecaidVersion,
        hostVersion: hostVersion,
        pluginId: header.id,
      );
      if (!compatibility.compatible) return null;
      return PluginManifest.fromJson(manifestJson);
    } catch (_) {
      return null;
    }
  }

  bool _isBlockedInstallationOnDisk(Directory pluginDir) {
    try {
      final text = _readText(File('${pluginDir.path}/manifest.json'));
      if (text == null) return false;
      final manifestJson = jsonDecode(text) as Map<String, dynamic>;
      final header = readPluginManifestHeader(manifestJson);
      return !evaluatePluginCompatibility(
        minDecaidVersion: header.minDecaidVersion,
        hostVersion: hostVersion,
        pluginId: header.id,
      ).compatible;
    } catch (_) {
      return false;
    }
  }

  /// Swaps in [manifest] under the settings lock and captures the settings it
  /// found there, for a rollback if the new code then fails to load. A
  /// replacement that [changesPrincipal] - new code from another source -
  /// loses the plugin's remembered account consent.
  ///
  /// The secrets stored at this moment are the ones the plan applies to. Keep
  /// hands over those [manifest] still declares as secure settings of a
  /// matching type and deletes the rest here, so the decision hears of every
  /// deletion. A replacement that would delete one without an explicit
  /// keep/clear choice is refused.
  Future<void> _cutOver(
    PluginManifest manifest, {
    required void Function(_PersistedSettings) capture,
    required _SecureSettingsPlan secureSettings,
    required bool changesPrincipal,
    required bool blockedInstallation,
    required Future<void> Function() install,
  }) => _withPluginSettingsLock(manifest.id, () async {
    final id = manifest.id;
    final secure = await _readSecureSettings(id);
    final ordinary = _readOrdinarySettings(id);
    final legacyKeys = secureSettings.legacyKeys;
    final present = {
      for (final entry in ordinary.entries)
        if (legacyKeys == null || legacyKeys.contains(entry.key))
          entry.key: entry.value,
      ...secure,
    };
    final keep = secureSettings.keep;
    final kept = keep == true
        ? _keptSecureSettings(manifest, present)
        : const <String, dynamic>{};
    final deletes = !mapEquals(kept, present);
    final chosen = secureSettings.decision?.keepSecureSettings != null;
    if (deletes && keep != false && (keep == null || !chosen)) {
      throw PluginReplacementApprovalRequiredException(
        secureSettings.replacement!.holdingSecureSettings(
          drops: keep == true ? true : null,
        ),
      );
    }
    final removed = present.keys.where((key) => !kept.containsKey(key)).toList()
      ..sort();
    if (changesPrincipal) await _accountConsentStore?.forget('plugin:$id');
    final replacement = secureSettings.replacement;
    final granted = machineControlGranted(id);
    final knownInstallation =
        replacement != null && !replacement.requiresSettingsReset;
    capture((
      ordinary: ordinary,
      secure: secure,
      removed: removed,
      credentialScope: _readCredentialScope(id),
      machineControl: granted && knownInstallation,
      rollbackMachineControl:
          granted && (knownInstallation || blockedInstallation),
    ));
    if (granted &&
        (replacement == null ||
            replacement.codeChanged ||
            replacement.sourceChanged)) {
      await _prefs.remove(_machineControlKey(id));
    }
    if (deletes) {
      await _writeSecureSettings(id, kept);
      final remaining = {
        for (final entry in ordinary.entries)
          if (legacyKeys != null && !legacyKeys.contains(entry.key))
            entry.key: entry.value,
      };
      if (remaining.length != ordinary.length) {
        await _writeOrdinarySettings(id, remaining);
      }
    }
    await install();
    _availablePluginsCache[id] = manifest;
    _blockedPlugins.remove(id);
    _blockedBundleUpdates.remove(id);
  });

  void _refreshBlockedBundleUpdate(
    String pluginId,
    PluginManifest manifest,
    PluginBlockedBundleUpdate? previous,
  ) {
    if (previous == null) return;
    if (!shouldReplaceBundledPlugin(
      previous.bundledVersion,
      manifest.version,
    )) {
      return;
    }
    _blockedBundleUpdates[pluginId] = PluginBlockedBundleUpdate(
      pluginId: previous.pluginId,
      installedVersion: manifest.version,
      bundledVersion: previous.bundledVersion,
      minDecaidVersion: previous.minDecaidVersion,
      hostVersion: previous.hostVersion,
      message: previous.message,
    );
  }

  static String? _readText(File file) =>
      file.existsSync() ? file.readAsStringSync() : null;

  void _ensureNotDowngrade(PluginManifest manifest) {
    final installedVersion =
        _availablePluginsCache[manifest.id]?.version ??
        _blockedPlugins[manifest.id]?.version;
    if (installedVersion == null) return;
    if (comparePluginVersions(manifest.version, installedVersion) >= 0) {
      return;
    }
    throw PluginDowngradeException(
      'Plugin ${manifest.id} $installedVersion is installed; '
      'remove it before installing ${manifest.version}',
    );
  }

  Future<void> removePlugin(String pluginId) =>
      _withLifecycleAdmission(() => _removePlugin(pluginId));

  Future<void> _removePlugin(String pluginId) async {
    if (!isSafePathComponent(pluginId)) {
      throw FormatException(
        'Unsafe plugin id "$pluginId": must be a single safe path component',
      );
    }

    await _withPluginMutationLock(pluginId, () async {
      _ensureActive();
      if (isPluginLoaded(pluginId)) {
        await _unloadPlugin(pluginId);
      } else {
        await pluginManager.unloadPlugin(pluginId);
      }
      await _removePluginState(pluginId);
    });
  }

  Future<void> _removePluginState(String pluginId) async {
    await _withPluginSettingsLock(pluginId, () async {
      await _accountConsentStore?.forget('plugin:$pluginId');
      await _deleteSecureSettings(pluginId);
      await _prefs.remove('plugin.settings.$pluginId');
      await _prefs.remove(_credentialScopeKey(pluginId));
      await _prefs.remove('plugin.autoload.$pluginId');
      await _prefs.remove(_machineControlKey(pluginId));
      await _prefs.remove(_loadFailureKey(pluginId));
      if (_prefs.getString(_loadingPluginKey) == pluginId) {
        await _prefs.remove(_loadingPluginKey);
      }

      final pluginDir = Directory('${_pluginsDir.path}/$pluginId');
      if (pluginDir.existsSync()) {
        await pluginDir.delete(recursive: true);
        _log.info('Plugin removed: $pluginId');
      }
      _availablePluginsCache.remove(pluginId);
      _blockedPlugins.remove(pluginId);
      _blockedBundleUpdates.remove(pluginId);
    });
  }

  Future<void> loadPlugin(String pluginId) => _withLifecycleAdmission(() {
    _ensureActive();
    return _withPluginMutationLock(pluginId, () => _queuedLoad(pluginId));
  });

  Future<void> _queuedLoad(
    String pluginId, {
    RestorationLease? restorationLease,
    bool restrictedRestoreGeneration = false,
  }) {
    _ensureActive();
    final load = _pluginLoadQueue.then(
      (_) => _loadPlugin(
        pluginId,
        restorationLease: restorationLease,
        restrictedRestoreGeneration: restrictedRestoreGeneration,
      ),
    );
    _pluginLoadQueue = load.then<void>((_) {}, onError: (_, _) {});
    return load;
  }

  Future<void> _loadPlugin(
    String pluginId, {
    RestorationLease? restorationLease,
    bool restrictedRestoreGeneration = false,
  }) async {
    _ensureActive();
    if (_loadSuppressed.contains(pluginId)) {
      throw Exception('Loading $pluginId is suppressed for this session');
    }
    final blocked = _blockedPlugins[pluginId];
    if (blocked != null) {
      throw PluginIncompatibleException(
        pluginId: pluginId,
        minDecaidVersion: blocked.minDecaidVersion,
        hostVersion: blocked.hostVersion,
      );
    }
    if (!_availablePluginsCache.containsKey(pluginId)) {
      throw Exception('Plugin not found: $pluginId');
    }

    final manifest = _availablePluginsCache[pluginId]!;
    final pluginDir = Directory('${_pluginsDir.path}/$pluginId');
    await _checkManifestCompatibilityBeforeLoad(pluginId, pluginDir);

    await _prefs.setString(_loadingPluginKey, pluginId);
    try {
      final pluginFile = File('${pluginDir.path}/plugin.js');
      if (!pluginFile.existsSync()) {
        throw Exception('plugin.js not found for plugin: $pluginId');
      }

      final jsCode = await pluginFile.readAsString();
      final settings = await _pluginSettingsForLoad(pluginId);

      await pluginManager
          .loadPlugin(
            id: pluginId,
            manifest: manifest,
            jsCode: jsCode,
            settings: settings,
            restorationLease: restorationLease,
            restrictedRestoreGeneration: restrictedRestoreGeneration,
          )
          .timeout(_loadTimeout);
    } catch (_) {
      await _prefs.remove(_loadingPluginKey);
      await _recordLoadFailure(pluginId);
      rethrow;
    }

    await _prefs.remove(_loadingPluginKey);
    await _prefs.remove(_loadFailureKey(pluginId));
    _log.info('Plugin loaded: $pluginId');
  }

  Future<void> _checkManifestCompatibilityBeforeLoad(
    String pluginId,
    Directory pluginDir,
  ) async {
    final manifestFile = File('${pluginDir.path}/manifest.json');
    if (!manifestFile.existsSync()) {
      throw FormatException(
        'Invalid plugin manifest for $pluginId: manifest.json is missing',
      );
    }
    final Map<String, dynamic> manifestJson;
    try {
      manifestJson =
          jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
    } catch (e) {
      throw FormatException('Invalid plugin manifest for $pluginId: $e');
    }
    final PluginManifestHeader header;
    try {
      header = readPluginManifestHeader(manifestJson);
    } on FormatException catch (e) {
      throw FormatException(
        'Invalid plugin manifest for $pluginId: ${e.message}',
      );
    }
    final compatibility = evaluatePluginCompatibility(
      minDecaidVersion: header.minDecaidVersion,
      hostVersion: hostVersion,
      pluginId: pluginId,
    );
    if (compatibility.compatible) return;
    final blocked = PluginBlockedHeader(
      id: pluginId,
      name: header.name,
      author: header.author,
      description: header.description,
      version: header.version,
      apiVersion: header.apiVersion,
      minDecaidVersion: compatibility.minDecaidVersion!,
      hostVersion: hostVersion,
      message: compatibility.message!,
    );
    _blockedPlugins[pluginId] = blocked;
    _availablePluginsCache.remove(pluginId);
    _log.warning('Plugin $pluginId blocked: ${blocked.message}');
    throw PluginIncompatibleException(
      pluginId: pluginId,
      minDecaidVersion: blocked.minDecaidVersion,
      hostVersion: hostVersion,
    );
  }

  Future<void> unloadPlugin(String pluginId) => _withLifecycleAdmission(() {
    _ensureActive();
    return _withPluginMutationLock(pluginId, () => _unloadPlugin(pluginId));
  });

  Future<void> _unloadPlugin(
    String pluginId, {
    bool preserveNotifications = false,
    RestorationLease? restorationLease,
  }) async {
    _ensureActive();
    await pluginManager.unloadPlugin(
      pluginId,
      preserveNotifications: preserveNotifications,
      restorationLease: restorationLease,
    );
    _log.info('Plugin unloaded: $pluginId');
  }

  Future<void> reloadPlugin(String pluginId) =>
      _withLifecycleAdmission(() async {
        _ensureActive();
        return _withPluginMutationLock(pluginId, () async {
          if (!isPluginLoaded(pluginId)) {
            throw Exception('Plugin not loaded: $pluginId');
          }
          await _reloadPluginLocked(pluginId);
        });
      });

  Future<void> _reloadPluginIfLoaded(String pluginId) async {
    return _withPluginMutationLock(pluginId, () async {
      if (!isPluginLoaded(pluginId)) return;
      await _reloadPluginLocked(pluginId);
    });
  }

  Future<void> _reloadPluginLocked(
    String pluginId, {
    RestorationLease? restorationLease,
  }) async {
    _log.info('Reloading plugin: $pluginId');
    await _unloadPlugin(
      pluginId,
      preserveNotifications: true,
      restorationLease: restorationLease,
    );
    await _queuedLoad(pluginId, restorationLease: restorationLease);
    _log.info('Plugin reloaded: $pluginId');
  }

  Future<void> setPluginAutoLoad(String pluginId, bool enabled) =>
      _withLifecycleAdmission(() {
        _ensureActive();
        return _withPluginMutationLock(
          pluginId,
          () => _setPluginAutoLoad(pluginId, enabled),
        );
      });

  Future<void> _setPluginAutoLoad(String pluginId, bool enabled) async {
    _ensureActive();
    if (enabled) {
      await _prefs.remove(_loadFailureKey(pluginId));
      if (_prefs.getString(_loadingPluginKey) == pluginId) {
        await _prefs.remove(_loadingPluginKey);
      }
    }
    await _prefs.setBool('plugin.autoload.$pluginId', enabled);
  }

  Future<void> enablePlugin(String pluginId) => _withLifecycleAdmission(() {
    _ensureActive();
    return _withPluginMutationLock(pluginId, () async {
      _ensureActive();
      final previousAutoLoad = _prefs.getBool('plugin.autoload.$pluginId');
      await _setPluginAutoLoad(pluginId, true);
      if (isPluginLoaded(pluginId)) return;
      try {
        await _queuedLoad(pluginId);
      } catch (_) {
        if (_prefs.getBool('plugin.autoload.$pluginId') ?? false) {
          if (previousAutoLoad == null) {
            await _prefs.remove('plugin.autoload.$pluginId');
          } else {
            await _prefs.setBool('plugin.autoload.$pluginId', previousAutoLoad);
          }
        }
        rethrow;
      }
    });
  });

  Future<void> disablePlugin(String pluginId) => _withLifecycleAdmission(() {
    _ensureActive();
    return _withPluginMutationLock(pluginId, () async {
      _ensureActive();
      if (isPluginLoaded(pluginId)) {
        await _unloadPlugin(pluginId);
      } else {
        await pluginManager.unloadPlugin(pluginId);
      }
      await _setPluginAutoLoad(pluginId, false);
    });
  });

  Future<bool> shouldAutoLoad(String pluginId) async {
    return _prefs.getBool('plugin.autoload.$pluginId') ?? false;
  }

  Future<Map<String, dynamic>> pluginSettings(String pluginId) =>
      _withPluginSettingsLock(pluginId, () async {
        final manifest = _availablePluginsCache[pluginId];
        if (manifest == null) return {};

        final stored = await _storedSettings(manifest);
        return {
          ...stored.ordinary,
          for (final key in _secureSettingKeys(manifest))
            key: {'isSet': stored.secure.containsKey(key)},
        };
      });

  Future<bool> hasStoredSecureSettings(String pluginId) async =>
      (await _heldSecureSettings(
        pluginId,
        _availablePluginsCache[pluginId],
      )).isNotEmpty;

  /// The secrets stored for [pluginId], after migrating plaintext ones
  /// [manifest] declares secure. Plaintext values under [legacyKeys] count
  /// too, for a plugin whose installed manifest is unknown.
  Future<Map<String, dynamic>> _heldSecureSettings(
    String pluginId,
    PluginManifest? manifest, [
    Set<String>? legacyKeys = const {},
  ]) => _withPluginSettingsLock(pluginId, () async {
    if (manifest != null) await _storedSettings(manifest);
    return {
      for (final entry in _readOrdinarySettings(pluginId).entries)
        if (legacyKeys == null || legacyKeys.contains(entry.key))
          entry.key: entry.value,
      ...await _readSecureSettings(pluginId),
    };
  });

  Future<void> savePluginSettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) => _withLifecycleAdmission(() => _savePluginSettings(pluginId, settings));

  Future<void> _savePluginSettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) async {
    final requestedFor = _availablePluginsCache[pluginId];
    await _withPluginSettingsLock(pluginId, () async {
      _ensureActive();
      final manifest = _availablePluginsCache[pluginId];
      if (manifest == null) {
        throw Exception('Plugin not found: $pluginId');
      }
      if (!identical(manifest, requestedFor)) {
        throw PluginSettingsValidationException(
          'Plugin $pluginId was replaced while saving; review its settings',
        );
      }

      _validateSettings(manifest, settings);
      final stored = await _storedSettings(manifest);
      final secureKeys = _secureSettingKeys(manifest);
      final ordinaryPatch = Map.fromEntries(
        settings.entries.where((entry) => !secureKeys.contains(entry.key)),
      );
      var secure = stored.secure;
      var credentialScopeChanged = false;
      final scopeKey = manifest.credentialScope;
      if (scopeKey != null && ordinaryPatch.containsKey(scopeKey)) {
        final previousScope = _effectiveCredentialScope(
          manifest,
          stored.ordinary,
        );
        final nextOrdinary = {...stored.ordinary, ...ordinaryPatch};
        if (ordinaryPatch[scopeKey] == null) nextOrdinary.remove(scopeKey);
        final nextScope = _effectiveCredentialScope(manifest, nextOrdinary);
        if (previousScope != nextScope) {
          secure = {};
          credentialScopeChanged = true;
        }
      }
      for (final entry in settings.entries.where(
        (entry) => secureKeys.contains(entry.key),
      )) {
        if (_isSecureState(entry.value)) continue;
        secure = entry.value == null
            ? Map.fromEntries(
                secure.entries.where((current) => current.key != entry.key),
              )
            : {...secure, entry.key: entry.value};
      }

      final mergedOrdinary = {...stored.ordinary, ...ordinaryPatch};
      for (final entry in ordinaryPatch.entries) {
        if (entry.value == null) mergedOrdinary.remove(entry.key);
      }
      if (credentialScopeChanged) {
        for (final key in _credentialUsernameKeys(manifest)) {
          mergedOrdinary.remove(key);
          final replacement = settings[key];
          if (replacement is String && replacement.isNotEmpty) {
            mergedOrdinary[key] = replacement;
          }
        }
      }

      final nextScope = scopeKey == null
          ? null
          : _effectiveCredentialScope(manifest, mergedOrdinary);
      if (credentialScopeChanged) {
        // The credential store and preferences have no common transaction.
        // Clear first so a failed scope write cannot leave a secret bound to A.
        await _writeSecureSettings(pluginId, {});
        await _writeCredentialScope(pluginId, nextScope);
        await _writeOrdinarySettings(pluginId, mergedOrdinary);
        try {
          await _writeSecureSettings(pluginId, secure);
        } catch (_) {
          try {
            await _writeSecureSettings(pluginId, {});
          } catch (cleanupError) {
            _log.severe(
              'Failed to clear credentials after scope rotation failure',
              cleanupError,
            );
          }
          rethrow;
        }
      } else {
        await _writeSecureSettings(pluginId, secure);
        if (scopeKey != null) await _writeCredentialScope(pluginId, nextScope);
        await _writeOrdinarySettings(pluginId, mergedOrdinary);
      }

      _log.fine('Settings saved for plugin: $pluginId');
    });

    // Reload only after the settings lock above is released: the load path
    // re-reads settings under that same lock. The reload-if-loaded decision
    // and the reload itself are one serialized mutation operation, so a
    // concurrent unload cannot fail the save after the settings were
    // persisted.
    await _reloadPluginIfLoaded(pluginId);
  }

  List<PluginManifest> get availablePlugins {
    return _availablePluginsCache.values.toList();
  }

  List<PluginBlockedHeader> get blockedPlugins {
    return _blockedPlugins.values.toList();
  }

  PluginBlockedHeader? blockedPluginHeader(String pluginId) {
    return _blockedPlugins[pluginId];
  }

  bool isPluginBlocked(String pluginId) =>
      _blockedPlugins.containsKey(pluginId);

  List<PluginBlockedBundleUpdate> get blockedBundleUpdates {
    return _blockedBundleUpdates.values.toList();
  }

  PluginBlockedBundleUpdate? blockedBundleUpdate(String pluginId) {
    return _blockedBundleUpdates[pluginId];
  }

  PluginManifest? getPluginManifest(String pluginId) {
    return _availablePluginsCache[pluginId];
  }

  bool isPluginLoaded(String pluginId) {
    return pluginManager.loadedPlugins.any(
      (plugin) => plugin.pluginId == pluginId,
    );
  }

  Future<T> runStorageMaintenance<T>(
    Set<String> pluginIds,
    Future<T> Function() action, {
    Future<bool> Function(String pluginId)? reloadEligibility,
    Future<bool> Function()? safetyCheck,
    Future<bool> Function()? preRetirementRevalidation,
    void Function(T value)? onActionCommitted,
    RestorationLease? restorationLease,
  }) {
    RestorationLease? ownedLease;
    if (restorationLease == null) {
      final result = admission.tryAcquireRestoration();
      if (result.isRefused) {
        return Future.error(
          const StorageOperationException(StorageErrorCode.maintenance),
        );
      }
      ownedLease = result.value;
    } else if (!admission.ownsRestorationLease(restorationLease) ||
        !admission.isRestoring) {
      return Future.error(
        const StorageOperationException(StorageErrorCode.maintenance),
      );
    }
    final ids = pluginIds.toList()..sort();
    Future<T> locked(int index) {
      if (index == ids.length) {
        return _runStorageMaintenance(
          ids,
          action,
          restorationLease: restorationLease ?? ownedLease,
          reloadEligibility: reloadEligibility,
          safetyCheck: safetyCheck,
          preRetirementRevalidation: preRetirementRevalidation,
          onActionCommitted: onActionCommitted,
        );
      }
      return _withPluginMutationLock(ids[index], () => locked(index + 1));
    }

    return locked(0).whenComplete(() {
      if (ownedLease != null) admission.release(ownedLease);
    });
  }

  Future<T> _runStorageMaintenance<T>(
    List<String> pluginIds,
    Future<T> Function() action, {
    required RestorationLease? restorationLease,
    Future<bool> Function(String pluginId)? reloadEligibility,
    Future<bool> Function()? safetyCheck,
    Future<bool> Function()? preRetirementRevalidation,
    void Function(T value)? onActionCommitted,
  }) async {
    _ensureActive();
    final previouslyRunning = [
      for (final id in pluginIds)
        if (isPluginLoaded(id)) id,
    ]..sort();

    Object? failure;
    StackTrace? failureStack;
    T? value;
    var completed = false;
    final retiredPluginIds = <String>[];
    try {
      if (safetyCheck != null && !await safetyCheck()) {
        throw const StorageOperationException(StorageErrorCode.maintenance);
      }
      for (final id in previouslyRunning) {
        if (preRetirementRevalidation != null &&
            !await preRetirementRevalidation()) {
          throw const StorageOperationException(StorageErrorCode.maintenance);
        }
        await _unloadPlugin(
          id,
          preserveNotifications: true,
          restorationLease: restorationLease,
        );
        retiredPluginIds.add(id);
      }
      if (safetyCheck != null && !await safetyCheck()) {
        throw const StorageOperationException(StorageErrorCode.maintenance);
      }
      value = await action();
      completed = true;
      onActionCommitted?.call(value as T);
    } catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    } finally {
      if (retiredPluginIds.isNotEmpty) {
        for (final id in retiredPluginIds) {
          final manifest = _availablePluginsCache[id];
          final eligible =
              _lifecycle == PluginLoaderLifecycle.active &&
              manifest != null &&
              manifest.permissions.contains(PluginPermissions.pluginStorage) &&
              !_loadSuppressed.contains(id) &&
              (reloadEligibility == null || await reloadEligibility(id));
          if (!eligible) {
            failure ??= StateError(
              'Plugin $id is no longer eligible for storage maintenance reload',
            );
            failureStack ??= StackTrace.current;
            continue;
          }
          try {
            await _queuedLoad(
              id,
              restorationLease: restorationLease,
              restrictedRestoreGeneration: true,
            );
          } catch (error, stackTrace) {
            failure ??= error;
            failureStack ??= stackTrace;
          }
        }
      }
    }
    final maintenanceFailure = failure;
    if (maintenanceFailure != null) {
      Error.throwWithStackTrace(maintenanceFailure, failureStack!);
    }
    if (!completed) throw StateError('Storage maintenance did not complete');
    return value as T;
  }

  String getPluginDirectory(String pluginId) {
    if (!isSafePathComponent(pluginId)) {
      throw FormatException(
        'Unsafe plugin id "$pluginId": must be a single safe path component',
      );
    }
    if (!_availablePluginsCache.containsKey(pluginId) &&
        !_blockedPlugins.containsKey(pluginId)) {
      throw Exception('Plugin not found: $pluginId');
    }
    return '${_pluginsDir.path}/$pluginId';
  }

  Future<bool> isPluginBundled(String pluginId) async {
    final bundledPlugins = await _getBundledPluginPaths();
    for (final pluginPath in bundledPlugins) {
      final pluginName = pluginPath.split('/').last;
      if (pluginName == pluginId) {
        return true;
      }
    }
    return false;
  }

  List<PluginRuntime> get loadedPlugins {
    return pluginManager.loadedPlugins;
  }

  String _machineControlKey(String pluginId) =>
      'plugin.machineControl.$pluginId';

  /// Whether the user allowed [pluginId] to write the host's machine routes
  /// through `fetch`.
  bool machineControlGranted(String pluginId) =>
      _initialized && (_prefs.getBool(_machineControlKey(pluginId)) ?? false);

  /// Records the user's machine-control decision for [pluginId]. Only the
  /// native Plugins screen grants; the REST route only revokes, and plugins
  /// cannot call either.
  Future<void> setMachineControlGrant(
    String pluginId,
    bool granted,
  ) => _withLifecycleAdmission(() {
    final reviewed = _availablePluginsCache[pluginId];
    return _withPluginMutationLock(
      pluginId,
      () => _withPluginSettingsLock(pluginId, () async {
        _ensureActive();
        final installed = _availablePluginsCache[pluginId];
        if (installed == null) {
          throw Exception('Plugin not found: $pluginId');
        }
        if (granted) {
          if (!identical(reviewed, installed)) {
            throw StateError('Plugin changed. Review machine control again.');
          }
          await _prefs.setBool(_machineControlKey(pluginId), true);
          await pluginManager.notifications.removeSource(
            NotificationNamespace.plugin,
            pluginId,
            machineControlNoticeId,
          );
        } else {
          await _prefs.remove(_machineControlKey(pluginId));
        }
        _log.info(
          'Machine control ${granted ? 'granted to' : 'revoked from'} $pluginId',
        );
      }),
    );
  });

  String _loadFailureKey(String pluginId) =>
      'plugin.watchdog.loadFailures.$pluginId';

  String _settingsKey(String pluginId) => 'plugin.settings.$pluginId';

  String _secureSettingsKey(String pluginId) =>
      'plugin.settings.secure.$pluginId';

  String _credentialScopeKey(String pluginId) =>
      'plugin.settings.credential-scope.$pluginId';

  Future<T> _withPluginSettingsLock<T>(
    String pluginId,
    Future<T> Function() action,
  ) => _withLock(_pluginSettingsLocks, pluginId, action);

  /// Runs [action] once no install, update or removal of [pluginId] is in
  /// progress, and holds them off until it finishes. [action] must not start
  /// one of them itself.
  Future<T> withPluginMutationLock<T>(
    String pluginId,
    Future<T> Function() action,
  ) => _withPluginMutationLock(pluginId, action);

  Future<T> _withPluginMutationLock<T>(
    String pluginId,
    Future<T> Function() action,
  ) => _withLock(_pluginMutationLocks, pluginId, action);

  Future<T> _withLock<T>(
    Map<String, Future<void>> locks,
    String pluginId,
    Future<T> Function() action,
  ) {
    final key = pluginId.toLowerCase();
    final previous = locks[key] ?? Future<void>.value();
    final next = Completer<void>();
    locks[key] = next.future;
    return previous.then((_) => action()).whenComplete(() {
      next.complete();
      if (identical(locks[key], next.future)) {
        locks.remove(key);
      }
    });
  }

  Set<String> _secureSettingKeys(PluginManifest manifest) => {
    for (final entry in manifest.settings.entries)
      if (entry.value is Map && entry.value['secure'] == true) entry.key,
  };

  Set<String> _credentialUsernameKeys(PluginManifest manifest) => {
    for (final entry in manifest.settings.entries)
      if (entry.value is Map &&
          entry.value['secure'] != true &&
          entry.key.toLowerCase() == 'username')
        entry.key,
  };

  String? _effectiveCredentialScope(
    PluginManifest manifest,
    Map<String, dynamic> ordinary,
  ) {
    final key = manifest.credentialScope;
    if (key == null) return null;
    final schema = manifest.settings[key];
    if (schema is! Map ||
        schema['type'] != 'string' ||
        schema['secure'] == true) {
      throw PluginSettingsValidationException(
        'credentialScope "$key" must reference an ordinary string setting',
      );
    }
    final value = ordinary[key] ?? schema['default'];
    if (value == null) return null;
    if (value is! String) {
      throw PluginSettingsValidationException(
        'Setting "$key" must be a URL string',
      );
    }
    return _canonicalizeCredentialScope(value, key: key);
  }

  String _canonicalizeCredentialScope(String value, {required String key}) {
    if (value != value.trim() ||
        value.contains(RegExp(r'\s')) ||
        value.contains('\\')) {
      throw PluginSettingsValidationException(
        'Setting "$key" must be a valid http or https URL',
      );
    }
    if (RegExp(
      r'/(?:\.|%2e){1,2}(?:/|[?#]|$)',
      caseSensitive: false,
    ).hasMatch(value)) {
      throw PluginSettingsValidationException(
        'Setting "$key" cannot contain dot path segments',
      );
    }
    late final Uri uri;
    try {
      uri = Uri.parse(value.trim());
    } catch (_) {
      throw PluginSettingsValidationException(
        'Setting "$key" must be a valid http or https URL',
      );
    }
    final scheme = uri.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
      throw PluginSettingsValidationException(
        'Setting "$key" must be a valid http or https URL',
      );
    }
    if (uri.port < 1 || uri.port > 65535) {
      throw PluginSettingsValidationException(
        'Setting "$key" has an invalid port',
      );
    }
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
      throw PluginSettingsValidationException(
        'Setting "$key" cannot contain credentials, a query, or a fragment',
      );
    }
    if (uri.pathSegments.contains('.') || uri.pathSegments.contains('..')) {
      throw PluginSettingsValidationException(
        'Setting "$key" cannot contain dot path segments',
      );
    }
    final port =
        (scheme == 'http' && uri.port == 80) ||
            (scheme == 'https' && uri.port == 443) ||
            uri.port == 0
        ? null
        : uri.port;
    var path = uri.path;
    while (path.isNotEmpty && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    var canonical = Uri(
      scheme: scheme,
      host: uri.host.toLowerCase(),
      port: port,
      path: path,
    ).toString();
    if (path.isEmpty && canonical.endsWith('/')) {
      canonical = canonical.substring(0, canonical.length - 1);
    }
    return canonical;
  }

  Future<void> _writeCredentialScope(String pluginId, String? scope) async {
    final writer = _credentialScopeWriter;
    if (writer != null) {
      if (!await writer(pluginId, scope)) {
        throw StateError('Failed to save credential scope for $pluginId');
      }
      return;
    }
    final key = _credentialScopeKey(pluginId);
    if (scope == null) {
      await _prefs.remove(key);
      return;
    }
    final saved = await _prefs.setString(key, scope);
    if (!saved) {
      throw StateError('Failed to save credential scope for $pluginId');
    }
  }

  String? _readCredentialScope(String pluginId) =>
      _prefs.getString(_credentialScopeKey(pluginId));

  bool _isSecureState(dynamic value) =>
      value is Map && value.length == 1 && value['isSet'] is bool;

  Future<Map<String, dynamic>> _pluginSettingsForLoad(String pluginId) =>
      _withPluginSettingsLock(pluginId, () async {
        final manifest = _availablePluginsCache[pluginId];
        if (manifest == null) {
          throw Exception('Plugin not found: $pluginId');
        }
        final stored = await _storedSettings(manifest);
        return {...stored.ordinary, ...stored.secure};
      });

  Future<({Map<String, dynamic> ordinary, Map<String, dynamic> secure})>
  _storedSettings(PluginManifest manifest) async {
    final secureKeys = _secureSettingKeys(manifest);
    final storedSecure = await _readSecureSettings(manifest.id);
    final secureBase = Map.fromEntries(
      storedSecure.entries.where((entry) => secureKeys.contains(entry.key)),
    );

    final storedOrdinary = _readOrdinarySettings(manifest.id);
    var ordinary = _reconcileOrdinarySettings(manifest, storedOrdinary);
    final scope = _effectiveCredentialScope(manifest, ordinary);
    final storedScope = _readCredentialScope(manifest.id);
    final scopeMismatch =
        manifest.credentialScope != null &&
        (storedScope == null
            ? scope != _effectiveCredentialScope(manifest, const {})
            : storedScope != scope);
    if (scopeMismatch) {
      secureBase.clear();
      ordinary = Map.fromEntries(
        ordinary.entries.where(
          (entry) =>
              !_credentialUsernameKeys(manifest).contains(entry.key) &&
              !secureKeys.contains(entry.key),
        ),
      );
    }
    final scopeKey = manifest.credentialScope;
    if (scopeKey != null && ordinary.containsKey(scopeKey)) {
      if (scope == null) {
        ordinary.remove(scopeKey);
      } else {
        ordinary[scopeKey] = scope;
      }
    }

    final legacySecure = scopeMismatch
        ? <String, dynamic>{}
        : Map.fromEntries(
            ordinary.entries.where((entry) => secureKeys.contains(entry.key)),
          );
    final secure = _reconcileSecureSettings(manifest, {
      ...legacySecure,
      ...secureBase,
    });
    final scopeChanged =
        manifest.credentialScope != null && storedScope != scope;

    if (legacySecure.isEmpty) {
      if (!mapEquals(storedSecure, secure)) {
        await _writeSecureSettings(manifest.id, secure);
      }
      if (!mapEquals(storedOrdinary, ordinary)) {
        await _writeOrdinarySettings(manifest.id, ordinary);
      }
      if (scopeChanged) await _writeCredentialScope(manifest.id, scope);
      return (ordinary: ordinary, secure: secure);
    }

    final migratedOrdinary = Map.fromEntries(
      ordinary.entries.where((entry) => !secureKeys.contains(entry.key)),
    );
    await _writeSecureSettings(manifest.id, secure);
    await _writeOrdinarySettings(manifest.id, migratedOrdinary);
    if (scopeChanged) await _writeCredentialScope(manifest.id, scope);
    return (ordinary: migratedOrdinary, secure: secure);
  }

  Map<String, dynamic> _reconcileOrdinarySettings(
    PluginManifest manifest,
    Map<String, dynamic> ordinary,
  ) {
    final manifestSettings = manifest.settings;
    final secureKeys = _secureSettingKeys(manifest);
    final reconciled = <String, dynamic>{};
    for (final entry in ordinary.entries) {
      if (secureKeys.contains(entry.key)) {
        reconciled[entry.key] = entry.value;
        continue;
      }
      final schema = manifestSettings[entry.key];
      if (schema == null) continue;
      final value = _reconciledPersistedValue(entry.key, schema, entry.value);
      if (value != null) reconciled[entry.key] = value;
    }
    return reconciled;
  }

  Map<String, dynamic> _reconcileSecureSettings(
    PluginManifest manifest,
    Map<String, dynamic> secure,
  ) {
    final manifestSettings = manifest.settings;
    final reconciled = <String, dynamic>{};
    for (final entry in secure.entries) {
      final schema = manifestSettings[entry.key];
      if (schema == null) continue;
      final value = _reconciledPersistedValue(entry.key, schema, entry.value);
      if (value != null) reconciled[entry.key] = value;
    }
    return reconciled;
  }

  dynamic _reconciledPersistedValue(String key, dynamic schema, dynamic value) {
    if (value == null) return null;
    if (schema is! Map) return value;
    if (schema['type'] == 'enum') {
      final enumValues = parsePluginEnumValues(key, schema);
      if (enumValues.contains(value)) return value;
      final defaultValue = schema['default'];
      return enumValues.contains(defaultValue) ? defaultValue : null;
    }
    final compatible = switch (schema['type']) {
      'string' => value is String,
      'number' => value is num,
      'boolean' => value is bool,
      _ => true,
    };
    if (compatible) return value;
    final defaultValue = schema['default'];
    final defaultCompatible = switch (schema['type']) {
      'string' => defaultValue is String,
      'number' => defaultValue is num,
      'boolean' => defaultValue is bool,
      _ => false,
    };
    return defaultCompatible ? defaultValue : null;
  }

  Map<String, dynamic> _readOrdinarySettings(String pluginId) {
    final settingsJson = _prefs.getString(_settingsKey(pluginId));
    if (settingsJson == null) return {};

    try {
      return Map<String, dynamic>.from(jsonDecode(settingsJson));
    } catch (e) {
      _log.warning('Failed to parse settings for plugin $pluginId', e);
      return {};
    }
  }

  Future<Map<String, dynamic>> _readSecureSettings(String pluginId) async {
    if (_credentialStore == null) {
      return Map.from(_volatileSecureSettings[pluginId] ?? {});
    }
    final settingsJson = await _credentialStore.read(
      key: _secureSettingsKey(pluginId),
    );
    if (settingsJson == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(settingsJson));
    } catch (_) {
      throw StateError('Secure settings for plugin $pluginId are invalid');
    }
  }

  Future<void> _writeOrdinarySettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) async {
    if (settings.isEmpty) {
      await _prefs.remove(_settingsKey(pluginId));
      if (_prefs.containsKey(_settingsKey(pluginId))) {
        throw StateError('Failed to remove settings for plugin $pluginId');
      }
      return;
    }
    final saved = await _prefs.setString(
      _settingsKey(pluginId),
      jsonEncode(settings),
    );
    if (!saved) {
      throw StateError('Failed to save settings for plugin $pluginId');
    }
  }

  Future<void> _writeSecureSettings(
    String pluginId,
    Map<String, dynamic> settings,
  ) async {
    if (_credentialStore == null) {
      if (settings.isEmpty) {
        _volatileSecureSettings = Map.fromEntries(
          _volatileSecureSettings.entries.where(
            (entry) => entry.key != pluginId,
          ),
        );
      } else {
        _volatileSecureSettings = {
          ..._volatileSecureSettings,
          pluginId: Map.from(settings),
        };
      }
      return;
    }
    if (settings.isEmpty) {
      await _credentialStore.delete(key: _secureSettingsKey(pluginId));
      return;
    }
    await _credentialStore.write(
      key: _secureSettingsKey(pluginId),
      value: jsonEncode(settings),
    );
  }

  Future<void> _restorePersistedSettings(
    String pluginId,
    _PersistedSettings? settings,
  ) => _withPluginSettingsLock(pluginId, () async {
    if (settings == null) return;
    await _writeOrdinarySettings(pluginId, settings.ordinary);
    await _writeSecureSettings(pluginId, settings.secure);
    if (settings.rollbackMachineControl) {
      await _prefs.setBool(_machineControlKey(pluginId), true);
    }
    await _writeCredentialScope(pluginId, settings.credentialScope);
  });

  Future<void> _deleteSecureSettings(String pluginId) async {
    _volatileSecureSettings = Map.fromEntries(
      _volatileSecureSettings.entries.where((entry) => entry.key != pluginId),
    );
    await _credentialStore?.delete(key: _secureSettingsKey(pluginId));
  }

  Future<void> _recordLoadFailure(String pluginId) async {
    final failureKey = _loadFailureKey(pluginId);
    final failures = (_prefs.getInt(failureKey) ?? 0) + 1;
    await _prefs.setInt(failureKey, failures);
    if (failures < _maxConsecutiveLoadFailures) return;

    await _prefs.setBool('plugin.autoload.$pluginId', false);
    _log.warning(
      'Disabled auto-load for plugin $pluginId after $failures consecutive load failures',
    );
  }

  Future<void> _recoverInterruptedPluginLoad() async {
    final pluginId = _prefs.getString(_loadingPluginKey);
    if (pluginId == null) return;

    await _prefs.setInt(_loadFailureKey(pluginId), _maxConsecutiveLoadFailures);
    await _prefs.setBool('plugin.autoload.$pluginId', false);
    await _prefs.remove(_loadingPluginKey);
    _log.warning(
      'Disabled auto-load for plugin $pluginId after an interrupted load',
    );
  }

  Future<void> _copyBundledPlugins() async {
    final bundledPlugins = await _getBundledPluginPaths();
    _blockedBundleUpdates.clear();

    for (final pluginPath in bundledPlugins) {
      try {
        final pluginName = pluginPath.split('/').last;
        final destDir = _pluginDirectory(pluginName);

        final isNewPlugin = !destDir.existsSync() || destDir.listSync().isEmpty;

        final manifestAsset = await rootBundle.loadString(
          '$pluginPath/manifest.json',
        );
        final Map<String, dynamic> bundledJson;
        final PluginManifestHeader bundledHeader;
        try {
          bundledJson = jsonDecode(manifestAsset) as Map<String, dynamic>;
          bundledHeader = readPluginManifestHeader(bundledJson);
        } catch (e) {
          _log.warning(
            'Failed to copy bundled plugin $pluginPath; manual reinstallation may be required',
            e,
          );
          continue;
        }
        final compatibility = evaluatePluginCompatibility(
          minDecaidVersion: bundledHeader.minDecaidVersion,
          hostVersion: hostVersion,
          pluginId: bundledHeader.id,
        );
        if (!compatibility.compatible) {
          final installedVersion = isNewPlugin
              ? null
              : _installedManifestVersion(destDir);
          final isUpdate =
              isNewPlugin ||
              (installedVersion != null &&
                  shouldReplaceBundledPlugin(
                    bundledHeader.version,
                    installedVersion,
                  ));
          if (isUpdate) {
            _blockedBundleUpdates[pluginName] = PluginBlockedBundleUpdate(
              pluginId: bundledHeader.id,
              installedVersion: installedVersion,
              bundledVersion: bundledHeader.version,
              minDecaidVersion: compatibility.minDecaidVersion!,
              hostVersion: hostVersion,
              message: compatibility.message!,
            );
          }
          _log.warning(
            'Bundled plugin $pluginName requires Decaid '
            '${compatibility.minDecaidVersion} or later; keeping the '
            'existing installation',
          );
          continue;
        }

        try {
          PluginManifest.fromJson(bundledJson);
        } catch (e) {
          _log.warning(
            'Failed to copy bundled plugin $pluginPath; manual reinstallation may be required',
            e,
          );
          continue;
        }

        if (isNewPlugin) {
          await _prefs.remove(_machineControlKey(pluginName));
          destDir.createSync(recursive: true);
          File('${destDir.path}/manifest.json')
              .writeAsStringSync(manifestAsset);

          final pluginAsset = await rootBundle.loadString(
            '$pluginPath/plugin.js',
          );
          File('${destDir.path}/plugin.js').writeAsStringSync(pluginAsset);
          _blockedBundleUpdates.remove(pluginName);

          _log.fine('Copied bundled plugin: $pluginName');
          continue;
        }

        final existingManifestFile = File('${destDir.path}/manifest.json');
        final existingJson = jsonDecode(
          await existingManifestFile.readAsString(),
        ) as Map<String, dynamic>;
        final existingHeader = readPluginManifestHeader(existingJson);
        final existingCompatibility = evaluatePluginCompatibility(
          minDecaidVersion: existingHeader.minDecaidVersion,
          hostVersion: hostVersion,
          pluginId: existingHeader.id,
        );
        if (!existingCompatibility.compatible) {
          _log.warning(
            'Bundled plugin $pluginName cannot replace incompatible installed '
            '${existingHeader.version}; keeping the existing installation',
          );
          continue;
        }
        PluginManifest.fromJson(existingJson);
        final existingScriptFile = File('${destDir.path}/plugin.js');
        if (!existingScriptFile.existsSync()) {
          throw FileSystemException(
            'Missing plugin.js',
            existingScriptFile.path,
          );
        }
        if (!shouldReplaceBundledPlugin(
          bundledHeader.version,
          existingHeader.version,
        )) {
          if (pluginName == _autoFlowId) _migrateAutoFlowSource(destDir);
          _log.fine(
            "not overriding bundled plugin: [bundled: ${bundledHeader.version}], [existing: ${existingHeader.version}]",
          );
          continue;
        }
        final pluginAsset = await rootBundle.loadString(
          '$pluginPath/plugin.js',
        );
        await _withPluginSettingsLock(pluginName, () async {
          final recorded = _sourceOnDisk(destDir);
          final changesSource = recorded == null
              ? File('${destDir.path}/$pluginSourceMetadataFileName')
                    .existsSync()
              : recorded.changedBy(
                  PluginSource(
                    kind: PluginSourceKind.githubRelease,
                    repo: bundledPluginRepos[pluginName],
                    installedAt: recorded.installedAt,
                  ),
                );
          final grantKey = _machineControlKey(pluginName);
          final hadGrant =
              pluginName == _autoFlowId && _prefs.getBool(grantKey) == true;
          if (changesSource ||
              existingScriptFile.readAsStringSync() != pluginAsset) {
            await _prefs.remove(grantKey);
          }
          existingManifestFile.writeAsStringSync(manifestAsset);
          existingScriptFile.writeAsStringSync(pluginAsset);
          _forgetLocalProvenance(destDir);
          if (pluginName == _autoFlowId) {
            _autoFlowGrantCleared = hadGrant && !_prefs.containsKey(grantKey);
            _migrateAutoFlowSource(destDir);
          }
        });
        _blockedBundleUpdates.remove(pluginName);

        _log.fine('Updated bundled plugin: $pluginName');
      } catch (e) {
        _log.warning(
          'Failed to copy bundled plugin $pluginPath; manual reinstallation may be required',
          e,
        );
      }
    }
  }

  static String? _installedManifestVersion(Directory pluginDir) {
    try {
      final text = _readText(File('${pluginDir.path}/manifest.json'));
      if (text == null) return null;
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final version = decoded['version'];
      return version is String ? version : null;
    } catch (_) {
      return null;
    }
  }

  static void _migrateAutoFlowSource(Directory directory) {
    final source = _sourceOnDisk(directory);
    if (source == null ||
        source.kind != PluginSourceKind.githubRelease ||
        source.repo?.toLowerCase() != 'tadelv/decaid-de1-autocal-plugin') {
      return;
    }
    _writeProvenance(
      File('${directory.path}/$pluginSourceMetadataFileName'),
      source.copyWith(repo: bundledPluginRepos[_autoFlowId]!),
    );
  }

  Future<List<String>> _getBundledPluginPaths() async {
    return [
      'assets/plugins/time-to-ready.reaplugin',
      'assets/plugins/visualizer.reaplugin',
      'assets/plugins/settings.reaplugin',
      'assets/plugins/dye2.reaplugin',
      'assets/plugins/decent-profile.reaplugin',
      'assets/plugins/shot-upload.reaplugin',
      'assets/plugins/dcamp.reaplugin',
      'assets/plugins/$_autoFlowId',
    ];
  }

  Future<void> _scanAvailablePlugins() async {
    _availablePluginsCache.clear();
    _blockedPlugins.clear();

    if (!_pluginsDir.existsSync()) {
      return;
    }

    final directories = _pluginsDir.listSync().whereType<Directory>();

    for (final dir in directories) {
      try {
        final manifestFile = File('${dir.path}/manifest.json');
        if (!manifestFile.existsSync()) {
          continue;
        }

        final manifestJson = jsonDecode(
          await manifestFile.readAsString(),
        ) as Map<String, dynamic>;
        final header = readPluginManifestHeader(manifestJson);
        if (!isSafePathComponent(header.id)) {
          _log.warning(
            'Skipping plugin with unsafe id "${header.id}" at ${dir.path}',
          );
          continue;
        }
        final compatibility = evaluatePluginCompatibility(
          minDecaidVersion: header.minDecaidVersion,
          hostVersion: hostVersion,
          pluginId: header.id,
        );
        if (!compatibility.compatible) {
          final blocked = PluginBlockedHeader(
            id: header.id,
            name: header.name,
            author: header.author,
            description: header.description,
            version: header.version,
            apiVersion: header.apiVersion,
            minDecaidVersion: compatibility.minDecaidVersion!,
            hostVersion: hostVersion,
            message: compatibility.message!,
          );
          _blockedPlugins[header.id] = blocked;
          _log.warning('Plugin ${header.id} blocked: ${blocked.message}');
          continue;
        }

        final manifest = PluginManifest.fromJson(manifestJson);
        _availablePluginsCache[manifest.id] = manifest;
        _log.fine('Found plugin: ${manifest.id}');
      } catch (e) {
        _log.warning('Failed to load plugin manifest from ${dir.path}', e);
      }
    }
  }

  Future<void> _loadAutoLoadPlugins() async {
    await _ensureBundledPluginsAutoLoadEnabled();

    final pluginIds = _availablePluginsCache.keys.toList();
    for (final pluginId in pluginIds) {
      final shouldLoad = await shouldAutoLoad(pluginId);
      if (shouldLoad) {
        try {
          await loadPlugin(pluginId);
        } catch (e) {
          _log.warning('Failed to auto-load plugin $pluginId', e);
        }
      }
    }
  }

  Future<void> _ensureBundledPluginsAutoLoadEnabled() async {
    final bundledPlugins = await _getBundledPluginPaths();

    for (final pluginPath in bundledPlugins) {
      try {
        final pluginName = pluginPath.split('/').last;
        final pluginDir = Directory('${_pluginsDir.path}/$pluginName');

        if (!pluginDir.existsSync()) {
          continue;
        }

        final manifestFile = File('${pluginDir.path}/manifest.json');
        if (!manifestFile.existsSync()) {
          continue;
        }

        final manifestJson = jsonDecode(
          await manifestFile.readAsString(),
        ) as Map<String, dynamic>;
        final header = readPluginManifestHeader(manifestJson);
        final compatibility = evaluatePluginCompatibility(
          minDecaidVersion: header.minDecaidVersion,
          hostVersion: hostVersion,
          pluginId: header.id,
        );
        if (!compatibility.compatible) continue;
        final manifest = PluginManifest.fromJson(manifestJson);

        final autoLoadKey = 'plugin.autoload.${manifest.id}';
        if (!_prefs.containsKey(autoLoadKey)) {
          await _prefs.setBool(autoLoadKey, true);
          _log.info(
            'Set auto-load enabled by default for bundled plugin: ${manifest.id}',
          );
        }
      } catch (e) {
        _log.warning(
          'Failed to ensure auto-load for bundled plugin $pluginPath',
          e,
        );
      }
    }
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    await for (final entity in source.list(recursive: false)) {
      if (entity is File) {
        final newFile = File('${destination.path}/${p.basename(entity.path)}');
        await entity.copy(newFile.path);
      } else if (entity is Directory) {
        final newDir = Directory(
          '${destination.path}/${p.basename(entity.path)}',
        );
        newDir.createSync(recursive: true);
        await _copyDirectory(entity, newDir);
      }
    }
  }

  void _validateSettings(
    PluginManifest manifest,
    Map<String, dynamic> settings,
  ) {
    final manifestSettings = manifest.settings;

    if (manifest.credentialScope != null) {
      final scopeKey = manifest.credentialScope!;
      final scopeSchema = manifestSettings[scopeKey];
      final scopeValue = settings.containsKey(scopeKey)
          ? settings[scopeKey]
          : scopeSchema is Map
          ? scopeSchema['default']
          : null;
      if (scopeValue != null) {
        _effectiveCredentialScope(manifest, {scopeKey: scopeValue});
      } else if (scopeSchema is! Map ||
          scopeSchema['type'] != 'string' ||
          scopeSchema['secure'] == true) {
        throw PluginSettingsValidationException(
          'credentialScope "$scopeKey" must reference an ordinary string setting',
        );
      }
    }

    if (manifestSettings.isEmpty) {
      return;
    }

    for (final entry in settings.entries) {
      if (!manifestSettings.containsKey(entry.key)) {
        throw PluginSettingsValidationException(
          'Setting "${entry.key}" not defined in plugin manifest',
        );
      }
      if (entry.value == null || _isSecureState(entry.value)) continue;
      final schema = manifestSettings[entry.key];
      final enumValues = parsePluginEnumValues(entry.key, schema);
      if (schema is Map &&
          schema['type'] == 'enum' &&
          !enumValues.contains(entry.value)) {
        throw PluginSettingsValidationException(
          'Setting "${entry.key}" must be one of: ${enumValues.join(', ')}',
        );
      }
    }
  }

  Future<void> reset() async {
    _ensureActive();
    for (var plugin in availablePlugins) {
      final path = getPluginDirectory(plugin.id);
      final dir = Directory(path);
      await dir.delete(recursive: true);
    }
  }

  Future<void> dispose() {
    final existing = _disposeFuture;
    if (existing != null) return existing;

    _lifecycle = PluginLoaderLifecycle.disposing;
    final disposal = _dispose();
    _disposeFuture = disposal;
    return disposal;
  }

  Future<void> _dispose() async {
    Object? firstError;
    StackTrace? firstStackTrace;

    Future<void> waitFor(String name, Future<void>? work) async {
      if (work == null) return;
      try {
        await work;
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
        _log.warning(
          'Plugin loader disposal failed during $name',
          error,
          stackTrace,
        );
      }
    }

    try {
      await waitFor('account subscription', _accountSubscription?.cancel());
      await waitFor('initialization', _initialization);
      await waitFor('plugin load queue', _pluginLoadQueue);
      await waitFor('manager disposal', pluginManager.dispose());
      await waitFor('device admission close', admission.close());
    } finally {
      _availablePluginsCache.clear();
      _blockedPlugins.clear();
      _blockedBundleUpdates.clear();
      _initialized = false;
      _lifecycle = PluginLoaderLifecycle.disposed;
    }

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }
}
