import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Pointer, nullptr;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show TypedData;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_js/javascriptcore/flutter_jscore.dart' show JSValue;
import 'package:flutter_js/javascriptcore/jscore_runtime.dart'
    show JavascriptCoreRuntime;
import 'package:logging/logging.dart';
import 'package:reaprime/build_info.dart';
import 'package:shelf/shelf.dart' as shelf;

import 'plugin_compatibility.dart';
import 'plugin_dispatch_metrics.dart';
import 'plugin_manifest.dart';
import 'plugin_notifications.dart';
import '../notifications/native_notification.dart';
import '../notifications/notification_center.dart';
import 'plugin_ble_bridge.dart';
import 'plugin_ble_registry.dart';
import 'plugin_ble_service.dart';
import 'plugin_ble_session.dart';
import 'plugin_decent_proxy_bridge.dart';
import 'plugin_device_service.dart';
import 'plugin_discovery.dart';
import 'plugin_local_api_bridge.dart';
import 'plugin_runtime.dart';
import 'plugin_transport_service.dart';
import 'plugin_types.dart';
import '../services/storage/kv_store_service.dart';
import '../services/storage/storage_operation_coordinator.dart';
import '../controllers/de1_controller.dart';
import '../controllers/workflow_controller.dart';
import '../models/device/de1_interface.dart';
import '../models/device/machine.dart';
import '../services/account/decent_proxy_service.dart';
import '../services/ble/ble_exception_mapper.dart';
import '../services/webserver/extension_management_auth.dart';
import '../services/device_operation_admission.dart';

const _c11FaultCallerSettlesBackend = bool.fromEnvironment(
  'C11_FAULT_CALLER_SETTLES_BACKEND',
);

enum _PendingOpKind { fetch, pluginHttp, decentProxy, localApi, discovery }

/// Notice id the host uses to ask the user for a plugin's machine-control
/// grant.
const machineControlNoticeId = 'host.machine-control';

bool _noMachineControl(String _) => false;

enum PluginManagerLifecycle { active, disposing, disposed }

enum _DirectStateUpdateDispatch { quickJs, javascriptCore }

const _maxSafeDirectStateUpdateInteger = 9007199254740991;

class _PendingOp {
  _PendingOp({
    required this.kind,
    required this.pluginId,
    required this.generation,
    required this.requestId,
  });

  final _PendingOpKind kind;
  final String pluginId;
  final int generation;
  final String requestId;

  Timer? timeout;
  HttpClientRequest? request;
  Completer<Map<String, dynamic>>? completer;

  String get key => _PendingOp.keyFor(kind, pluginId, generation, requestId);

  static String keyFor(
    _PendingOpKind kind,
    String pluginId,
    int generation,
    String requestId,
  ) => '${kind.name}:$pluginId:$generation:$requestId';
}

final class _PluginRealm {
  _PluginRealm({
    required this.pluginId,
    required this.generation,
    required this.bridgeToken,
    required this.js,
  });

  final String pluginId;
  final int generation;
  final String bridgeToken;
  final JavascriptRuntime js;
  PluginDispatchMetrics? dispatchMetrics;
  JSInvokable? _quickJsStateUpdateDispatch;
  Pointer? _jscStateUpdateDispatch;

  JsEvalResult evaluate(String code) {
    final result = js.evaluate(code);
    while (js.executePendingJob() > 0) {}
    return result;
  }
}

class _PendingDeviceInvocation {
  _PendingDeviceInvocation({
    required this.invocationId,
    required this.pluginId,
    required this.generation,
    required this.registrationHandle,
    required this.operation,
    required this.completer,
    required this.timer,
    required this.cleanupWindow,
    this.admissionLease,
  });

  final String pluginId;
  final int generation;
  final String registrationHandle;
  final PluginDeviceOperation operation;
  final String invocationId;
  final Completer<Map<String, dynamic>> completer;
  final Timer? timer;
  final bool cleanupWindow;
  final HostOperationLease? admissionLease;
}

final class _ActiveDiscoveryBrowse {
  _ActiveDiscoveryBrowse({required this.pluginId, required this.session});

  final String pluginId;
  final PluginMdnsBrowseSession session;
  bool cancelled = false;
  bool completed = false;
}

final class _DiscoveryTimedOut {
  const _DiscoveryTimedOut();
}

final class _DiscoveryFailure {
  const _DiscoveryFailure(this.error);

  final Object error;
}

class _TimedOutDeviceInvocation {
  _TimedOutDeviceInvocation({
    required this.pluginId,
    required this.generation,
    required this.registrationHandle,
    required this.operation,
    required this.admissionLease,
    this.nativeBackend = false,
  });

  final String pluginId;
  final int generation;
  final String registrationHandle;
  final PluginDeviceOperation operation;
  final HostOperationLease? admissionLease;
  final bool nativeBackend;
}

String _newDeviceInvocationNonce() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

final class _PluginExtensionGrant implements ExtensionManagementGrant {
  final PluginManager _manager;
  final PluginRuntime _runtime;
  final int _generation;

  _PluginExtensionGrant(this._manager, this._runtime, this._generation);

  @override
  String get callerId => 'plugin:${_runtime.pluginId}';

  @override
  bool get isActive => _manager._holdsExtensionGrant(this);
}

class PluginHttpError implements Exception {
  final String message;

  const PluginHttpError(this.message);

  @override
  String toString() => message;
}

class PluginManager {
  final _log = Logger("PluginManager");

  final Map<String, PluginRuntime> _plugins = {};
  final Map<String, _PluginRealm> _realms = {};

  /// Retired realms kept alive only so a timed-out device invocation whose
  /// native backend is still in flight can report its late result and release
  /// its admission lease. A retained realm can send nothing else.
  final Set<_PluginRealm> _retainedRealms = {};
  final JavascriptRuntime Function() _createJsRuntime;
  final bool _createJsRuntimeInjected;
  @visibleForTesting
  final void Function(String pluginId, JavascriptRuntime js)? debugPrepareRealm;
  @visibleForTesting
  final bool debugAllowInjectedRuntimeDirectStateUpdate;
  final KeyValueStoreService kvStore;
  final StorageOperationCoordinator storageCoordinator;
  final DeviceOperationAdmission admission;
  final DecentProxyService? decentProxyService;
  final NotificationCenter notifications;
  late final PluginDecentProxyBridge _decentProxyBridge;
  late final PluginLocalApiBridge _localApiBridge;
  final Map<String, _PluginExtensionGrant> _extensionGrants = {};
  final Set<String> _loggedPermissionDenials = {};

  /// Plugins whose current load has been asked for machine control.
  final Set<String> _askedForMachineControl = {};
  final Map<String, Set<PluginPermissions>> _closingPluginPermissions = {};

  final StreamController<Map<String, dynamic>> _emitController =
      StreamController.broadcast();

  Stream<Map<String, dynamic>> get emitStream => _emitController.stream;

  final Duration fetchTimeout;
  final int maxFetchResponseBytes;
  final Duration pluginHttpTimeout;
  final String hostVersion;

  /// Port the host's own REST API listens on, the target of the checks on
  /// plugin `fetch` and `host.transport`. Read at every check; the web server
  /// wires it to its API listener, so the checks follow the port it actually
  /// bound. Null while no API listener is wired, when there is no host API to
  /// reach.
  int? Function() hostApiPort;

  /// Whether the storage [namespace] belongs to a plugin other than
  /// [pluginId], checked before a plugin `fetch` reaches `/api/v1/store`. The
  /// loader wires it to its storage ownership registry.
  bool Function(String namespace, String pluginId) isForeignPluginStorage =
      _noForeignPluginStorage;

  /// Whether the user allowed [pluginId] to write machine routes through
  /// `fetch`. Asked with the id of the realm the request came from.
  bool Function(String pluginId) machineControlGranted = _noMachineControl;
  final Duration decentProxyTimeout;
  final Duration localApiTimeout;
  final PluginMdnsBrowser? mdnsBrowser;
  final PluginMdnsBrowseStarter mdnsBrowseStarter;
  final Map<String, _ActiveDiscoveryBrowse> _activeDiscovery = {};
  final Duration transportCloseTimeout;
  final Duration deviceInvocationTimeout;
  final PluginDeviceService deviceService;
  late final PluginBleService bleService;

  De1Controller? _de1controller;
  StreamSubscription<De1Interface?>? _de1Subscription;
  StreamSubscription<MachineSnapshot>? _snapshotSubscription;
  Future<void> _attachmentQueue = Future.value();
  Future<void> _snapshotQueue = Future.value();
  int _attachmentGeneration = 0;
  int _snapshotGeneration = 0;
  WorkflowController? _workflowController;
  void Function()? _workflowListener;
  int? _lastWorkflowRevision;
  int _workflowAttachmentGeneration = 0;
  PluginManagerLifecycle _lifecycle = PluginManagerLifecycle.active;
  Future<void>? _disposeFuture;
  final Map<String, int> _retiringPluginGenerations = {};
  final Set<(String, int)> _restrictedGenerations = {};
  final Map<(String, int), Set<Future<void>>> _pluginStorageOperations = {};
  final Map<(String, int), int> _storageRequestHighWater = {};
  final Set<(String, int)> _loggedStorageRequestDrops = {};
  late final PluginTransportService _transportService;
  final Map<String, _PendingDeviceInvocation> _pendingDeviceInvocations = {};
  final Map<String, _TimedOutDeviceInvocation> _timedOutDeviceInvocations = {};
  final Map<(String, int, String), Set<String>> _cleanupWindows = {};
  int _reconciledTimedOutDeviceInvocations = 0;
  final Map<
    String,
    ({String pluginId, int generation, String registrationHandle})
  >
  _deviceConnectAttempts = {};
  final Map<(String, int, String), Set<String>> _timedOutDeviceConnects = {};
  int _deviceInvocationSequence = 0;
  final String _deviceInvocationNonce = _newDeviceInvocationNonce();

  final Set<(String, int)> _deviceDisconnectCleanup = {};
  final Map<String, Set<Future<void>>> _bleRegistrations = {};

  De1Controller? get de1Controller => _de1controller;
  PluginManagerLifecycle get lifecycle => _lifecycle;
  int get liveTransportCount => _transportService.liveTransportCount;
  int get deviceConnectAttemptCount => _deviceConnectAttempts.length;
  int get retiredDeviceConnectCount =>
      _transportService.retiredDeviceConnectCount;
  int get attachmentGeneration => _attachmentGeneration;
  int get activeSubscriptionCount =>
      (_de1Subscription == null ? 0 : 1) +
      (_snapshotSubscription == null ? 0 : 1);
  int get activePendingDeviceInvocationCount =>
      _pendingDeviceInvocations.length;
  Set<String> get pendingDeviceInvocationIds =>
      Set.unmodifiable(_pendingDeviceInvocations.keys);
  int get activePendingOperationCount => _pendingOps.length;
  int get activeDiscoveryCount => _activeDiscovery.length;
  int get activePluginStorageOperationCount => _pluginStorageOperations.values
      .fold(0, (count, operations) => count + operations.length);
  bool get hasRegisteredPluginDevices => deviceService.hasRegistrations;
  int get trackedPluginGenerationCount => _pluginGenerations.length;
  int get bridgeTokenCount => _realms.length + _retainedRealms.length;
  int get liveRealmCount => _realms.length + _retainedRealms.length;
  int get reconciledTimedOutDeviceInvocationCount =>
      _reconciledTimedOutDeviceInvocations;
  int get unresolvedTimedOutDeviceInvocationCount =>
      _timedOutDeviceInvocations.length;
  int? pluginGeneration(String pluginId) => _pluginGenerations[pluginId];

  bool hasLiveRestorationSession(Set<String> pluginIds) =>
      {
        ..._transportService.liveDeviceConnectSessions,
        ...bleService.liveBleSessions,
      }.any(
        (session) =>
            pluginIds.contains(session.$1) &&
            _pluginGenerations[session.$1] == session.$2,
      );
  static int? _noHostApi() => null;

  static bool _noForeignPluginStorage(String namespace, String pluginId) =>
      false;

  PluginManager({
    required this.kvStore,
    NotificationCenter? notifications,
    this.decentProxyService,
    this.fetchTimeout = const Duration(seconds: 30),
    this.maxFetchResponseBytes = 10 * 1024 * 1024,
    this.pluginHttpTimeout = const Duration(seconds: 30),
    this.hostVersion = BuildInfo.version,
    this.hostApiPort = _noHostApi,
    this.decentProxyTimeout = const Duration(seconds: 30),
    this.localApiTimeout = const Duration(seconds: 60),
    this.mdnsBrowser,
    PluginMdnsBrowseStarter? mdnsBrowseStarter,
    JavascriptRuntime Function()? createJsRuntime,
    @visibleForTesting this.debugPrepareRealm,
    @visibleForTesting this.debugAllowInjectedRuntimeDirectStateUpdate = false,
    WebSocketConnector? connectWebSocket,
    SocketConnector? connectSocket,
    SecureSocketConnector? connectSecureSocket,
    this.transportCloseTimeout = const Duration(seconds: 5),
    this.deviceInvocationTimeout = const Duration(seconds: 10),
    PluginDeviceService? deviceService,
    PluginBleRegistry? bleRegistry,
    StorageOperationCoordinator? storageCoordinator,
    DeviceOperationAdmission? admission,
  }) : mdnsBrowseStarter = mdnsBrowseStarter ?? startBonsoirMdnsBrowse,
       notifications = notifications ?? NotificationCenter(),
       storageCoordinator = storageCoordinator ?? StorageOperationCoordinator(),
       admission = admission ?? DeviceOperationAdmission(),
       _createJsRuntime =
           createJsRuntime ?? (() => getJavascriptRuntime(xhr: false)),
       _createJsRuntimeInjected = createJsRuntime != null,
       deviceService = deviceService ?? PluginDeviceService() {
    this.deviceService.admission = this.admission;
    _decentProxyBridge = PluginDecentProxyBridge(
      decentProxyService: decentProxyService,
      log: _log,
    );
    _localApiBridge = PluginLocalApiBridge(
      maxResponseBytes: maxFetchResponseBytes,
    );
    _transportService = PluginTransportService(
      eventSink: _dispatchTransportEvent,
      connectWebSocket: connectWebSocket ?? _connectPluginWebSocket,
      connectSocket: (host, port) async => _refuseHostApiSocket(
        await (connectSocket ?? Socket.connect)(host, port),
      ),
      connectSecureSocket: (host, port) async => _refuseHostApiSocket(
        await (connectSecureSocket ?? SecureSocket.connect)(host, port),
      ),
      closeTimeout: transportCloseTimeout,
    );
    bleService = PluginBleService(
      admission: this.admission,
      registry: bleRegistry ?? PluginBleRegistry(),
      invocationTimeout: deviceInvocationTimeout,
      invoke: (driver, handle, operation, payload) => _invokeDeviceHandler(
        driver.pluginId,
        driver.generation,
        handle,
        operation,
        payload,
        protocolBoundsConnectStartup:
            operation == PluginDeviceOperation.connect,
      ),
      runtimeAlive: (driver) =>
          (_pluginGenerations[driver.pluginId] == driver.generation &&
              _plugins[driver.pluginId]?.isAlive == true) ||
          _isDeviceDisconnectCleanup(driver.pluginId, driver.generation),
      hasHandler: (driver, handle, operation) => _deviceHasHandler(
        driver.pluginId,
        driver.generation,
        handle,
        operation,
      ),
      eventSink: (driver, handle, event) async {
        await _invokeDeviceHandler(
          driver.pluginId,
          driver.generation,
          handle,
          PluginDeviceOperation.bleEvent,
          event,
        );
      },
      removeHandlers: (driver, handle) {
        if (_lifecycle == PluginManagerLifecycle.disposed) return;
        _realmOf(driver.pluginId, driver.generation)?.evaluate(
          'globalThis.__deviceRemoveHandlers(${jsonEncode(handle)});',
        );
      },
    );
  }

  _PluginRealm? _realmOf(String pluginId, [int? generation]) {
    final realm = _realms[pluginId];
    if (realm == null) return null;
    if (generation != null && realm.generation != generation) return null;
    return realm;
  }

  @visibleForTesting
  JavascriptRuntime jsRealmOf(String pluginId) {
    final realm = _realms[pluginId];
    if (realm == null) {
      throw StateError('Plugin has no JavaScript realm: $pluginId');
    }
    return realm.js;
  }

  bool _deviceHasHandler(
    String pluginId,
    int generation,
    String handle,
    String operation,
  ) =>
      _realmOf(pluginId, generation)
          ?.evaluate(
            'globalThis.__deviceHasHandler(${jsonEncode(handle)},'
            '${jsonEncode(pluginId)},$generation,${jsonEncode(operation)})',
          )
          .stringResult ==
      'true';

  void _ensureActive() {
    if (_lifecycle != PluginManagerLifecycle.active) {
      throw StateError('PluginManager is ${_lifecycle.name}');
    }
  }

  Future<void> dispose() {
    bleService.registry.stopConnections();
    final existing = _disposeFuture;
    if (existing != null) return existing;

    _lifecycle = PluginManagerLifecycle.disposing;
    _attachmentGeneration += 1;
    final disposal = _dispose();
    _disposeFuture = disposal;
    return disposal;
  }

  Future<void> _dispose() async {
    Object? firstError;
    StackTrace? firstStackTrace;

    Future<void> runStage(String name, FutureOr<void> Function() action) async {
      try {
        await action();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
        _log.warning(
          'PluginManager disposal failed during $name',
          error,
          stackTrace,
        );
      }
    }

    try {
      await runStage(
        'workflow controller detachment',
        _detachWorkflowController,
      );
      await runStage('attachment queue', () => _attachmentQueue);
      await runStage('snapshot queue', () => _snapshotQueue);
      await runStage('controller detachment', _cancelControllerSubscriptions);
      for (final pluginId in _plugins.keys.toList()) {
        await runStage(
          'plugin unload: $pluginId',
          () => _unloadPlugin(pluginId),
        );
      }
      await runStage('async operation cleanup', _cancelAllOperations);
      await runStage('event stream closure', _emitController.close);
      await runStage('notification storage drain', () => notifications.settled);
      for (final realm in _realms.values.toList()) {
        await runStage(
          'JavaScript realm disposal: ${realm.pluginId}',
          () => _disposeRealm(realm),
        );
      }
    } finally {
      for (final record in _timers.values) {
        record.timer.cancel();
      }
      _timers.clear();
      for (final op in _pendingOps.values) {
        op.timeout?.cancel();
        try {
          op.request?.abort();
        } catch (_) {}
      }
      _pendingOps.clear();
      // Manager disposal is terminal: release any still-unresolved discovery
      // observation resources before dropping their records.
      for (final active in _activeDiscovery.values.toList()) {
        try {
          await active.session.abandon();
        } catch (_) {}
      }
      _activeDiscovery.clear();
      _httpClient?.close(force: true);
      _httpClient = null;
      _plugins.clear();
      _pluginGenerations.clear();
      _retiringPluginGenerations.clear();
      _restrictedGenerations.clear();
      _deviceDisconnectCleanup.clear();
      _deviceConnectAttempts.clear();
      _timedOutDeviceConnects.clear();
      _cleanupWindows.clear();
      _reconcileRetiredDeviceInvocations();
      _pluginStorageOperations.clear();
      _storageRequestHighWater.clear();
      _loggedStorageRequestDrops.clear();
      _realms.clear();
      _extensionGrants.clear();
      _localApiBridge.handler = null;
      for (final pending in _pendingDeviceInvocations.values) {
        pending.timer?.cancel();
        if (!pending.completer.isCompleted) {
          pending.completer.completeError(
            const PluginDeviceException('Plugin manager disposed'),
          );
        }
      }
      _pendingDeviceInvocations.clear();
      _de1Subscription = null;
      _snapshotSubscription = null;
      _de1controller = null;
      _workflowController = null;
      _workflowListener = null;
      _lastWorkflowRevision = null;
      _lifecycle = PluginManagerLifecycle.disposed;
    }

    _log.info(
      'Plugin manager disposal reconciled '
      '$_reconciledTimedOutDeviceInvocations timed-out invocation(s); '
      '${_timedOutDeviceInvocations.length} timed-out invocation(s) remain '
      'reconcilable; ${admission.unresolvedBackendCount} backend(s) remain unresolved',
    );
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }

  bool _hasPermission(String pluginId, PluginPermissions permission) {
    final permissions =
        _plugins[pluginId]?.manifest.permissions ??
        _closingPluginPermissions[pluginId];
    final allowed = permissions?.contains(permission) ?? false;
    if (!allowed) {
      final denial = '$pluginId:${permission.wireName}';
      if (_loggedPermissionDenials.add(denial)) {
        _log.warning(
          'Plugin $pluginId denied permission ${permission.wireName}',
        );
      }
    }
    return allowed;
  }

  void attachLocalApi(shelf.Handler handler) {
    _ensureActive();
    _localApiBridge.handler = handler;
  }

  bool _holdsExtensionGrant(_PluginExtensionGrant grant) {
    final pluginId = grant._runtime.pluginId;
    return _lifecycle == PluginManagerLifecycle.active &&
        identical(_extensionGrants[pluginId], grant) &&
        identical(_plugins[pluginId], grant._runtime) &&
        _pluginGenerations[pluginId] == grant._generation &&
        grant._runtime.isAlive &&
        grant._runtime.manifest.permissions.contains(
          PluginPermissions.manageExtensions,
        );
  }

  Object? _withoutBridgeToken(Object? message) {
    if (message is! Map) return message;
    final copy = {...message}..remove('bridgeToken');
    final payload = copy['payload'];
    if (copy['type'] == 'pluginStorage' && payload is Map) {
      copy['payload'] = {...payload}..remove('data');
    }
    return copy;
  }

  String _permissionError(String pluginId, PluginPermissions permission) =>
      'PluginPermissionError: Plugin $pluginId requires manifest permission ${permission.wireName}';

  String? _pluginIdForBridgeMessage(
    _PluginRealm realm,
    Map<String, dynamic> msg,
    String channel,
  ) {
    if (!identical(_realms[realm.pluginId], realm) &&
        !_isRetainedRealmResult(realm, msg, channel)) {
      _log.warning('Rejected $channel message from a retired plugin realm');
      return null;
    }
    if (msg['bridgeToken'] != realm.bridgeToken) {
      _log.warning(
        'Rejected $channel message with invalid plugin bridge token',
      );
      _rejectInRealm(realm, channel, msg, 'Invalid plugin bridge caller');
      return null;
    }
    final claimedPluginId = msg['pluginId'];
    if (claimedPluginId != null && claimedPluginId != realm.pluginId) {
      _log.warning(
        'Rejected $channel message claiming plugin $claimedPluginId as ${realm.pluginId}',
      );
      _rejectInRealm(realm, channel, msg, 'Invalid plugin bridge caller');
      return null;
    }
    final generation = msg['generation'];
    if (generation != null &&
        (generation is! num || generation.toInt() != realm.generation)) {
      _log.warning(
        'Rejected $channel message for generation $generation of ${realm.pluginId}',
      );
      _rejectInRealm(realm, channel, msg, 'Plugin generation changed');
      return null;
    }
    return realm.pluginId;
  }

  void _rejectInRealm(
    _PluginRealm realm,
    String channel,
    Map<String, dynamic> msg,
    String error,
  ) {
    final requestId = msg['requestId'];
    final payload = msg['payload'];
    final String? reply = switch ((channel, msg['type'])) {
      ('fetch', _) when msg['id'] is num =>
        'globalThis.__handleFetchResponse('
            '${jsonEncode({'id': msg['id'], 'error': error})});',
      ('transport', 'onEvent')
          when payload is Map && payload['handle'] is String =>
        'globalThis.__transportRemoveListener(${jsonEncode(payload['handle'])});',
      ('transport', _) when requestId is String =>
        'globalThis.__handleTransportReply('
            '${jsonEncode({'requestId': requestId, 'bridgeToken': msg['bridgeToken'], 'error': error})});',
      ('devices', _) when requestId is String =>
        'globalThis.__handleDeviceReply('
            '${jsonEncode({'requestId': requestId, 'bridgeToken': msg['bridgeToken'], 'error': error})});',
      ('host', 'decentProxy' || 'localApi') when requestId is String =>
        'globalThis.__reaprimePluginBridge.completeDecentProxyRequest('
            '${jsonEncode(msg['pluginId'] ?? realm.pluginId)}, '
            '${jsonEncode(requestId)}, ${jsonEncode({'error': error})});',
      ('host', 'timerSet') when msg['timerId'] is num =>
        'globalThis.__timerClear('
            '${jsonEncode(msg['bridgeToken'])}, ${jsonEncode(msg['timerId'])});',
      _ => null,
    };
    if (reply == null) return;
    unawaited(
      Future<void>.delayed(Duration.zero, () {
        if (!identical(_realms[realm.pluginId], realm)) return;
        try {
          realm.evaluate(reply);
        } catch (e, st) {
          _log.warning('Failed to reject $channel message in its realm', e, st);
        }
      }),
    );
  }

  _PluginRealm _createRealm(String pluginId, int generation) {
    final JavascriptRuntime js;
    try {
      js = _createJsRuntime();
    } catch (error, stackTrace) {
      _log.warning(
        'Could not create a JavaScript realm for $pluginId',
        error,
        stackTrace,
      );
      throw StateError('Plugin realm could not be created: $error');
    }
    final realm = _PluginRealm(
      pluginId: pluginId,
      generation: generation,
      bridgeToken: _newBridgeToken(),
      js: js,
    );
    try {
      final probe = js.evaluate('1 + 1');
      if (probe.isError || probe.stringResult != '2') {
        throw StateError('Plugin realm is not usable: ${probe.stringResult}');
      }
      _bootstrapRealm(realm);
      _bindDirectStateUpdateDispatch(realm);
      debugPrepareRealm?.call(pluginId, realm.js);
      final lock = realm.js.evaluate('globalThis.__lockPluginHostBridge();');
      if (lock.isError) {
        throw StateError('Plugin realm lock failed: ${lock.stringResult}');
      }
    } catch (_) {
      try {
        _releaseDirectStateUpdateDispatch(realm);
      } catch (error, stackTrace) {
        _log.warning(
          'Could not release plugin stateUpdate dispatcher',
          error,
          stackTrace,
        );
      }
      realm.js.dispose();
      rethrow;
    }
    return realm;
  }

  _DirectStateUpdateDispatch? _directStateUpdateDispatchFor(
    JavascriptRuntime js,
  ) {
    if (_createJsRuntimeInjected &&
        !debugAllowInjectedRuntimeDirectStateUpdate) {
      return null;
    }
    if (defaultTargetPlatform == TargetPlatform.android &&
        js is QuickJsRuntime2) {
      return _DirectStateUpdateDispatch.quickJs;
    }
    if (defaultTargetPlatform == TargetPlatform.macOS &&
        js is JavascriptCoreRuntime) {
      return _DirectStateUpdateDispatch.javascriptCore;
    }
    return null;
  }

  void _bindDirectStateUpdateDispatch(_PluginRealm realm) {
    final mode = _directStateUpdateDispatchFor(realm.js);
    if (mode == null) return;
    var retainedJsc = false;
    try {
      final result = realm.js.evaluate('globalThis.__dispatchToPlugin');
      if (result.isError) return;
      final raw = result.rawResult;
      switch (mode) {
        case _DirectStateUpdateDispatch.quickJs:
          if (raw is! JSInvokable) return;
          realm._quickJsStateUpdateDispatch = raw;
          if (!_createJsRuntimeInjected) {
            // dart_js d6e8849 sends only unused #eval/#call notices here.
            // We drain jobs synchronously. Recheck port ownership on upgrades.
            (realm.js as QuickJsRuntime2).port.close();
          }
        case _DirectStateUpdateDispatch.javascriptCore:
          if (raw is! Pointer || raw == nullptr) return;
          final runtime = realm.js as JavascriptCoreRuntime;
          if (!JSValue(runtime.context, raw).isObject) return;
          runtime.retainValue(raw);
          retainedJsc = true;
          realm._jscStateUpdateDispatch = raw;
      }
    } catch (error, stackTrace) {
      if (retainedJsc) {
        try {
          (realm.js as JavascriptCoreRuntime).releaseValue(
            realm._jscStateUpdateDispatch!,
          );
        } catch (_) {}
        realm._jscStateUpdateDispatch = null;
      }
      _log.fine('Direct stateUpdate dispatch unavailable', error, stackTrace);
    }
  }

  void _releaseDirectStateUpdateDispatch(_PluginRealm realm) {
    final quickJs = realm._quickJsStateUpdateDispatch;
    realm._quickJsStateUpdateDispatch = null;
    try {
      quickJs?.free();
    } finally {
      final jsc = realm._jscStateUpdateDispatch;
      realm._jscStateUpdateDispatch = null;
      if (jsc != null) {
        (realm.js as JavascriptCoreRuntime).releaseValue(jsc);
      }
    }
  }

  bool _isDirectStateUpdateStringPortable(String value) {
    for (var i = 0; i < value.length; i++) {
      final codeUnit = value.codeUnitAt(i);
      if (codeUnit == 0) return false;
      if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF) {
        if (i + 1 >= value.length) return false;
        final next = value.codeUnitAt(i + 1);
        if (next < 0xDC00 || next > 0xDFFF) return false;
        i += 1;
      } else if (codeUnit >= 0xDC00 && codeUnit <= 0xDFFF) {
        return false;
      }
    }
    return true;
  }

  bool _isDirectStateUpdateValueSafe(
    dynamic value, {
    required bool allowNull,
    required Set<Object> seen,
  }) {
    if (value == null) return allowNull;
    if (value is bool) return true;
    if (value is String) return _isDirectStateUpdateStringPortable(value);
    if (value is int) {
      return value >= -_maxSafeDirectStateUpdateInteger &&
          value <= _maxSafeDirectStateUpdateInteger;
    }
    if (value is double) return value.isFinite;
    if (value is TypedData) return false;
    // JSON duplicates shared containers; QuickJS would preserve their identity.
    // Keep every visited container, not just ancestors on the current path.
    if (value is List) {
      if (!seen.add(value)) return false;
      for (final item in value) {
        if (!_isDirectStateUpdateValueSafe(
          item,
          allowNull: allowNull,
          seen: seen,
        )) {
          return false;
        }
      }
      return true;
    }
    if (value is Map) {
      if (!seen.add(value)) return false;
      for (final entry in value.entries) {
        final key = entry.key;
        // Only __proto__ has special semantics in the legacy object literal.
        if (key is! String ||
            key == '__proto__' ||
            !_isDirectStateUpdateStringPortable(key)) {
          return false;
        }
        if (!_isDirectStateUpdateValueSafe(
          entry.value,
          allowNull: allowNull,
          seen: seen,
        )) {
          return false;
        }
      }
      return true;
    }
    return false;
  }

  void _invokeStateUpdate(_PluginRealm realm, Object fn, Object argument) {
    // As with evaluate(), native throws propagate. Never replay a delivery.
    final result = realm.js.callFunction(fn, argument);
    while (realm.js.executePendingJob() > 0) {}
    if (result.isError) {
      // Engine error text may include plugin data.
      _log.fine('Direct stateUpdate failed for ${realm.pluginId}');
    }
  }

  bool _dispatchStateUpdateDirect(_PluginRealm realm, dynamic payload) {
    final quickJs = realm._quickJsStateUpdateDispatch;
    final jsc = realm._jscStateUpdateDispatch;
    if (quickJs == null && jsc == null) return false;
    final allowNull = jsc != null;
    if (!_isDirectStateUpdateValueSafe(
      payload,
      allowNull: allowNull,
      seen: <Object>{},
    )) {
      return false;
    }
    if (quickJs != null) {
      _invokeStateUpdate(realm, quickJs, <String, dynamic>{
        'name': 'stateUpdate',
        'payload': payload,
      });
      return true;
    }
    final jscHandle = jsc;
    if (jscHandle == null) return false;
    final runtime = realm.js as JavascriptCoreRuntime;
    final text = jsonEncode(<String, dynamic>{
      'name': 'stateUpdate',
      'payload': payload,
    });
    final argument = JSValue.makeFromJSONString(runtime.context, text);
    if (argument.pointer == nullptr) return false;
    runtime.retainValue(argument.pointer);
    try {
      _invokeStateUpdate(realm, jscHandle, argument.pointer);
    } finally {
      runtime.releaseValue(argument.pointer);
    }
    return true;
  }

  void _disposeRealm(_PluginRealm realm) {
    if (identical(_realms[realm.pluginId], realm)) {
      _realms.remove(realm.pluginId);
    }
    try {
      _releaseDirectStateUpdateDispatch(realm);
    } catch (error, stackTrace) {
      _log.warning(
        'Could not release plugin stateUpdate dispatcher',
        error,
        stackTrace,
      );
    }
    if (_hasTimedOutDeviceInvocations(realm.pluginId, realm.generation)) {
      _retainedRealms.add(realm);
      return;
    }
    _retainedRealms.remove(realm);
    realm.js.dispose();
  }

  bool _hasTimedOutDeviceInvocations(String pluginId, int generation) =>
      _timedOutDeviceInvocations.values.any(
        (invocation) =>
            invocation.pluginId == pluginId &&
            invocation.generation == generation,
      );

  /// A retained realm may only report the result of one of its own timed-out
  /// device invocations.
  bool _isRetainedRealmResult(
    _PluginRealm realm,
    Map<String, dynamic> msg,
    String channel,
  ) {
    if (!_retainedRealms.contains(realm) ||
        channel != 'devices' ||
        msg['type'] != 'invocationResult') {
      return false;
    }
    final payload = msg['payload'];
    final invocationId = payload is Map ? payload['invocationId'] : null;
    final timedOut = invocationId is String
        ? _timedOutDeviceInvocations[invocationId]
        : null;
    return timedOut != null &&
        timedOut.pluginId == realm.pluginId &&
        timedOut.generation == realm.generation;
  }

  void _releaseSettledRetainedRealms() {
    for (final realm in _retainedRealms.toList()) {
      if (!_hasTimedOutDeviceInvocations(realm.pluginId, realm.generation)) {
        _disposeRealm(realm);
      }
    }
  }

  /// The realm a reply belongs to: the current realm, or a retained one that
  /// still awaits the reply to finish a timed-out invocation.
  _PluginRealm? _realmForReply(String pluginId, Object? bridgeToken) {
    final current = _realms[pluginId];
    if (current != null &&
        (bridgeToken == null || current.bridgeToken == bridgeToken)) {
      return current;
    }
    for (final realm in _retainedRealms) {
      if (realm.pluginId == pluginId && realm.bridgeToken == bridgeToken) {
        return realm;
      }
    }
    return current;
  }

  void _bootstrapRealm(_PluginRealm realm) {
    final js = realm.js;
    _requireBootstrap(
      js.evaluate(r'''
      (function () {
        "use strict";
        const __pinGlobal = (name, value, enumerable = false) => {
          Object.defineProperty(globalThis, name, {
            get: () => value,
            set: undefined,
            enumerable: enumerable,
            configurable: false
          });
        };

        const __nativeSendMessage = sendMessage;
        const __nativeJsonStringify = JSON.stringify.bind(JSON);
        const __nativeNumberIsFinite = Number.isFinite;
        const __nativeNumberValueOf = Number.prototype.valueOf;
        const __nativeBigIntValueOf = typeof BigInt === "function" ? BigInt.prototype.valueOf : null;
        const __NativePromise = Promise;
        const __NativeError = Error;
        const __nativeFreeze = Object.freeze.bind(Object);
        const __nativeReflectApply = Reflect.apply.bind(Reflect);
        const __nativePromiseThen = Promise.prototype.then;
        const __nativePromiseResolve = Promise.resolve;
        const __nativePromiseCatch = Promise.prototype.catch;
        const __nativePromiseFinally = Promise.prototype.finally;
        const __nativeMapHas = Map.prototype.has;
        const __nativeMapGet = Map.prototype.get;
        const __nativeMapSet = Map.prototype.set;
        const __nativeMapDelete = Map.prototype.delete;
        const __nativeMapClear = Map.prototype.clear;
        const __nativeMapForEach = Map.prototype.forEach;
        const __nativeMapSize = Object.getOwnPropertyDescriptor(Map.prototype, "size").get;
        const __NativeString = String;
        const __NativeNumber = Number;
        const __nativeMathMax = Math.max;
        const __nativeMathTrunc = Math.trunc;

        const __pendingDecentProxyRequests = new Map();
        let __decentProxySeq = 0;
        const __decentProxyNonce =
          Date.now().toString(36) + "_" + Math.random().toString(36).slice(2);

        function __mapHas(map, key) {
          return __nativeReflectApply(__nativeMapHas, map, [key]);
        }

        function __mapGet(map, key) {
          return __nativeReflectApply(__nativeMapGet, map, [key]);
        }

        function __mapSet(map, key, value) {
          return __nativeReflectApply(__nativeMapSet, map, [key, value]);
        }

        function __mapDelete(map, key) {
          return __nativeReflectApply(__nativeMapDelete, map, [key]);
        }

        function __mapClear(map) {
          return __nativeReflectApply(__nativeMapClear, map, []);
        }

        function __mapForEach(map, callback) {
          return __nativeReflectApply(__nativeMapForEach, map, [callback]);
        }

        let __plugin = null;
        __pinGlobal("__registerPlugin", function (plugin) {
          if (__plugin !== null) {
            throw new __NativeError("Plugin registration refused");
          }
          __plugin = plugin;
        });
        __pinGlobal("__unregisterPlugin", function () {
          const plugin = __plugin;
          __plugin = null;
          plugin?.onUnload?.();
        });

        function __pendingDecentProxyByPlugin(pluginId) {
          if (!__mapHas(__pendingDecentProxyRequests, pluginId)) {
            __mapSet(__pendingDecentProxyRequests, pluginId, new Map());
          }
          return __mapGet(__pendingDecentProxyRequests, pluginId);
        }

        function __sendHostMessage(message) {
          __nativeSendMessage("host", __nativeJsonStringify(message));
        }

        function __wrapDecentProxyPromise(promise) {
          const wrapped = {
            then(onFulfilled, onRejected) {
              return __nativeReflectApply(__nativePromiseThen, promise, [
                onFulfilled,
                onRejected
              ]);
            },
            catch(onRejected) {
              return __nativeReflectApply(__nativePromiseCatch, promise, [
                onRejected
              ]);
            }
          };
          if (typeof __nativePromiseFinally === "function") {
            wrapped.finally = function (onFinally) {
              return __nativeReflectApply(__nativePromiseFinally, promise, [
                onFinally
              ]);
            };
          }
          return __nativeFreeze(wrapped);
        }

        function __decentProxy(pluginId, generation, bridgeToken, path, method, query, body, contentType, gzip) {
          const requestId = "__decent_proxy_" + __decentProxyNonce + "_" + (++__decentProxySeq);
          const promise = new __NativePromise((resolve, reject) => {
            const pendingByPlugin = __pendingDecentProxyByPlugin(pluginId);
            __mapSet(pendingByPlugin, requestId, { generation: generation, resolve: resolve, reject: reject });
            try {
              __sendHostMessage({
                pluginId: pluginId,
                generation: generation,
                bridgeToken: bridgeToken,
                type: "decentProxy",
                requestId: requestId,
                path: path,
                method: method,
                query: query,
                body: body,
                contentType: contentType,
                gzip: gzip
              });
            } catch (e) {
              __mapDelete(pendingByPlugin, requestId);
              reject(e);
            }
          });
          return __wrapDecentProxyPromise(promise);
        }

        function __localApi(pluginId, generation, bridgeToken, path, method, body, contentType) {
          const requestId = "__local_api_" + __decentProxyNonce + "_" + (++__decentProxySeq);
          const promise = new __NativePromise((resolve, reject) => {
            const pendingByPlugin = __pendingDecentProxyByPlugin(pluginId);
            __mapSet(pendingByPlugin, requestId, { generation: generation, resolve: resolve, reject: reject });
            try {
              __sendHostMessage({
                pluginId: pluginId,
                generation: generation,
                bridgeToken: bridgeToken,
                type: "localApi",
                requestId: requestId,
                path: path,
                method: method,
                body: body,
                contentType: contentType
              });
            } catch (e) {
              __mapDelete(pendingByPlugin, requestId);
              reject(e);
            }
          });
          return __wrapDecentProxyPromise(promise);
        }

        function __discoveryBrowse(pluginId, generation, bridgeToken, options) {
          const requestId = "__discovery_" + __decentProxyNonce + "_" + (++__decentProxySeq);
          const promise = new __NativePromise((resolve, reject) => {
            const pendingByPlugin = __pendingDecentProxyByPlugin(pluginId);
            __mapSet(pendingByPlugin, requestId, { generation: generation, resolve: resolve, reject: reject });
            try {
              __sendHostMessage({
                pluginId: pluginId,
                generation: generation,
                bridgeToken: bridgeToken,
                type: "discoveryBrowse",
                requestId: requestId,
                options: options
              });
            } catch (e) {
              __mapDelete(pendingByPlugin, requestId);
              reject(e);
            }
          });
          return __wrapDecentProxyPromise(
            __nativeReflectApply(__nativePromiseThen, promise, [
              (response) => response.services
            ])
          );
        }

        function __completeDecentProxyRequest(pluginId, requestId, response) {
          const pendingByPlugin = __mapGet(__pendingDecentProxyRequests, pluginId);
          if (!pendingByPlugin) return;
          const pending = __mapGet(pendingByPlugin, requestId);
          if (!pending) return;
          __mapDelete(pendingByPlugin, requestId);
          if (__nativeReflectApply(__nativeMapSize, pendingByPlugin, []) === 0) {
            __mapDelete(__pendingDecentProxyRequests, pluginId);
          }
          if (response && response.error) {
            const error = new __NativeError(response.error);
            if (response.code) error.code = response.code;
            pending.reject(error);
            return;
          }
          pending.resolve(response);
        }

        function __cancelDecentProxyRequestsForPlugin(pluginId, error) {
          const pendingByPlugin = __mapGet(__pendingDecentProxyRequests, pluginId);
          if (!pendingByPlugin) return;
          __mapDelete(__pendingDecentProxyRequests, pluginId);
          __mapForEach(pendingByPlugin, (pending) => {
            pending.reject(new __NativeError(error));
          });
        }

        function __cancelAllDecentProxyRequests(error) {
          const pluginIds = [];
          __mapForEach(__pendingDecentProxyRequests, (_, pluginId) => {
            pluginIds[pluginIds.length] = pluginId;
          });
          for (let i = 0; i < pluginIds.length; i++) {
            __cancelDecentProxyRequestsForPlugin(pluginIds[i], error);
          }
        }

        __pinGlobal("__reaprimePluginBridge", __nativeFreeze({
          decentProxy: __decentProxy,
          localApi: __localApi,
          discoveryBrowse: __discoveryBrowse,
          completeDecentProxyRequest: __completeDecentProxyRequest,
          cancelForPlugin: __cancelDecentProxyRequestsForPlugin,
          cancelAll: __cancelAllDecentProxyRequests
        }));
        
        function __sendApiResponse(bridgeToken, generation, requestId, response) {
          __sendHostMessage({
            bridgeToken: bridgeToken,
            generation: generation,
            type: "httpResponse",
            requestId: requestId,
            payload: response
          });
        }

        function __sendApiError(bridgeToken, generation, requestId, error) {
          __sendApiResponse(bridgeToken, generation, requestId, {
            status: 500,
            headers: { "Content-Type": "application/json" },
            body: __nativeJsonStringify({ error: __NativeString(error) })
          });
        }

        __pinGlobal("__dispatchPluginHttp", function (bridgeToken, generation, requestId, event) {
          const plugin = __plugin;
          if (!plugin || typeof plugin.__httpRequestHandler !== "function") return;
          try {
            const response = plugin.__httpRequestHandler(event);
            if (response && typeof response.then === "function") {
              const promise = __nativeReflectApply(
                __nativePromiseResolve,
                __NativePromise,
                [response]
              );
              __nativeReflectApply(__nativePromiseThen, promise, [
                (result) => __sendApiResponse(bridgeToken, generation, requestId, result),
                (error) => __sendApiError(bridgeToken, generation, requestId, error)
              ]);
            } else if (response) {
              __sendApiResponse(bridgeToken, generation, requestId, response);
            }
          } catch (error) {
            __sendApiError(bridgeToken, generation, requestId, error);
          }
        });

        // Provide btoa function if not available
        if (typeof globalThis.btoa === 'undefined') {
            globalThis.btoa = function (input) {
              // 1. Convert to string (per spec)
              const str = String(input);

              // 2. Reject non-Latin-1 characters
              for (let i = 0; i < str.length; i++) {
                if (str.charCodeAt(i) > 0xFF) {
                  throw new DOMException(
                    "The string to be encoded contains characters outside of the Latin1 range.",
                    "InvalidCharacterError"
                  );
                }
              }

              const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
              let output = "";
              let i = 0;

              // 3. Encode
              while (i < str.length) {
                const byte1 = str.charCodeAt(i++);
                const byte2 = i < str.length ? str.charCodeAt(i++) : undefined;
                const byte3 = i < str.length ? str.charCodeAt(i++) : undefined;

                const enc1 = byte1 >> 2;
                const enc2 = ((byte1 & 0x03) << 4) | (byte2 !== undefined ? byte2 >> 4 : 0);
                const enc3 = byte2 !== undefined
                  ? ((byte2 & 0x0f) << 2) | (byte3 !== undefined ? byte3 >> 6 : 0)
                  : 64;
                const enc4 = byte3 !== undefined ? (byte3 & 0x3f) : 64;

                output +=
                  chars.charAt(enc1) +
                  chars.charAt(enc2) +
                  (enc3 === 64 ? "=" : chars.charAt(enc3)) +
                  (enc4 === 64 ? "=" : chars.charAt(enc4));
              }

              return output;
            };
        }

        if (typeof globalThis.atob === 'undefined') {
          globalThis.atob = function (input) {
            const chars =
              "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
            const str = String(input).replace(/[\t\n\f\r ]/g, "");
            const clean = str.length % 4 === 0 ? str.replace(/==?$/, "") : str;
            if (clean.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(clean)) {
              throw new Error("The string to be decoded is not correctly encoded.");
            }
            let output = "";
            let buffer = 0;
            let bits = 0;
            for (let i = 0; i < clean.length; i++) {
              buffer = (buffer << 6) | chars.indexOf(clean.charAt(i));
              bits += 6;
              if (bits >= 8) {
                bits -= 8;
                output += String.fromCharCode((buffer >> bits) & 0xff);
              }
            }
            return output;
          };
        }

        __pinGlobal("__dispatchToPlugin", function (evt) {
          const plugin = __plugin;
          if (!plugin || typeof plugin.onEvent !== "function") return;
          try {
            plugin.onEvent(evt);
          } catch (e) {
            console.error("Plugin error", e);
          }
        });

        // Timer bridge: JS holds callbacks, Dart owns real Timers.
        const __timers = new Map();
        let __timerSeq = 0;
        __pinGlobal("__debugTimerCount", () => __timers.size);
        __pinGlobal("__debugPendingCounts", () => {
          let decentProxy = 0;
          __mapForEach(__pendingDecentProxyRequests, (pending) => {
            decentProxy += pending.size;
          });
          return {
            decentProxy: decentProxy,
            transport: __transportPending.size,
            devices: __devicePending.size,
            timers: __timers.size
          };
        });
        globalThis.__timerSet = function (bridgeToken, generation, callback, delay) {
          const id = ++__timerSeq;
          __mapSet(__timers, id, { bridgeToken: bridgeToken, generation: generation, callback: callback });
          __sendHostMessage({
            bridgeToken: bridgeToken,
            generation: generation,
            type: "timerSet",
            timerId: id,
            delay: __nativeMathMax(0, __nativeMathTrunc(__NativeNumber(delay) || 0))
          });
          return id;
        };
        globalThis.__timerClear = function (bridgeToken, id) {
          const record = __mapGet(__timers, id);
          if (record && record.bridgeToken === bridgeToken && __mapDelete(__timers, id)) {
            __sendHostMessage({
              bridgeToken: bridgeToken,
              generation: record.generation,
              type: "timerClear",
              timerId: id
            });
          }
        };
        __pinGlobal("__fireTimer", function (id) {
          const record = __mapGet(__timers, id);
          if (!record) return;
          try {
            record.callback();
          } finally {
            __mapDelete(__timers, id);
          }
        });
        __pinGlobal("__cancelTimersForBridgeToken", function (bridgeToken) {
          __mapForEach(__timers, (record, id) => {
            if (record.bridgeToken === bridgeToken) __mapDelete(__timers, id);
          });
        });
        __pinGlobal("__cancelAllTimers", function () {
          __mapClear(__timers);
        });

        const __transportListeners = new Map();
        const __transportPending = new Map();
        function __sendTransportMessage(message) {
          __nativeSendMessage("transport", __nativeJsonStringify(message));
        }
        __pinGlobal("__transportRequest", function (
          bridgeToken,
          generation,
          requestId,
          type,
          payload,
          deviceRegistrationHandle,
          deviceInvocationId
        ) {
          const message = {
            bridgeToken: bridgeToken,
            generation: generation,
            requestId: requestId,
            type: type,
            payload: payload
          };
          if (typeof deviceRegistrationHandle === "string" &&
              typeof deviceInvocationId === "string") {
            message.deviceRegistrationHandle = deviceRegistrationHandle;
            message.deviceInvocationId = deviceInvocationId;
          }
          __sendTransportMessage(message);
        });
        __pinGlobal("__transportRegister", function (requestId, entry) {
          __mapSet(__transportPending, requestId, entry);
        });
        __pinGlobal("__transportSetListener", function (handle, pluginId, listener) {
          __mapSet(__transportListeners, handle, { pluginId: pluginId, listener: listener });
        });
        __pinGlobal("__transportRemoveListener", function (handle) {
          __mapDelete(__transportListeners, handle);
        });
        __pinGlobal("__handleTransportReply", function (msg) {
          const pending = __mapGet(__transportPending, msg.requestId);
          if (!pending || pending.bridgeToken !== msg.bridgeToken) return;
          __mapDelete(__transportPending, msg.requestId);
          if (msg.error) {
            const error = new __NativeError(msg.error);
            if (msg.code) error.code = msg.code;
            pending.reject(error);
            return;
          }
          pending.resolve(msg.result || {});
        });
        __pinGlobal("__dispatchTransportEvent", function (pluginId, handle, event) {
          const record = __mapGet(__transportListeners, handle);
          if (!record || record.pluginId !== pluginId || !record.listener) return;
          try {
            record.listener(event);
          } catch (e) {
            console.error("Transport listener error", pluginId, e);
          }
        });
        __pinGlobal("__rejectTransportPendingForToken", function (bridgeToken, error) {
          __mapForEach(__transportPending, (pending, requestId) => {
            if (pending.bridgeToken !== bridgeToken) return;
            __mapDelete(__transportPending, requestId);
            pending.reject(new __NativeError(error));
          });
        });
        __pinGlobal("__rejectAllTransportPending", function (error) {
          __mapForEach(__transportPending, (pending) => {
            pending.reject(new __NativeError(error));
          });
          __mapClear(__transportPending);
        });
        __pinGlobal("__clearTransportListenersForPlugin", function (pluginId) {
          __mapForEach(__transportListeners, (record, handle) => {
            if (record.pluginId === pluginId) __mapDelete(__transportListeners, handle);
          });
        });
        __pinGlobal("__clearAllTransportListeners", function () {
          __mapClear(__transportListeners);
        });

        const __devicePending = new Map();
        const __deviceHandlers = new Map();
        function __isBoxedNumericValue(value) {
          if (value === null || typeof value !== "object") return false;
          try {
            __nativeReflectApply(__nativeNumberValueOf, value, []);
            return true;
          } catch (_) {}
          if (__nativeBigIntValueOf !== null) {
            try {
              __nativeReflectApply(__nativeBigIntValueOf, value, []);
              return true;
            } catch (_) {}
          }
          return false;
        }
        function __deviceJsonValue(key, value) {
          if ((typeof value === "number" && !__nativeNumberIsFinite(value)) || typeof value === "bigint" || __isBoxedNumericValue(value)) {
            const error = new __NativeError("Device payload numbers must be finite, unboxed and not BigInt");
            error.code = "invalid_argument";
            throw error;
          }
          return value;
        }
        function __sendDeviceMessage(message, replacer) {
          __nativeSendMessage("devices", __nativeJsonStringify(message, replacer));
        }
        __pinGlobal("__deviceRequest", function (bridgeToken, generation, requestId, type, payload, deviceInvocationId) {
          try {
            const message = {
              bridgeToken: bridgeToken,
              generation: generation,
              requestId: requestId,
              type: type,
              payload: payload
            };
            if (typeof deviceInvocationId === "string") {
              message.deviceInvocationId = deviceInvocationId;
            }
            __sendDeviceMessage(message, __deviceJsonValue);
          } catch (error) {
            __mapDelete(__devicePending, requestId);
            throw error;
          }
        });
        __pinGlobal("__deviceRegisterPending", function (requestId, entry) {
          __mapSet(__devicePending, requestId, entry);
        });
        __pinGlobal("__deviceSetHandlers", function (handle, entry) {
          __mapSet(__deviceHandlers, handle, entry);
        });
        __pinGlobal("__deviceRemoveHandlers", function (handle) {
          __mapGet(__deviceHandlers, handle)?.dispose?.();
          __mapDelete(__deviceHandlers, handle);
        });
        __pinGlobal("__deviceHasHandler", function (handle, pluginId, generation, operation) {
          const entry = __mapGet(__deviceHandlers, handle);
          return !!entry && entry.pluginId === pluginId && entry.generation === generation &&
            typeof entry.handlers[operation] === "function";
        });
        __pinGlobal("__handleDeviceReply", function (msg) {
          const pending = __mapGet(__devicePending, msg.requestId);
          if (!pending || pending.bridgeToken !== msg.bridgeToken) return;
          __mapDelete(__devicePending, msg.requestId);
          if (msg.error) {
            const error = new __NativeError(msg.error);
            if (msg.code) error.code = msg.code;
            pending.reject(error);
            return;
          }
          pending.resolve(msg.result || {});
        });
        __pinGlobal("__dispatchDeviceInvocation", function (pluginId, generation, handle, invocationId, operation, payload) {
          const entry = __mapGet(__deviceHandlers, handle);
          if (!entry || entry.pluginId !== pluginId || entry.generation !== generation) return;
          const handler = entry.handlers[operation];
          if (typeof handler !== "function") {
            __sendDeviceMessage({
              bridgeToken: entry.bridgeToken,
              generation: generation,
              type: "invocationResult",
              payload: { invocationId: invocationId, error: "Missing device " + operation + " handler" }
            });
            return;
          }
          try {
            const handlerResult = operation === "connect"
              ? handler(entry.connectTransport(invocationId, payload), invocationId)
              : operation === "setGrindSetting"
              ? handler(payload.setting, invocationId)
              : operation === "setRpm"
              ? handler(payload.rpm, invocationId)
              : handler(payload, invocationId);
            const promise = __nativeReflectApply(
              __nativePromiseResolve,
              __NativePromise,
              [handlerResult]
            );
            __nativeReflectApply(__nativePromiseThen, promise, [
              (result) => {
                __sendDeviceMessage({
                  bridgeToken: entry.bridgeToken,
                  generation: generation,
                  type: "invocationResult",
                  payload: { invocationId: invocationId, result: result }
                });
              },
              (error) => {
                __sendDeviceMessage({
                  bridgeToken: entry.bridgeToken,
                  generation: generation,
                  type: "invocationResult",
                  payload: { invocationId: invocationId, error: __NativeString(error) }
                });
              }
            ]);
          } catch (error) {
            __sendDeviceMessage({
              bridgeToken: entry.bridgeToken,
              generation: generation,
              type: "invocationResult",
              payload: { invocationId: invocationId, error: __NativeString(error) }
            });
          }
        });
        __pinGlobal("__rejectDevicePendingForToken", function (bridgeToken, error) {
          __mapForEach(__devicePending, (pending, requestId) => {
            if (pending.bridgeToken !== bridgeToken) return;
            __mapDelete(__devicePending, requestId);
            pending.reject(new __NativeError(error));
          });
        });
        __pinGlobal("__rejectAllDevicePending", function (error) {
          __mapForEach(__devicePending, (pending) => pending.reject(new __NativeError(error)));
          __mapClear(__devicePending);
        });
        __pinGlobal("__clearDeviceHandlersForPlugin", function (pluginId) {
          __mapForEach(__deviceHandlers, (entry, handle) => {
            if (entry.pluginId === pluginId) {
              entry.dispose?.();
              __mapDelete(__deviceHandlers, handle);
            }
          });
        });
        __pinGlobal("__clearAllDeviceHandlers", function () {
          __mapForEach(__deviceHandlers, entry => entry.dispose?.());
          __mapClear(__deviceHandlers);
        });

        let __notificationSeq = 0;
        __pinGlobal("host", __nativeFreeze({
          log(bridgeToken, generation, message) {
            __sendHostMessage({
              bridgeToken: bridgeToken,
              generation: generation,
              type: "log",
              payload: { message: __NativeString(message) }
            });
          },
          emit(bridgeToken, generation, eventName, payload) {
            __sendHostMessage({
              bridgeToken: bridgeToken,
              generation: generation,
              type: "emit",
              event: eventName,
              payload: payload
            });
          },
          notify(bridgeToken, generation, payload) {
            const requestId = "notice_" + (++__notificationSeq);
            __sendHostMessage({bridgeToken, generation, requestId, type: "notification", payload});
            return requestId;
          },
          dismissNotification(bridgeToken, generation, id) {
            __sendHostMessage({bridgeToken, generation, type: "notificationDismiss", payload: id ?? null});
          },
          storage(bridgeToken, generation, command) {
            __sendHostMessage({
              bridgeToken: bridgeToken,
              generation: generation,
              type: "pluginStorage",
              payload: command
            });
          },
          permissionDenied(bridgeToken, generation, permission) {
            __sendHostMessage({
              bridgeToken: bridgeToken,
              generation: generation,
              type: "permissionDenied",
              payload: permission
            });
          }
        }), true);
      })();
  '''),
    );

    _requireBootstrap(
      js.evaluate(r'''
      (function () {
        "use strict";
        const __pinGlobal = (name, value, enumerable = false) => {
          Object.defineProperty(globalThis, name, {
            get: () => value,
            set: undefined,
            enumerable: enumerable,
            configurable: false
          });
        };

        const nativeSendMessage = sendMessage;
        const nativeJsonStringify = JSON.stringify.bind(JSON);
        const nativeJsonParse = JSON.parse.bind(JSON);
        const nativeReflectApply = Reflect.apply.bind(Reflect);
        const nativeMapGet = Map.prototype.get;
        const nativeMapSet = Map.prototype.set;
        const nativeMapDelete = Map.prototype.delete;
        const nativeMapClear = Map.prototype.clear;
        const nativeMapForEach = Map.prototype.forEach;
        const nativeToLowerCase = String.prototype.toLowerCase;
        const NativeMap = Map;
        const NativePromise = Promise;
        const NativeError = Error;
        const mapGet = (map, key) => nativeReflectApply(nativeMapGet, map, [key]);
        const mapSet = (map, key, value) => nativeReflectApply(nativeMapSet, map, [key, value]);
        const mapDelete = (map, key) => nativeReflectApply(nativeMapDelete, map, [key]);
        const lowerCase = (value) => nativeReflectApply(nativeToLowerCase, String(value), []);
        let _fetchSeq = 0;
        const _pendingFetches = new NativeMap();

        function makeHeaders(headersObj) {
          const map = new NativeMap();
          for (const k in headersObj || {}) {
            mapSet(map, lowerCase(k), String(headersObj[k]));
          }
          return {
            get(name) {
              return mapGet(map, lowerCase(name)) ?? null;
            }
          };
        }

        globalThis.__fetchFor = function (bridgeToken, generation, input, init = {}) {
          const id = ++_fetchSeq;
          return new NativePromise((resolve, reject) => {
            if (!bridgeToken) {
              reject(new NativeError("fetch is only available to plugins"));
              return;
            }
            mapSet(_pendingFetches, id, { bridgeToken: bridgeToken, generation: generation, resolve: resolve, reject: reject });

            nativeSendMessage("fetch", nativeJsonStringify({
              id,
              bridgeToken,
              generation,
              url: String(input),
              method: init.method || "GET",
              headers: init.headers || {},
              body: init.body ?? null
            }));
          });
        };

        globalThis.fetch = function fetch(input, init = {}) {
          return globalThis.__fetchFor(null, 0, input, init);
        };

        __pinGlobal("__handleFetchResponse", function (msg) {
          const pending = mapGet(_pendingFetches, msg.id);
          if (!pending) return;
          mapDelete(_pendingFetches, msg.id);

          if (msg.error) {
            pending.reject(new NativeError(msg.error));
            return;
          }

          const headers = makeHeaders(msg.headers);

          const response = {
            status: msg.status,
            ok: msg.status >= 200 && msg.status < 300,
            headers,
            text: async () => msg.body ?? "",
            json: async () => nativeJsonParse(msg.body ?? "null")
          };
          pending.resolve(response);
        });

        __pinGlobal("__cancelFetchesForBridgeToken", function (bridgeToken, error) {
          nativeReflectApply(nativeMapForEach, _pendingFetches, [(pending, id) => {
            if (pending.bridgeToken !== bridgeToken) return;
            mapDelete(_pendingFetches, id);
            pending.reject(new NativeError(error));
          }]);
        });

        __pinGlobal("__debugPendingFetchCount", () => _pendingFetches.size);

        __pinGlobal("__cancelAllFetches", function (error) {
          nativeReflectApply(nativeMapForEach, _pendingFetches, [(pending) => {
            pending.reject(new NativeError(error));
          }]);
          nativeReflectApply(nativeMapClear, _pendingFetches, []);
        });

        const hostGlobalNames = Object.getOwnPropertyNames(globalThis).filter(
          (name) => (name.startsWith("__") && !name.startsWith("__NATIVE_FLUTTER_JS__")) ||
            name === "host" || name === "fetch" || name === "sendMessage"
        );
        __pinGlobal("__lockPluginHostBridge", function () {
          if (globalThis.__reaprimePluginHostBridge) return;
          __pinGlobal("__reaprimePluginHostBridge", Object.freeze({
            log: globalThis.host.log,
            emit: globalThis.host.emit,
            notify: globalThis.host.notify,
            dismissNotification: globalThis.host.dismissNotification,
            storage: globalThis.host.storage,
            permissionDenied: globalThis.host.permissionDenied,
            fetch: globalThis.__fetchFor,
            timerSet: globalThis.__timerSet,
            timerClear: globalThis.__timerClear,
            transportRequest: globalThis.__transportRequest,
            deviceRequest: globalThis.__deviceRequest
          }));
          for (const name of [...hostGlobalNames, "globalThis"]) {
            const descriptor = Object.getOwnPropertyDescriptor(globalThis, name);
            if (!descriptor || !descriptor.configurable) continue;
            if ("value" in descriptor) {
              __pinGlobal(name, descriptor.value, descriptor.enumerable);
            } else {
              Object.defineProperty(globalThis, name, { configurable: false });
            }
          }
        });
      })();
    '''),
    );

    js.onMessage("host", (raw) {
      try {
        _log.finest("receiving: ${_withoutBridgeToken(raw)}");
        final msg = raw as Map<String, dynamic>;
        final pluginId = _pluginIdForBridgeMessage(realm, msg, 'host');

        if (pluginId == null) {
          return;
        }

        final operation = _handleMessageSafely(pluginId, msg);
        final generation = _messageGeneration(pluginId, msg);
        if (msg['type'] == 'pluginStorage' && generation != null) {
          _trackPluginStorageOperation(pluginId, generation, operation);
        } else {
          unawaited(operation);
        }
      } catch (e, st) {
        _log.warning("Invalid JS message", e, st);
      }
    });

    js.onMessage("fetch", (raw) {
      try {
        final msg = raw as Map<String, dynamic>;
        final pluginId = _pluginIdForBridgeMessage(realm, msg, 'fetch');
        if (pluginId != null) {
          unawaited(_handleFetchSafely(pluginId, msg));
        }
      } catch (e, st) {
        _log.warning("Invalid fetch message", e, st);
      }
    });

    js.onMessage("transport", (raw) {
      try {
        final msg = raw as Map<String, dynamic>;
        final pluginId = _pluginIdForBridgeMessage(realm, msg, 'transport');
        if (pluginId != null) {
          unawaited(_handleTransportSafely(pluginId, msg));
        }
      } catch (e, st) {
        _log.warning("Invalid transport message", e, st);
      }
    });

    js.onMessage("devices", (raw) {
      try {
        final msg = raw as Map<String, dynamic>;
        final pluginId = _pluginIdForBridgeMessage(realm, msg, 'devices');
        if (pluginId != null) {
          final operation = _handleDeviceMessage(pluginId, msg);
          if (msg['type'] == 'bindDriver') {
            final pending = _bleRegistrations.putIfAbsent(pluginId, () => {});
            pending.add(operation);
            unawaited(
              operation.whenComplete(() {
                pending.remove(operation);
                if (pending.isEmpty) _bleRegistrations.remove(pluginId);
              }),
            );
          } else {
            unawaited(operation);
          }
        }
      } catch (e, st) {
        _log.warning("Invalid plugin device message", e, st);
      }
    });
  }

  void _requireBootstrap(JsEvalResult result) {
    if (result.isError) {
      throw StateError('Plugin realm bootstrap failed: ${result.stringResult}');
    }
  }

  Future<void> _handleMessageSafely(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    final retiringStorageWrite = _isRetiringPluginStorageWrite(pluginId, msg);
    if (_lifecycle != PluginManagerLifecycle.active && !retiringStorageWrite) {
      return;
    }
    try {
      final type = msg['type'];
      if (type == 'log') {
        if (_messageGeneration(pluginId, msg) != _pluginGenerations[pluginId] ||
            !_plugins.containsKey(pluginId)) {
          return;
        }
        if (_hasPermission(pluginId, PluginPermissions.log)) {
          _log.finest("[JS:$pluginId] ${msg['payload']?['message']}");
        }
        return;
      }
      await Future<void>.delayed(Duration.zero);
      if (type == 'decentProxy') {
        await _handleDecentProxyMessage(pluginId, msg);
        return;
      }
      if (type == 'localApi') {
        await _handleLocalApiMessage(pluginId, msg);
        return;
      }
      if (type == 'discoveryBrowse') {
        await _handleDiscoveryMessage(pluginId, msg);
        return;
      }
      if (!_isCurrentPluginMessage(pluginId, msg) && !retiringStorageWrite) {
        return;
      }
      if (type == 'httpResponse') {
        if (_hasPermission(pluginId, PluginPermissions.api)) {
          _handlePluginApiResponse(pluginId, msg);
        }
        return;
      }
      final permission = switch (type) {
        'emit' => PluginPermissions.emit,
        'notification' ||
        'notificationDismiss' => PluginPermissions.notifications,
        'pluginStorage' => PluginPermissions.pluginStorage,
        _ => null,
      };
      if (permission == null || _hasPermission(pluginId, permission)) {
        await _handleMessage(pluginId, msg);
      }
    } catch (e, st) {
      _log.warning("Error handling message from $pluginId", e, st);
    }
  }

  Future<void> _handleFetchSafely(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    await Future<void>.delayed(Duration.zero);
    if (_lifecycle != PluginManagerLifecycle.active) return;
    try {
      await _handleFetch(pluginId, msg);
    } catch (e, st) {
      _log.warning("Invalid fetch message", e, st);
    }
  }

  Future<void> _handleTransportSafely(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    await Future<void>.delayed(Duration.zero);
    final generation = msg['generation'];
    final cleanupTransportClose =
        msg['type'] == 'close' &&
        generation is num &&
        _isDeviceDisconnectCleanup(pluginId, generation.toInt()) &&
        _plugins[pluginId]?.state == PluginRuntimeState.stopping;
    if (_lifecycle != PluginManagerLifecycle.active && !cleanupTransportClose) {
      return;
    }
    try {
      await _handleTransportMessage(pluginId, msg);
    } catch (e, st) {
      _log.warning("Invalid transport message", e, st);
    }
  }

  Future<void> _handleDeviceMessage(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    await Future<void>.delayed(Duration.zero);
    final bridgeToken = msg['bridgeToken'];
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    final type = msg['type'];
    final payload = msg['payload'];
    if (payload is! Map) return;
    final data = Map<String, dynamic>.from(payload);
    final invocationId = data['invocationId'];
    final pending = invocationId is String
        ? _pendingDeviceInvocations[invocationId]
        : null;
    final registrationHandle = data['registrationHandle'];
    final actualBleRegistrationHandle =
        type == 'gatt' && registrationHandle is String
        ? bleService.registrationHandleFor(
            pluginId,
            generation,
            registrationHandle,
          )
        : null;
    final capability = data['capability'];
    final cleanupGatt =
        type == 'gatt' &&
        actualBleRegistrationHandle != null &&
        _hasCleanupWindow(
          pluginId,
          generation,
          actualBleRegistrationHandle,
          capability is String ? capability : null,
        );
    final timedOut = invocationId is String
        ? _timedOutDeviceInvocations[invocationId]
        : null;
    final settledTimedOutInvocation =
        timedOut != null &&
        timedOut.pluginId == pluginId &&
        timedOut.generation == generation;
    final cleanupInvocation =
        type == 'invocationResult' &&
        (pending != null || settledTimedOutInvocation) &&
        ((pending?.operation ?? timedOut?.operation) ==
                PluginDeviceOperation.connect ||
            (pending?.operation ?? timedOut?.operation) ==
                PluginDeviceOperation.disconnect ||
            (pending?.operation ?? timedOut?.operation) ==
                PluginDeviceOperation.bleEvent) &&
        _isDeviceDisconnectCleanup(pluginId, generation);
    if (_lifecycle != PluginManagerLifecycle.active &&
        !cleanupInvocation &&
        !cleanupGatt &&
        !settledTimedOutInvocation) {
      if (type != 'invocationResult' && type != 'gatt') {
        final requestId = msg['requestId'];
        if (requestId is String) {
          _replyDevice(
            pluginId,
            requestId,
            bridgeToken,
            error: 'Plugin device session retired',
            code: 'stale_session',
          );
        }
      } else if (type == 'gatt') {
        final requestId = msg['requestId'];
        if (requestId is String) {
          _replyDevice(
            pluginId,
            requestId,
            bridgeToken,
            error: 'GATT operation refused during host maintenance',
            code: 'maintenance',
          );
        }
      }
      return;
    }
    if (type == 'invocationResult') {
      if (invocationId is String) {
        _timedOutDeviceConnects.removeWhere(
          (key, ids) =>
              key.$1 == pluginId && ids.remove(invocationId) && ids.isEmpty,
        );
        final attempt = _deviceConnectAttempts[invocationId];
        if (attempt != null &&
            attempt.pluginId == pluginId &&
            attempt.generation == generation) {
          _deviceConnectAttempts.remove(invocationId);
          _transportService.finishDeviceConnect(
            attempt.pluginId,
            attempt.generation,
            attempt.registrationHandle,
            invocationId,
          );
        }
      }
      if ((generation != _pluginGenerations[pluginId] ||
              _plugins[pluginId]?.isAlive != true) &&
          !cleanupInvocation &&
          !settledTimedOutInvocation) {
        return;
      }
      _completeDeviceInvocation(pluginId, generation, data);
      return;
    }
    if ((generation != _pluginGenerations[pluginId] ||
            _plugins[pluginId]?.isAlive != true) &&
        !cleanupGatt) {
      return;
    }
    final requestId = msg['requestId'];
    if (requestId is! String) return;

    try {
      final registrationHandle = data['registrationHandle'];
      if (registrationHandle is! String) {
        throw const PluginDeviceException('Invalid registration handle');
      }
      switch (type) {
        case 'bindDriver':
          final declarations = _plugins[pluginId]!.manifest.drivers.where(
            (driver) => driver.id == data['driverId'],
          );
          if (declarations.isEmpty ||
              !_deviceHasHandler(
                pluginId,
                generation,
                registrationHandle,
                'create',
              )) {
            throw const PluginDeviceException(
              'BLE factory must name a declared driver',
            );
          }
          bleService.registry.register(
            pluginId: pluginId,
            generation: generation,
            declaration: declarations.single,
            factoryHandle: registrationHandle,
            permissions: _plugins[pluginId]!.manifest.permissions,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'gatt':
          if (actualBleRegistrationHandle == null) {
            throw const PluginBleException(
              'stale_session',
              'Unknown BLE binding',
            );
          }
          final authority = data['authority'];
          final operation = data['operation'];
          final args = data['args'];
          if (authority is! String || operation is! String || args is! Map) {
            throw const PluginBleException(
              'invalid_argument',
              'Invalid GATT request',
            );
          }
          final admissionResult = cleanupGatt
              ? admission.tryAcquireCleanupOperation(
                  HostOperationKind.bleCleanup,
                )
              : admission.tryAcquireHostOperation(HostOperationKind.gatt);
          if (admissionResult.isRefused) {
            throw const PluginBleException(
              'maintenance',
              'GATT operation refused during host maintenance',
            );
          }
          final lease = admissionResult.value!;
          late final ({Future<Object?> result, Future<void> settlement}) call;
          try {
            call = bleService.callWithSettlement(
              pluginId,
              generation,
              actualBleRegistrationHandle,
              authority,
              operation,
              Map<String, dynamic>.from(args),
            );
          } catch (_) {
            admission.release(lease);
            rethrow;
          }
          final backendSettlement = _c11FaultCallerSettlesBackend
              ? call.result.then<void>(
                  (_) {},
                  onError: (Object _, StackTrace _) {},
                )
              : call.settlement;
          unawaited(admission.trackBackend(lease, backendSettlement));
          final value = await call.result;
          _replyDevice(
            pluginId,
            requestId,
            bridgeToken,
            result: {'value': value},
          );
        case 'blePublish':
          final snapshot = data['snapshot'];
          final sample = data['sample'];
          if (snapshot is! Map || (sample != null && sample is! String)) {
            throw const PluginBleException(
              'invalid_argument',
              'Invalid BLE snapshot',
            );
          }
          bleService.publish(
            pluginId,
            generation,
            registrationHandle,
            Map<String, dynamic>.from(snapshot),
            data['session'] as String?,
            sample: sample as String?,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'blePublishInfo':
          final info = data['info'];
          if (info is! Map) {
            throw const PluginBleException(
              'invalid_argument',
              'Invalid BLE info',
            );
          }
          bleService.publishInfo(
            pluginId,
            generation,
            registrationHandle,
            Map<String, dynamic>.from(info),
            data['session'] as String?,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'bleDisconnected':
          bleService.reportDisconnected(
            pluginId,
            generation,
            registrationHandle,
            data['session'] as String?,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'register':
          final definition = data['definition'];
          if (definition is! Map) {
            throw const PluginDeviceException(
              'Invalid plugin device definition',
            );
          }
          final typedDefinition = Map<String, dynamic>.from(definition);
          final driverId = typedDefinition['driverId'];
          final declarations = _plugins[pluginId]!.manifest.drivers.where(
            (driver) => driver.id == driverId,
          );
          if (declarations.isEmpty) {
            throw const PluginDeviceException(
              'Device driver is not declared by this plugin',
            );
          }
          final driver = declarations.single;
          if (driver.type == PluginDriverType.scale ||
              driver.type == PluginDriverType.grinder) {
            final requiredHandlers = {
              'connect',
              'disconnect',
              if (driver.capabilities.contains(PluginScaleCapability.tare))
                'tare',
              if (driver.capabilities.contains(
                PluginScaleCapability.timerControl,
              )) ...[
                'startTimer',
                'stopTimer',
                'resetTimer',
              ],
              if (driver.capabilities.contains(
                PluginScaleCapability.displayControl,
              )) ...[
                'sleepDisplay',
                'wakeDisplay',
              ],
              if (driver.grinderCapabilities.contains(
                PluginGrinderCapability.startStop,
              )) ...[
                'start',
                'stop',
              ],
              if (driver.grinderCapabilities.contains(
                PluginGrinderCapability.grindSetting,
              ))
                'setGrindSetting',
              if (driver.grinderCapabilities.contains(
                PluginGrinderCapability.rpmControl,
              ))
                'setRpm',
            };
            for (final operation in PluginDeviceOperation.values) {
              final present = _deviceHasHandler(
                pluginId,
                generation,
                registrationHandle,
                operation.name,
              );
              if (present != requiredHandlers.contains(operation.name)) {
                throw PluginDeviceException(
                  '${driver.type.name} handler ${operation.name} does not match declared capabilities',
                  code: 'invalid_argument',
                );
              }
            }
          }
          final registered = await deviceService.register(
            pluginId: pluginId,
            generation: generation,
            registrationHandle: registrationHandle,
            definition: typedDefinition,
            driver: driver,
            invoke: (operation, parameters) => _invokeDeviceHandler(
              pluginId,
              generation,
              registrationHandle,
              operation,
              parameters,
            ),
          );
          _replyDevice(
            pluginId,
            requestId,
            bridgeToken,
            result: {'deviceId': registered.deviceId},
          );
        case 'publish':
          final snapshot = data['snapshot'];
          if (snapshot is! Map) {
            throw const PluginDeviceException('Invalid plugin device snapshot');
          }
          deviceService.publish(
            pluginId: pluginId,
            generation: generation,
            registrationHandle: registrationHandle,
            snapshot: Map<String, dynamic>.from(snapshot),
            session: data['session'] is String
                ? data['session'] as String
                : null,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'publishInfo':
          final info = data['info'];
          if (info is! Map) {
            throw const PluginDeviceException(
              'Invalid plugin device info',
              code: 'invalid_argument',
            );
          }
          deviceService.publishInfo(
            pluginId: pluginId,
            generation: generation,
            registrationHandle: registrationHandle,
            info: Map<String, dynamic>.from(info),
            session: data['session'] is String
                ? data['session'] as String
                : null,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'reportDisconnected':
          deviceService.reportDisconnected(
            pluginId: pluginId,
            generation: generation,
            registrationHandle: registrationHandle,
            session: data['session'] is String
                ? data['session'] as String
                : null,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        case 'unregister':
          _rejectDeviceInvocations(
            pluginId,
            generation,
            'Plugin device unregistered',
            registrationHandle: registrationHandle,
            excludeOperations: {
              PluginDeviceOperation.connect,
              PluginDeviceOperation.disconnect,
            },
          );
          await deviceService.unregister(
            pluginId: pluginId,
            generation: generation,
            registrationHandle: registrationHandle,
          );
          _replyDevice(pluginId, requestId, bridgeToken, result: const {});
        default:
          throw const PluginDeviceException('Unknown plugin device operation');
      }
    } on PluginBleException catch (error) {
      _replyDevice(
        pluginId,
        requestId,
        bridgeToken,
        error: error.message,
        code: error.code,
      );
    } on PluginDeviceException catch (error) {
      _replyDevice(
        pluginId,
        requestId,
        bridgeToken,
        error: error.message,
        code: error.code,
      );
    } catch (error) {
      _replyDevice(
        pluginId,
        requestId,
        bridgeToken,
        error: error.toString(),
        code: type == 'gatt' ? bleBridgeErrorCode(error) : null,
      );
    }
  }

  void _replyDevice(
    String pluginId,
    String requestId,
    Object? bridgeToken, {
    Map<String, dynamic>? result,
    String? error,
    String? code,
  }) {
    try {
      _realmForReply(pluginId, bridgeToken)?.evaluate(
        'globalThis.__handleDeviceReply('
        '${jsonEncode({'requestId': requestId, 'bridgeToken': ?bridgeToken, 'result': result, 'error': error, 'code': code})});',
      );
    } catch (error, stackTrace) {
      _log.warning('Failed to deliver plugin device reply', error, stackTrace);
    }
  }

  bool _isCleanupWindowOperation(
    String pluginId,
    int generation,
    String registrationHandle,
    PluginDeviceOperation operation,
  ) =>
      operation == PluginDeviceOperation.stop ||
      operation == PluginDeviceOperation.disconnect ||
      (operation == PluginDeviceOperation.bleEvent &&
          _isDeviceDisconnectCleanup(pluginId, generation));

  void _beginCleanupWindow(
    String pluginId,
    int generation,
    String registrationHandle,
    String invocationId,
  ) {
    final key = (pluginId, generation, registrationHandle);
    _cleanupWindows.putIfAbsent(key, () => <String>{}).add(invocationId);
  }

  void _endCleanupWindow(_PendingDeviceInvocation pending) {
    if (!pending.cleanupWindow) return;
    final key = (
      pending.pluginId,
      pending.generation,
      pending.registrationHandle,
    );
    final invocations = _cleanupWindows[key];
    if (invocations == null ||
        !invocations.remove(pending.invocationId) ||
        invocations.isEmpty) {
      _cleanupWindows.remove(key);
    }
  }

  bool _hasCleanupWindow(
    String pluginId,
    int generation,
    String registrationHandle,
    String? invocationId,
  ) =>
      invocationId != null &&
      _cleanupWindows[(pluginId, generation, registrationHandle)]?.contains(
            invocationId,
          ) ==
          true;

  Future<Map<String, dynamic>> _invokeDeviceHandler(
    String pluginId,
    int generation,
    String registrationHandle,
    PluginDeviceOperation operation,
    Map<String, dynamic> payload, {
    bool protocolBoundsConnectStartup = false,
  }) {
    final isCurrent =
        _lifecycle == PluginManagerLifecycle.active &&
        generation == _pluginGenerations[pluginId] &&
        _plugins[pluginId]?.isAlive == true;
    final cleanupDisconnect =
        (operation == PluginDeviceOperation.disconnect ||
            operation == PluginDeviceOperation.bleEvent) &&
        _isDeviceDisconnectCleanup(pluginId, generation);
    if (!isCurrent && !cleanupDisconnect) {
      return Future.error(
        const PluginDeviceException('Plugin generation changed'),
      );
    }
    final cleanupKind = operation == PluginDeviceOperation.stop
        ? HostOperationKind.stop
        : operation == PluginDeviceOperation.disconnect
        ? HostOperationKind.disconnect
        : cleanupDisconnect
        ? HostOperationKind.bleCleanup
        : null;
    HostOperationLease? admissionLease;
    final result = cleanupKind == null
        ? admission.tryAcquireHostOperation(HostOperationKind.pluginDevice)
        : admission.tryAcquireCleanupOperation(cleanupKind);
    if (result.isRefused) {
      return Future.error(
        PluginDeviceException(
          'Plugin device operation refused during host maintenance',
          code: 'maintenance',
        ),
      );
    }
    admissionLease = result.value;
    final retiredConnectInvocations = <String>[];
    if (operation == PluginDeviceOperation.disconnect) {
      final key = (pluginId, generation, registrationHandle);
      retiredConnectInvocations.addAll({
        ...?_timedOutDeviceConnects.remove(key),
        if (payload['session'] is String)
          ..._transportService.deviceConnectInvocations(
            pluginId,
            generation,
            registrationHandle,
          ),
        for (final entry in _deviceConnectAttempts.entries)
          if (entry.value.pluginId == pluginId &&
              entry.value.generation == generation &&
              entry.value.registrationHandle == registrationHandle)
            entry.key,
      });
      for (final connectInvocationId in retiredConnectInvocations) {
        _deviceConnectAttempts.remove(connectInvocationId);
        final nativeBackend = _transportService
            .deviceConnectInvocations(pluginId, generation, registrationHandle)
            .contains(connectInvocationId);
        _transportService.retireDeviceConnect(
          pluginId,
          generation,
          registrationHandle,
          connectInvocationId,
        );
        final pending = _pendingDeviceInvocations.remove(connectInvocationId);
        pending?.timer?.cancel();
        if (pending != null) _endCleanupWindow(pending);
        if (pending != null) {
          _timedOutDeviceInvocations[connectInvocationId] =
              _TimedOutDeviceInvocation(
                pluginId: pending.pluginId,
                generation: pending.generation,
                registrationHandle: pending.registrationHandle,
                operation: pending.operation,
                admissionLease: pending.admissionLease,
                nativeBackend: nativeBackend,
              );
          pending.completer.completeError(
            const PluginDeviceException(
              'Plugin device connect retired',
              code: 'stale_session',
            ),
          );
        }
      }
    }
    final invocationId =
        '${_deviceInvocationNonce}_${pluginId}_${generation}_device_${++_deviceInvocationSequence}';
    final cleanupWindow = _isCleanupWindowOperation(
      pluginId,
      generation,
      registrationHandle,
      operation,
    );
    if (cleanupWindow) {
      _beginCleanupWindow(
        pluginId,
        generation,
        registrationHandle,
        invocationId,
      );
    }
    final completer = Completer<Map<String, dynamic>>();
    final protocolOwnsStartup =
        protocolBoundsConnectStartup &&
        operation == PluginDeviceOperation.connect;
    final timer = protocolOwnsStartup
        ? null
        : Timer(deviceInvocationTimeout, () {
            final pending = _pendingDeviceInvocations.remove(invocationId);
            final nativeBackend =
                pending?.operation == PluginDeviceOperation.connect &&
                _transportService
                    .deviceConnectInvocations(
                      pending!.pluginId,
                      pending.generation,
                      pending.registrationHandle,
                    )
                    .contains(invocationId);
            if (pending != null) _endCleanupWindow(pending);
            if (pending?.operation == PluginDeviceOperation.connect) {
              final key = (
                pending!.pluginId,
                pending.generation,
                pending.registrationHandle,
              );
              _timedOutDeviceConnects
                  .putIfAbsent(key, () => <String>{})
                  .add(invocationId);
              _transportService.retireDeviceConnect(
                pending.pluginId,
                pending.generation,
                pending.registrationHandle,
                invocationId,
              );
            }
            if (pending != null) {
              _timedOutDeviceInvocations[invocationId] =
                  _TimedOutDeviceInvocation(
                    pluginId: pending.pluginId,
                    generation: pending.generation,
                    registrationHandle: pending.registrationHandle,
                    operation: pending.operation,
                    admissionLease: pending.admissionLease,
                    nativeBackend: nativeBackend,
                  );
            }
            pending?.completer.completeError(
              const PluginDeviceException('Plugin device invocation timed out'),
            );
          });
    _pendingDeviceInvocations[invocationId] = _PendingDeviceInvocation(
      invocationId: invocationId,
      pluginId: pluginId,
      generation: generation,
      registrationHandle: registrationHandle,
      operation: operation,
      completer: completer,
      timer: timer,
      cleanupWindow: cleanupWindow,
      admissionLease: admissionLease,
    );
    if (operation == PluginDeviceOperation.connect) {
      _deviceConnectAttempts[invocationId] = (
        pluginId: pluginId,
        generation: generation,
        registrationHandle: registrationHandle,
      );
    }
    try {
      final realm = _realmOf(pluginId, generation);
      if (realm == null) {
        throw const PluginDeviceException('Plugin realm retired');
      }
      realm.evaluate(
        'globalThis.__dispatchDeviceInvocation('
        '${jsonEncode(pluginId)}, $generation, '
        '${jsonEncode(registrationHandle)}, ${jsonEncode(invocationId)}, '
        '${jsonEncode(operation.name)}, ${jsonEncode(payload)});',
      );
    } catch (error) {
      final pending = _pendingDeviceInvocations.remove(invocationId);
      pending?.timer?.cancel();
      if (pending != null) _endCleanupWindow(pending);
      if (operation == PluginDeviceOperation.connect) {
        _deviceConnectAttempts.remove(invocationId);
      }
      if (pending?.admissionLease != null) {
        admission.release(pending!.admissionLease!);
      }
      pending?.completer.completeError(error);
    }
    if (retiredConnectInvocations.isEmpty) return completer.future;
    return _awaitRetiredDeviceConnects(
      completer.future,
      pluginId,
      generation,
      registrationHandle,
      retiredConnectInvocations,
    );
  }

  Future<Map<String, dynamic>> _awaitRetiredDeviceConnects(
    Future<Map<String, dynamic>> invocation,
    String pluginId,
    int generation,
    String registrationHandle,
    List<String> invocationIds,
  ) async {
    Future<void> closeTransports() => Future.wait(
      invocationIds.map(
        (invocationId) => _transportService.closeDeviceConnect(
          pluginId,
          generation,
          registrationHandle,
          invocationId,
        ),
      ),
    );

    try {
      final result = await invocation;
      await closeTransports();
      return result;
    } catch (error, stackTrace) {
      try {
        await closeTransports();
      } catch (_) {}
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      for (final invocationId in invocationIds) {
        _transportService.finishDeviceConnect(
          pluginId,
          generation,
          registrationHandle,
          invocationId,
        );
      }
    }
  }

  void _completeDeviceInvocation(
    String pluginId,
    int generation,
    Map<String, dynamic> payload,
  ) {
    final invocationId = payload['invocationId'];
    if (invocationId is! String) return;
    final pending = _pendingDeviceInvocations[invocationId];
    if (pending == null ||
        pending.pluginId != pluginId ||
        pending.generation != generation) {
      final timedOut = _timedOutDeviceInvocations[invocationId];
      if (timedOut == null ||
          timedOut.pluginId != pluginId ||
          timedOut.generation != generation) {
        return;
      }
      _timedOutDeviceInvocations.remove(invocationId);
      _reconciledTimedOutDeviceInvocations++;
      if (timedOut.operation == PluginDeviceOperation.connect) {
        _transportService.finishDeviceConnect(
          timedOut.pluginId,
          timedOut.generation,
          timedOut.registrationHandle,
          invocationId,
        );
      }
      if (timedOut.admissionLease != null) {
        admission.release(timedOut.admissionLease!);
      }
      _releaseSettledRetainedRealms();
      return;
    }
    _pendingDeviceInvocations.remove(invocationId);
    pending.timer?.cancel();
    _endCleanupWindow(pending);
    if (pending.admissionLease != null) {
      admission.release(pending.admissionLease!);
    }
    final error = payload['error'];
    if (error != null) {
      pending.completer.completeError(PluginDeviceException(error.toString()));
      return;
    }
    if (pending.operation != PluginDeviceOperation.execute &&
        pending.operation != PluginDeviceOperation.create) {
      pending.completer.complete(const {});
      return;
    }
    final result = payload['result'];
    if (result is Map) {
      pending.completer.complete(Map<String, dynamic>.from(result));
    } else {
      pending.completer.completeError(
        const PluginDeviceException(
          'Plugin device handler must return an object',
        ),
      );
    }
  }

  void _reconcileRetiredDeviceInvocations({String? pluginId, int? generation}) {
    final timedOutIds = _timedOutDeviceInvocations.entries
        .where(
          (entry) =>
              (pluginId == null || entry.value.pluginId == pluginId) &&
              (generation == null || entry.value.generation == generation),
        )
        .map((entry) => entry.key)
        .toList();
    for (final invocationId in timedOutIds) {
      final timedOut = _timedOutDeviceInvocations[invocationId]!;
      if (timedOut.nativeBackend) continue;
      _timedOutDeviceInvocations.remove(invocationId);
      if (timedOut.admissionLease != null) {
        admission.release(timedOut.admissionLease!);
      }
      _reconciledTimedOutDeviceInvocations++;
    }
    final pendingIds = _pendingDeviceInvocations.entries
        .where(
          (entry) =>
              (pluginId == null || entry.value.pluginId == pluginId) &&
              (generation == null || entry.value.generation == generation),
        )
        .map((entry) => entry.key)
        .toList();
    for (final invocationId in pendingIds) {
      final pending = _pendingDeviceInvocations.remove(invocationId)!;
      pending.timer?.cancel();
      _endCleanupWindow(pending);
      if (pending.operation == PluginDeviceOperation.connect) {
        _deviceConnectAttempts.remove(invocationId);
        _transportService.finishDeviceConnect(
          pending.pluginId,
          pending.generation,
          pending.registrationHandle,
          invocationId,
        );
      }
      if (pending.admissionLease != null) {
        admission.release(pending.admissionLease!);
      }
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(
          const PluginDeviceException('Plugin device invocation retired'),
        );
      }
    }
    _releaseSettledRetainedRealms();
  }

  void _rejectDeviceInvocations(
    String pluginId,
    int generation,
    String reason, {
    String? registrationHandle,
    Set<PluginDeviceOperation>? excludeOperations,
  }) {
    final ids = _pendingDeviceInvocations.entries
        .where(
          (entry) =>
              entry.value.pluginId == pluginId &&
              entry.value.generation == generation &&
              (registrationHandle == null ||
                  entry.value.registrationHandle == registrationHandle) &&
              (excludeOperations == null ||
                  !excludeOperations.contains(entry.value.operation)),
        )
        .map((entry) => entry.key)
        .toList();
    for (final id in ids) {
      final pending = _pendingDeviceInvocations.remove(id)!;
      pending.timer?.cancel();
      _endCleanupWindow(pending);
      if (pending.admissionLease != null) {
        admission.release(pending.admissionLease!);
      }
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(PluginDeviceException(reason));
      }
    }
  }

  Future<void> _handleTransportMessage(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    final requestId = msg['requestId'];
    if (requestId is! String) {
      _log.warning('Transport message from $pluginId missing requestId');
      return;
    }
    final bridgeToken = msg['bridgeToken'];
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    final type = msg['type'];
    final deviceRegistrationHandle = msg['deviceRegistrationHandle'];
    final deviceInvocationId = msg['deviceInvocationId'];
    final connectAttempt = deviceInvocationId is String
        ? _deviceConnectAttempts[deviceInvocationId]
        : null;
    final hasDeviceConnectClaim =
        type == 'open' &&
        (deviceRegistrationHandle != null || deviceInvocationId != null);
    final validDeviceConnectClaim =
        deviceRegistrationHandle is String && deviceInvocationId is String;
    final ownsDeviceConnect =
        type == 'open' &&
        validDeviceConnectClaim &&
        connectAttempt?.pluginId == pluginId &&
        connectAttempt?.generation == generation &&
        connectAttempt?.registrationHandle == deviceRegistrationHandle;
    final current =
        generation == _pluginGenerations[pluginId] &&
        _plugins[pluginId]?.isAlive == true;
    final restricted = _isRestrictedGeneration(pluginId, generation);
    final rawPayload = msg['payload'];
    final targetHandle = rawPayload is Map ? rawPayload['handle'] : null;
    final capability = rawPayload is Map ? rawPayload['capability'] : null;
    final targetTransportClaim = type == 'send' || type == 'close'
        ? targetHandle is String
              ? _transportService.deviceConnectClaim(
                  pluginId,
                  generation,
                  targetHandle,
                  includeRetired: type == 'close',
                )
              : null
        : null;
    final hasScopedTransportClaim =
        (type == 'send' || type == 'close') &&
        targetTransportClaim != null &&
        deviceRegistrationHandle == targetTransportClaim.registrationHandle &&
        deviceInvocationId == targetTransportClaim.invocationId;
    final cleanupTransportInvocation =
        hasScopedTransportClaim &&
        _hasCleanupWindow(
          pluginId,
          generation,
          targetTransportClaim.registrationHandle,
          capability is String ? capability : null,
        );
    final retiringTransportClose =
        type == 'close' &&
        targetTransportClaim != null &&
        _isDeviceDisconnectCleanup(pluginId, generation) &&
        _plugins[pluginId]?.state == PluginRuntimeState.stopping;
    final cleanupTransportClose =
        retiringTransportClose && cleanupTransportInvocation;
    if (!current && !retiringTransportClose && !cleanupTransportInvocation) {
      _replyTransport(
        pluginId,
        requestId,
        bridgeToken,
        error: 'Plugin generation changed',
      );
      return;
    }
    if (hasDeviceConnectClaim && !ownsDeviceConnect) {
      _replyTransport(
        pluginId,
        requestId,
        bridgeToken,
        error: 'Plugin device connect retired',
      );
      return;
    }
    final payload = rawPayload;
    if (payload is! Map) {
      _replyTransport(
        pluginId,
        requestId,
        bridgeToken,
        error: 'Invalid transport message payload',
      );
      return;
    }
    try {
      switch (type) {
        case 'open':
          final kind = payload['kind'];
          final permission = switch (kind) {
            'websocket' => PluginPermissions.networkWebsocket,
            'tcp' => PluginPermissions.networkTcp,
            'tls' => PluginPermissions.networkTls,
            _ => null,
          };
          if (permission == null) {
            _replyTransport(
              pluginId,
              requestId,
              bridgeToken,
              error: 'Unknown transport kind',
            );
            return;
          }
          if (!_hasPermission(pluginId, permission)) {
            _replyTransport(
              pluginId,
              requestId,
              bridgeToken,
              error: _permissionError(pluginId, permission),
            );
            return;
          }
          if (restricted && !ownsDeviceConnect && !cleanupTransportClose) {
            throw const PluginTransportException(
              'Restore-triggered action is restricted',
              code: 'restoration_restricted',
            );
          }
          HostOperationLease? lease;
          if (!cleanupTransportClose) {
            final admissionResult = admission.tryAcquireHostOperation(
              HostOperationKind.transport,
            );
            if (admissionResult.isRefused) {
              throw const PluginTransportException(
                'Transport operation refused during host maintenance',
                code: 'maintenance',
              );
            }
            lease = admissionResult.value;
          }
          final result = lease == null
              ? await Future.sync(
                  () => _transportService.open(
                    pluginId: pluginId,
                    generation: generation,
                    options: Map<String, dynamic>.from(payload),
                    deviceRegistrationHandle: ownsDeviceConnect
                        ? deviceRegistrationHandle
                        : null,
                    deviceInvocationId: ownsDeviceConnect
                        ? deviceInvocationId
                        : null,
                  ),
                )
              : await admission.trackBackend(
                  lease,
                  Future.sync(
                    () => _transportService.open(
                      pluginId: pluginId,
                      generation: generation,
                      options: Map<String, dynamic>.from(payload),
                      deviceRegistrationHandle: ownsDeviceConnect
                          ? deviceRegistrationHandle
                          : null,
                      deviceInvocationId: ownsDeviceConnect
                          ? deviceInvocationId
                          : null,
                    ),
                  ),
                );
          if (!_isCurrentPluginMessage(pluginId, {'generation': generation})) {
            unawaited(
              _transportService
                  .close(pluginId, generation, result.handle)
                  .catchError((Object _) {}),
            );
            return;
          }
          _replyTransport(
            pluginId,
            requestId,
            bridgeToken,
            result: {
              'handle': result.handle,
              if (result.protocol != null) 'protocol': result.protocol,
            },
          );
        case 'send':
          final handle = payload['handle'];
          final sendPayload = payload['payload'];
          if (handle is! String || sendPayload is! Map) {
            _replyTransport(
              pluginId,
              requestId,
              bridgeToken,
              error: 'Invalid transport send message',
            );
            return;
          }
          if (restricted &&
              !cleanupTransportInvocation &&
              !hasScopedTransportClaim) {
            throw const PluginTransportException(
              'Restore-triggered action is restricted',
              code: 'restoration_restricted',
            );
          }
          final admissionResult = cleanupTransportInvocation
              ? admission.tryAcquireCleanupOperation(HostOperationKind.stop)
              : admission.tryAcquireHostOperation(HostOperationKind.transport);
          if (admissionResult.isRefused) {
            throw const PluginTransportException(
              'Transport operation refused during host maintenance',
              code: 'maintenance',
            );
          }
          try {
            await Future.sync(
              () => _transportService.send(
                pluginId,
                generation,
                handle,
                Map<String, dynamic>.from(sendPayload),
              ),
            );
          } catch (_) {
            admission.release(admissionResult.value!);
            rethrow;
          }
          unawaited(
            admission
                .trackBackend(
                  admissionResult.value!,
                  Future.sync(
                    () => _transportService.waitForSendSettlement(
                      pluginId,
                      generation,
                      handle,
                    ),
                  ),
                )
                .catchError((Object _) {}),
          );
          _replyTransport(pluginId, requestId, bridgeToken, result: const {});
        case 'close':
          final handle = payload['handle'];
          if (handle is! String) {
            _replyTransport(
              pluginId,
              requestId,
              bridgeToken,
              error: 'Invalid transport close message',
            );
            return;
          }
          if (restricted &&
              !cleanupTransportInvocation &&
              !hasScopedTransportClaim) {
            throw const PluginTransportException(
              'Restore-triggered action is restricted',
              code: 'restoration_restricted',
            );
          }
          if (retiringTransportClose && !cleanupTransportInvocation) {
            throw const PluginTransportException(
              'Transport close refused during host maintenance',
              code: 'maintenance',
            );
          }
          if (cleanupTransportInvocation) {
            final admissionResult = admission.tryAcquireCleanupOperation(
              HostOperationKind.transportClose,
            );
            if (admissionResult.isRefused) {
              throw const PluginTransportException(
                'Transport close refused during host maintenance',
                code: 'maintenance',
              );
            }
            await admission.trackBackend(
              admissionResult.value!,
              Future.sync(
                () => _transportService.close(pluginId, generation, handle),
              ),
            );
          } else {
            final admissionResult = admission.tryAcquireHostOperation(
              HostOperationKind.transportClose,
            );
            if (admissionResult.isRefused) {
              throw const PluginTransportException(
                'Transport close refused during host maintenance',
                code: 'maintenance',
              );
            }
            await admission.trackBackend(
              admissionResult.value!,
              Future.sync(
                () => _transportService.close(pluginId, generation, handle),
              ),
            );
          }
          _replyTransport(pluginId, requestId, bridgeToken, result: const {});
        case 'onEvent':
          final handle = payload['handle'];
          if (handle is String) {
            try {
              _transportService.onEventRegistered(pluginId, generation, handle);
            } on PluginTransportException {
              _removeTransportListener(pluginId, handle);
            }
          }
        default:
          _log.warning('Unknown transport message type from $pluginId: $type');
      }
    } on PluginTransportException catch (e) {
      _replyTransport(
        pluginId,
        requestId,
        bridgeToken,
        error: e.message,
        code: e.code,
      );
    } catch (e) {
      _replyTransport(pluginId, requestId, bridgeToken, error: e.toString());
    }
  }

  void _replyTransport(
    String pluginId,
    String requestId,
    Object? bridgeToken, {
    Map<String, dynamic>? result,
    String? error,
    String? code,
  }) {
    try {
      _realmForReply(pluginId, bridgeToken)?.evaluate(
        'globalThis.__handleTransportReply('
        '${jsonEncode({'requestId': requestId, 'bridgeToken': ?bridgeToken, 'result': result, 'error': error, 'code': code})});',
      );
    } catch (e, st) {
      _log.warning('Failed to deliver transport reply', e, st);
    }
  }

  void _dispatchTransportEvent(
    String pluginId,
    int generation,
    String handle,
    Map<String, dynamic> event,
  ) {
    if (_lifecycle != PluginManagerLifecycle.active) return;
    if (_plugins[pluginId]?.isAlive != true) return;
    if (_pluginGenerations[pluginId] != generation) return;
    try {
      _realmOf(pluginId, generation)?.evaluate(
        'globalThis.__dispatchTransportEvent('
        '${jsonEncode(pluginId)}, ${jsonEncode(handle)}, ${jsonEncode(event)});',
      );
      if (event['type'] == 'close') {
        _removeTransportListener(pluginId, handle);
      }
    } catch (e, st) {
      _log.warning('Failed to dispatch transport event to $pluginId', e, st);
    }
  }

  void _removeTransportListener(String pluginId, String handle) {
    try {
      _realmOf(pluginId)?.evaluate(
        'globalThis.__transportRemoveListener(${jsonEncode(handle)});',
      );
    } catch (e, st) {
      _log.warning('Failed to remove transport listener', e, st);
    }
  }

  bool _isDeviceDisconnectCleanup(String pluginId, int generation) =>
      (_lifecycle == PluginManagerLifecycle.active ||
          _lifecycle == PluginManagerLifecycle.disposing) &&
      _deviceDisconnectCleanup.contains((pluginId, generation));

  bool _isRestrictedGeneration(String pluginId, int generation) =>
      _restrictedGenerations.contains((pluginId, generation));

  int? _messageGeneration(String pluginId, Map<String, dynamic> msg) {
    final generation = msg['generation'];
    if (generation is num) return generation.toInt();
    final bridgeToken = msg['bridgeToken'];
    if (bridgeToken is! String ||
        _realms[pluginId]?.bridgeToken != bridgeToken) {
      return null;
    }
    return _retiringPluginGenerations[pluginId] ?? _pluginGenerations[pluginId];
  }

  bool _isCurrentPluginMessage(String pluginId, Map<String, dynamic> msg) {
    return _messageGeneration(pluginId, msg) == _pluginGenerations[pluginId] &&
        _plugins[pluginId]?.isAlive == true;
  }

  bool _isRetiringPluginStorageWrite(
    String pluginId,
    Map<String, dynamic> msg,
  ) {
    final payload = msg['payload'];
    return msg['type'] == 'pluginStorage' &&
        _messageGeneration(pluginId, msg) ==
            _retiringPluginGenerations[pluginId] &&
        payload is Map &&
        payload['type'] == 'write' &&
        _plugins[pluginId]?.state == PluginRuntimeState.stopping;
  }

  void _trackPluginStorageOperation(
    String pluginId,
    int generation,
    Future<void> operation,
  ) {
    final key = (pluginId, generation);
    final operations = _pluginStorageOperations.putIfAbsent(key, () => {});
    operations.add(operation);
    unawaited(
      operation.whenComplete(() {
        operations.remove(operation);
        if (operations.isEmpty) _pluginStorageOperations.remove(key);
      }),
    );
  }

  Future<void> _drainPluginStorageOperations(
    String pluginId,
    int generation,
  ) async {
    final key = (pluginId, generation);
    while (true) {
      final operations = _pluginStorageOperations[key]?.toList() ?? const [];
      if (operations.isEmpty) return;
      await Future.wait(operations);
    }
  }

  Future<void> loadPlugin({
    required String id,
    required PluginManifest manifest,
    required String jsCode,
    required Map<String, dynamic> settings,
    RestorationLease? restorationLease,
    bool restrictedRestoreGeneration = false,
  }) async {
    _ensureActive();
    final compatibility = evaluatePluginCompatibility(
      minDecaidVersion: manifest.minDecaidVersion,
      hostVersion: hostVersion,
      pluginId: id,
    );
    if (!compatibility.compatible) {
      throw PluginIncompatibleException(
        pluginId: id,
        minDecaidVersion: compatibility.minDecaidVersion!,
        hostVersion: hostVersion,
      );
    }
    if (admission.isRestoring &&
        (restorationLease == null ||
            !admission.ownsRestorationLease(restorationLease))) {
      throw DeviceOperationAdmissionException(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    await _unloadPlugin(id);
    _ensureActive();
    while (_plugins.containsKey(id) || _realms.containsKey(id)) {
      await _unloadPlugin(id);
      _ensureActive();
    }
    final generation = (_pluginGenerations[id] ?? 0) + 1;
    _pluginGenerations[id] = generation;
    if (restrictedRestoreGeneration) {
      _restrictedGenerations.add((id, generation));
    }
    final realm = _createRealm(id, generation);
    final pluginBridgeToken = realm.bridgeToken;

    final runtime = PluginRuntime(pluginId: id, manifest: manifest);

    _plugins[id] = runtime;
    _realms[id] = realm;
    if (manifest.permissions.contains(PluginPermissions.manageExtensions)) {
      _extensionGrants[id] = _PluginExtensionGrant(this, runtime, generation);
    }

    try {
      final wrapperCode =
          '''
      (function () {
        const pluginId = "$id";
        const pluginGeneration = $generation;
        const pluginBridgeToken = ${jsonEncode(pluginBridgeToken)};
        const pluginHostBridge = globalThis.__reaprimePluginHostBridge;
        class PluginPermissionError extends Error {
          constructor(permission) {
            super("Plugin " + pluginId + " requires manifest permission " + permission);
            this.name = "PluginPermissionError";
          }
        }
        const requirePermission = (permission) => {
          pluginHostBridge.permissionDenied(pluginBridgeToken, pluginGeneration, permission);
          throw new PluginPermissionError(permission);
        };
        const rejectPermission = (permission) => {
          pluginHostBridge.permissionDenied(pluginBridgeToken, pluginGeneration, permission);
          return Promise.reject(new PluginPermissionError(permission));
        };
        const setTimeout = (callback, delay) => pluginHostBridge.timerSet(pluginBridgeToken, pluginGeneration, callback, delay);
        const clearTimeout = (id) => pluginHostBridge.timerClear(pluginBridgeToken, id);
        const fetch = ${manifest.permissions.contains(PluginPermissions.api)}
          ? (input, init) => pluginHostBridge.fetch(pluginBridgeToken, pluginGeneration, input, init)
          : () => rejectPermission("api");
        
        let __transportSeq = 0;
        const __transportNonce = Math.random().toString(36).slice(2);
        const __transportCall = (type, payload, deviceConnect) => {
          return new Promise((resolve, reject) => {
            const requestId = pluginId + "_" + pluginGeneration + "_" + __transportNonce + "_" + (++__transportSeq);
            __transportRegister(requestId, { bridgeToken: pluginBridgeToken, resolve: resolve, reject: reject });
            pluginHostBridge.transportRequest(
              pluginBridgeToken,
              pluginGeneration,
              requestId,
              type,
              payload,
              deviceConnect && deviceConnect.registrationHandle,
              deviceConnect && deviceConnect.invocationId
            );
          });
        };
        const __transportOpen = (options, deviceConnect, capability) => {
          const kind = options && options.kind;
          if (kind === "websocket" && !${manifest.permissions.contains(PluginPermissions.networkWebsocket)}) {
            return rejectPermission("network.websocket");
          }
          if (kind === "tcp" && !${manifest.permissions.contains(PluginPermissions.networkTcp)}) {
            return rejectPermission("network.tcp");
          }
          if (kind === "tls" && !${manifest.permissions.contains(PluginPermissions.networkTls)}) {
            return rejectPermission("network.tls");
          }
          if (kind !== "websocket" && kind !== "tcp" && kind !== "tls") {
            return Promise.reject(new Error("transport.open: unknown transport kind"));
          }
          const requestPayload = capability === undefined
            ? (options || {})
            : {...(options || {}), capability: capability};
          return __transportCall("open", requestPayload, deviceConnect);
        };
        const __transportOnEvent = (handle, callback) => {
          if (typeof callback !== "function") {
            throw new Error("transport.onEvent: callback must be a function");
          }
          __transportSetListener(handle, pluginId, callback);
          pluginHostBridge.transportRequest(
            pluginBridgeToken, pluginGeneration, "onEvent_" + (++__transportSeq), "onEvent", { handle: handle }
          );
        };
        const __transportSend = (handle, payload, capability) =>
          __transportCall("send", capability === undefined
            ? { handle: handle, payload: payload }
            : { handle: handle, payload: payload, capability: capability });
        const __transportClose = (handle, capability) =>
          __transportCall("close", capability === undefined
            ? { handle: handle }
            : { handle: handle, capability: capability });
        const transport = {
          open(options) { return __transportOpen(options, null); },
          onEvent: __transportOnEvent,
          send: __transportSend,
          close: __transportClose
        };
        const __connectTransport = (registrationHandle, invocationId) => Object.freeze({
          open(options, capability) {
            const currentInvocationId = typeof invocationId === "function" ? invocationId() : invocationId;
            return __transportOpen(options, {
              registrationHandle: registrationHandle,
              invocationId: currentInvocationId
            }, capability);
          },
          onEvent: __transportOnEvent,
          send(handle, payload, capability) {
            const currentInvocationId = typeof invocationId === "function" ? invocationId() : invocationId;
            return __transportCall("send", capability === undefined
              ? { handle: handle, payload: payload }
              : { handle: handle, payload: payload, capability: capability }, {
              registrationHandle: registrationHandle,
              invocationId: currentInvocationId
            });
          },
          close(handle, capability) {
            const currentInvocationId = typeof invocationId === "function" ? invocationId() : invocationId;
            return __transportCall("close", capability === undefined
              ? { handle: handle }
              : { handle: handle, capability: capability }, {
              registrationHandle: registrationHandle,
              invocationId: currentInvocationId
            });
          }
        });

        let __deviceSeq = 0;
        const __deviceNonce = Math.random().toString(36).slice(2);

        const __deviceCall = (type, payload, deviceInvocationId, capability) => {
          return new Promise((resolve, reject) => {
            const requestId = pluginId + "_device_" + pluginGeneration + "_" + __deviceNonce + "_" + (++__deviceSeq);
            __deviceRegisterPending(requestId, { bridgeToken: pluginBridgeToken, resolve: resolve, reject: reject });
            const requestPayload = capability === undefined
              ? payload
              : {...payload, capability: capability};
            pluginHostBridge.deviceRequest(pluginBridgeToken, pluginGeneration, requestId, type, requestPayload, deviceInvocationId);
          });
        };
        const declaredDrivers = ${jsonEncode(manifest.drivers.map((driver) => driver.toJson()).toList())};
        $pluginBleBridgeJs
        const devices = {
          bindDriver: ${manifest.permissions.contains(PluginPermissions.transportBle)}
            ? __bindBleDriver
            : () => rejectPermission("transport.ble"),
          register(definition, handlers) {
            const driver = definition && declaredDrivers.find((entry) => entry.id === definition.driverId);
            if (!driver || !["sensor", "scale", "grinder"].includes(driver.type)) {
              return Promise.reject(new Error("Device driver is not declared by this plugin"));
            }
            if (!handlers || typeof handlers.connect !== "function" ||
                typeof handlers.disconnect !== "function" ||
                (driver.type === "sensor" && typeof handlers.execute !== "function")) {
              return Promise.reject(new Error("Device handlers connect, disconnect, and execute are required"));
            }
            const registrationHandle = "device_" + pluginGeneration + "_" + __deviceNonce + "_" + (++__deviceSeq);
            let retired = false;
            const sessionCall = (type, payload) => retired
              ? Promise.reject(Object.assign(new Error('Device session retired'), {code: 'stale_session'}))
              : __deviceCall(type, payload);
            __deviceSetHandlers(registrationHandle, {
              pluginId: pluginId,
              generation: pluginGeneration,
              bridgeToken: pluginBridgeToken,
              registrationHandle: registrationHandle,
              handlers: handlers,
              dispose: () => { retired = true; },
              connectTransport: (invocationId, payload) => {
                const transport = __connectTransport(registrationHandle, invocationId);
                if (driver.type === "sensor") return transport;
                const session = payload.session;
                return Object.freeze({
                  transport: transport,
                  publish(snapshot) {
                    return sessionCall("publish", {
                      registrationHandle: registrationHandle, session: session, snapshot: snapshot
                    });
                  },
                  publishInfo(info) {
                    return sessionCall("publishInfo", {
                      registrationHandle: registrationHandle, session: session, info: info
                    });
                  },
                  reportDisconnected() {
                    return sessionCall("reportDisconnected", {
                      registrationHandle: registrationHandle, session: session
                    });
                  }
                });
              }
            });
            return __deviceCall("register", {
              registrationHandle: registrationHandle,
              definition: definition
            }).then(
              (result) => {
                const device = {
                  deviceId: result.deviceId,
                  publish(snapshot) {
                    return __deviceCall("publish", {
                      registrationHandle: registrationHandle,
                      snapshot: snapshot
                    });
                  },
                  reportDisconnected() {
                    return __deviceCall("reportDisconnected", {
                      registrationHandle: registrationHandle
                    });
                  },
                  unregister() {
                    return __deviceCall("unregister", {
                      registrationHandle: registrationHandle
                    }).then(
                      () => __deviceRemoveHandlers(registrationHandle),
                      (error) => {
                        __deviceRemoveHandlers(registrationHandle);
                        throw error;
                      }
                    );
                  }
                };
                if (driver.type === "scale" || driver.type === "grinder") {
                  delete device.publish;
                  delete device.reportDisconnected;
                }
                return Object.freeze(device);
              },
              (error) => {
                __deviceRemoveHandlers(registrationHandle);
                throw error;
              }
            );
          }
        };
        
        // Create the host object for this plugin
        const host = {
          log: ${manifest.permissions.contains(PluginPermissions.log)}
            ? (msg) => pluginHostBridge.log(pluginBridgeToken, pluginGeneration, msg)
            : () => requirePermission("log"),
          emit: ${manifest.permissions.contains(PluginPermissions.emit)}
            ? (type, payload) => pluginHostBridge.emit(pluginBridgeToken, pluginGeneration, type, payload)
            : () => requirePermission("emit"),
          notify: ${manifest.permissions.contains(PluginPermissions.notifications)}
            ? (notice) => pluginHostBridge.notify(pluginBridgeToken, pluginGeneration, notice)
            : () => requirePermission("notifications"),
          dismissNotification: ${manifest.permissions.contains(PluginPermissions.notifications)}
            ? (id) => pluginHostBridge.dismissNotification(pluginBridgeToken, pluginGeneration, id)
            : () => requirePermission("notifications"),
          storage: ${manifest.permissions.contains(PluginPermissions.pluginStorage)}
            ? (cmd) => pluginHostBridge.storage(pluginBridgeToken, pluginGeneration, cmd)
            : () => requirePermission("pluginStorage"),
          storageVersion: ${PluginStorageCommand.version},
          decentProxy: (path, options = {}) => {
            const method = String(options.method || "GET").toUpperCase();
            if (method === "GET" && !${manifest.permissions.contains(PluginPermissions.proxyDecentApi)}) {
              return rejectPermission("proxy.decent_api");
            }
            if (method === "POST" && !${manifest.permissions.contains(PluginPermissions.proxyDecentApiWrite)}) {
              return rejectPermission("proxy.decent_api.write");
            }
            if (options.gzip !== undefined && typeof options.gzip !== "boolean") {
              return Promise.reject(new TypeError("gzip must be a boolean"));
            }
            return globalThis.__reaprimePluginBridge.decentProxy(
              pluginId,
              pluginGeneration,
              pluginBridgeToken,
              path,
              options.method || "GET",
              options.query || {},
              options.body ?? null,
              options.contentType ?? null,
              options.gzip === undefined ? false : options.gzip
            );
          },
          localApi: (path, options = {}) => {
            if (!${manifest.permissions.contains(PluginPermissions.manageExtensions)}) {
              return rejectPermission("manage.extensions");
            }
            return globalThis.__reaprimePluginBridge.localApi(
              pluginId,
              pluginGeneration,
              pluginBridgeToken,
              path,
              options.method || "GET",
              options.body ?? null,
              options.contentType ?? null
            );
          },
          transport: transport,
          devices: devices,
          discovery: Object.freeze({
            browse: (options = {}) =>
              globalThis.__reaprimePluginBridge.discoveryBrowse(
                pluginId,
                pluginGeneration,
                pluginBridgeToken,
                options
              )
          })
        };
        
        // Inject and evaluate the plugin code
        $jsCode
        
        // The plugin must export a function named 'createPlugin'
        if (typeof createPlugin !== 'function') {
          throw new Error("Plugin must export a 'createPlugin' function. Got: " + typeof createPlugin);
        }
        
        // Call the factory function with the host object
        const plugin = createPlugin(host);
        
        if (!plugin || typeof plugin !== "object") {
          throw new Error("createPlugin did not return an object, got: " + typeof plugin);
        }
        
        // Verify the plugin has the required id
        if (plugin.id !== pluginId) {
          throw new Error("Plugin ID mismatch. Expected: " + pluginId + ", Got: " + plugin.id);
        }
        
        // Store the plugin object
        globalThis.__registerPlugin(plugin);
        
        // Add HTTP API handler if the plugin defines one
        if (typeof plugin.handleHttpRequest === "function") {
          // Register HTTP request handler
          plugin.__httpRequestHandler = plugin.handleHttpRequest;
        }
        
        // Call onLoad if it exists
        if (typeof plugin.onLoad === "function") {
          plugin.onLoad(${jsonEncode(settings)});
        }
        
        return plugin;
      })();
    ''';

      final result = realm.js.evaluate(wrapperCode);
      _log.fine("Plugin evaluation result: ${result.stringResult}");
      _log.fine("Is error: ${result.isError}");

      if (result.isError) {
        throw Exception("JS evaluation error: ${result.stringResult}");
      }
      while (realm.js.executePendingJob() > 0) {}

      runtime.markRunning();
      while (_bleRegistrations[id]?.isNotEmpty == true) {
        await Future.wait(_bleRegistrations[id]!.toList());
      }
      if (identical(_plugins[id], runtime) &&
          generation == _pluginGenerations[id]) {
        final workflowController = _workflowController;
        if (workflowController != null) {
          dispatchEvent(
            id,
            'workflowUpdated',
            workflowController.currentWorkflow.toJson(),
          );
        }
        if (!manifest.permissions.contains(PluginPermissions.notifications)) {
          await notifications.removeSource(NotificationNamespace.plugin, id);
        }
      }
      _log.info("loaded: $id");
    } catch (e, st) {
      try {
        if (identical(_plugins[id], runtime) && identical(_realms[id], realm)) {
          await _unloadPlugin(id);
        }
      } catch (cleanupError, cleanupStackTrace) {
        _log.warning(
          'Failed to clean up plugin after load failure: $id',
          cleanupError,
          cleanupStackTrace,
        );
      }
      _log.warning("Failed to load plugin $id", e, st);
      rethrow;
    }
  }

  Future<void> unloadPlugin(
    String id, {
    bool preserveNotifications = false,
    RestorationLease? restorationLease,
  }) async {
    _ensureActive();
    if (admission.isRestoring &&
        (restorationLease == null ||
            !admission.ownsRestorationLease(restorationLease))) {
      throw DeviceOperationAdmissionException(
        AdmissionRefusalCode.restorationInProgress,
      );
    }
    await _unloadPlugin(id);
    if (!preserveNotifications) {
      await notifications.removeSource(NotificationNamespace.plugin, id);
    }
  }

  Future<void> _unloadPlugin(String id) async {
    notifications.retireSource(NotificationNamespace.plugin, id);
    _loggedPermissionDenials.removeWhere((denial) => denial.startsWith('$id:'));
    _askedForMachineControl.remove(id);
    final realm = _realms[id];
    final pluginBridgeToken = realm?.bridgeToken;
    final runtime = _plugins[id];
    if (runtime == null) {
      if (realm != null) _disposeRealm(realm);
      return;
    }
    _closingPluginPermissions[id] = runtime.manifest.permissions;
    _extensionGrants.remove(id);

    final retiringGeneration = _pluginGenerations[id] ?? 0;
    runtime.markStopping();
    _retiringPluginGenerations[id] = retiringGeneration;
    _pluginGenerations[id] = retiringGeneration + 1;

    try {
      try {
        final result = realm?.evaluate('globalThis.__unregisterPlugin();');
        if (result != null && result.isError) {
          _log.warning('Plugin onUnload failed: $id: ${result.stringResult}');
        }
      } catch (e, st) {
        _log.warning("Error during plugin unload: $id", e, st);
      }
      try {
        await _cleanupPluginResources(
          id,
          pluginBridgeToken,
          retiringGeneration,
        );
      } finally {
        await _drainPluginStorageOperations(id, retiringGeneration);
      }
    } finally {
      _retiringPluginGenerations.remove(id);
      _restrictedGenerations.remove((id, retiringGeneration));
      _storageRequestHighWater.remove((id, retiringGeneration));
      _loggedStorageRequestDrops.remove((id, retiringGeneration));
      runtime.markDisposed();
      _plugins.remove(id);
      _closingPluginPermissions.remove(id);
      _deviceConnectAttempts.removeWhere(
        (_, attempt) =>
            attempt.pluginId == id && attempt.generation == retiringGeneration,
      );
      _timedOutDeviceConnects.removeWhere(
        (key, _) => key.$1 == id && key.$2 == retiringGeneration,
      );
      if (realm != null) _disposeRealm(realm);
      _log.info("unloaded: $id");
    }
  }

  Future<void> _cleanupPluginResources(
    String pluginId,
    String? pluginBridgeToken,
    int retiringGeneration,
  ) async {
    Object? firstError;
    StackTrace? firstStackTrace;

    void attempt(void Function() action) {
      try {
        action();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }

    attempt(() => _rejectOpsForPlugin(pluginId));
    attempt(() => _cancelTimersForPlugin(pluginId, pluginBridgeToken));
    attempt(() {
      _realmOf(pluginId, retiringGeneration)?.evaluate('''
        globalThis.__cancelFetchesForBridgeToken(
          ${jsonEncode(pluginBridgeToken)}, "plugin unloaded"
        );
        globalThis.__reaprimePluginBridge.cancelForPlugin(
          ${jsonEncode(pluginId)}, "plugin unloaded"
        );
        globalThis.__rejectTransportPendingForToken(
          ${jsonEncode(pluginBridgeToken)}, "plugin unloaded"
        );
        globalThis.__clearTransportListenersForPlugin(
          ${jsonEncode(pluginId)}
        );
        globalThis.__rejectDevicePendingForToken(
          ${jsonEncode(pluginBridgeToken)}, "plugin unloaded"
        );
      ''');
    });
    try {
      await _cancelActiveDiscoveryForPlugin(pluginId);
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
    attempt(
      () => _rejectDeviceInvocations(
        pluginId,
        retiringGeneration,
        'Plugin unloaded',
        excludeOperations: const {PluginDeviceOperation.connect},
      ),
    );
    _deviceDisconnectCleanup.add((pluginId, retiringGeneration));
    try {
      try {
        await bleService.removeGeneration(pluginId, retiringGeneration);
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
      await deviceService.removeAllForPlugin(
        pluginId,
        retiringGeneration,
        runDisconnect:
            _lifecycle == PluginManagerLifecycle.active ||
            _lifecycle == PluginManagerLifecycle.disposing,
      );
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    } finally {
      _deviceDisconnectCleanup.remove((pluginId, retiringGeneration));
    }
    attempt(() {
      _realmOf(pluginId, retiringGeneration)?.evaluate('''
        globalThis.__clearDeviceHandlersForPlugin(
          ${jsonEncode(pluginId)}
        );
      ''');
    });
    try {
      await _transportService.closeAllForPlugin(pluginId, retiringGeneration);
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
    _reconcileRetiredDeviceInvocations(
      pluginId: pluginId,
      generation: retiringGeneration,
    );

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }

  final _dispatchClock = Stopwatch();
  PluginDispatchMetrics? _broadcastMetrics;

  bool get dispatchMetricsEnabled => _broadcastMetrics != null;

  set dispatchMetricsEnabled(bool enabled) {
    if (enabled == dispatchMetricsEnabled) return;
    if (enabled) {
      _broadcastMetrics = PluginDispatchMetrics();
      _dispatchClock.start();
    } else {
      _dispatchClock.stop();
      _broadcastMetrics = null;
      for (final realm in _realms.values) {
        realm.dispatchMetrics = null;
      }
    }
  }

  Map<String, dynamic> dispatchMetricsSnapshot() => {
    'enabled': dispatchMetricsEnabled,
    if (_broadcastMetrics case final metrics?) ...{
      'broadcast': metrics.toJson(),
      'plugins': {
        for (final realm in _realms.values)
          if (realm.dispatchMetrics case final stats?)
            realm.pluginId: stats.toJson(),
      },
    },
  };

  void broadcastEvent(String name, dynamic payload) {
    _ensureActive();
    final metrics = name == 'stateUpdate' ? _broadcastMetrics : null;
    final start = metrics == null ? 0 : _dispatchClock.elapsedMicroseconds;
    try {
      for (final plugin in _plugins.values) {
        if (plugin.isAlive) {
          dispatchEvent(plugin.pluginId, name, payload);
        }
      }
    } finally {
      metrics?.record(_dispatchClock.elapsedMicroseconds - start);
    }
  }

  void dispatchEvent(String pluginId, String name, dynamic payload) {
    _ensureActive();
    final runtime = _plugins[pluginId];
    if (runtime?.isAlive != true) return;
    final generation = _pluginGenerations[pluginId] ?? 0;
    final permission = switch (name) {
      'stateUpdate' => PluginPermissions.eventsMachine,
      'shotStored' ||
      'shotUpdated' ||
      'shotsImported' => PluginPermissions.eventsShots,
      'workflowUpdated' => PluginPermissions.eventsWorkflow,
      'decentAccountChanged' => PluginPermissions.proxyDecentApi,
      'notificationAction' ||
      'notificationResult' => PluginPermissions.notifications,
      _ => null,
    };
    if (permission != null && !_hasPermission(pluginId, permission)) return;

    final requestIdValue = payload is Map<String, dynamic>
        ? payload['requestId']
        : null;
    final requestId = requestIdValue is String ? requestIdValue : null;
    final realm = _realmOf(pluginId, generation);
    if (realm == null) return;
    final httpDispatch = name == 'httpRequest' && requestId != null
        ? '''globalThis.__dispatchPluginHttp(
          ${jsonEncode(realm.bridgeToken)},
          $generation,
          ${jsonEncode(requestId)},
          ${jsonEncode(payload)}
        );'''
        : '';

    final metrics = name == 'stateUpdate' && dispatchMetricsEnabled
        ? (realm.dispatchMetrics ??= PluginDispatchMetrics())
        : null;
    final start = metrics == null ? 0 : _dispatchClock.elapsedMicroseconds;
    try {
      if (name == 'stateUpdate' && _dispatchStateUpdateDirect(realm, payload)) {
        return;
      }
      realm.evaluate('''
    globalThis.__dispatchToPlugin({
      name: ${jsonEncode(name)},
      payload: ${jsonEncode(payload)}
    });
    $httpDispatch
  ''');
    } finally {
      metrics?.record(_dispatchClock.elapsedMicroseconds - start);
    }
  }

  Future<void> _handleMessage(String pluginId, Map<String, dynamic> msg) async {
    _log.finest("handle message: ${_withoutBridgeToken(msg)}");
    final type = msg['type'];
    final payload = msg['payload'];

    switch (type) {
      case 'notification':
        final generation = _pluginGenerations[pluginId];
        void dispatchNotificationEvent(
          String name,
          Map<String, dynamic> event,
        ) {
          if (_lifecycle == PluginManagerLifecycle.active &&
              _pluginGenerations[pluginId] == generation) {
            dispatchEvent(pluginId, name, event);
          }
        }

        String? id;
        String? reason;
        try {
          if (payload is Map) id = notificationText(payload['id'], 128);
          final notice = parsePluginNotification(
            pluginId: pluginId,
            pluginName: _plugins[pluginId]!.manifest.name,
            payload: payload,
            canOpenAccount: _plugins[pluginId]!.manifest.permissions.contains(
              PluginPermissions.proxyDecentApi,
            ),
          );
          await notifications.publish(
            notice,
            binding: NotificationBinding(
              owner: (pluginId, generation),
              isAlive: () =>
                  _lifecycle == PluginManagerLifecycle.active &&
                  _pluginGenerations[pluginId] == generation &&
                  _plugins[pluginId]?.isAlive == true,
              onAction: (action, phase) => dispatchNotificationEvent(
                'notificationAction',
                {'id': notice.id, 'actionId': action.id, 'phase': phase},
              ),
            ),
          );
        } on NotificationCapacityException {
          reason = 'capacity';
        } on NotificationStorageException {
          reason = 'storage';
        } on FormatException {
          reason = 'validation';
        }
        dispatchNotificationEvent('notificationResult', {
          'requestId': msg['requestId'],
          'id': ?id,
          'status': reason == null ? 'accepted' : 'rejected',
          'reason': ?reason,
        });
        break;

      case 'notificationDismiss':
        final ids = payload is String
            ? [payload]
            : payload == null
            ? [
                for (final notice in notifications.value)
                  if (notice.namespace == NotificationNamespace.plugin &&
                      notice.sourceId == pluginId)
                    notice.id,
              ]
            : const <String>[];
        for (final id in ids) {
          if (isHostNoticeId(id)) continue;
          await notifications.removeSource(
            NotificationNamespace.plugin,
            pluginId,
            id,
          );
        }
        break;

      case 'emit':
        final Map<String, dynamic> eventData = {
          'pluginId': pluginId,
          'event': msg['event'],
          'payload': payload,
        };
        _log.finest("emitting: $eventData");
        _emitController.add(eventData);
        break;

      case 'pluginStorage':
        final generation = _messageGeneration(pluginId, msg);
        if (generation == null) return;
        if (PluginStorageCommand.isVersioned(payload)) {
          await _handleVersionedPluginStorage(pluginId, generation, payload);
        } else {
          await _handlePluginStorage(
            pluginId,
            generation,
            PluginStorageCommand.fromPlugin(payload),
          );
        }
        break;

      case 'permissionDenied':
        final permission = payload is String
            ? PluginPermissions.fromString(payload)
            : null;
        if (permission != null) _hasPermission(pluginId, permission);
        break;

      case 'timerSet':
        _setTimer(
          pluginId,
          msg['generation'] is num ? (msg['generation'] as num).toInt() : 0,
          (msg['timerId'] as num?)?.toInt() ?? 0,
          (msg['delay'] as num?)?.toInt() ?? 0,
        );
        break;

      case 'timerClear':
        _clearTimer(
          pluginId,
          msg['generation'] is num ? (msg['generation'] as num).toInt() : 0,
          (msg['timerId'] as num?)?.toInt() ?? 0,
        );
        break;

      case 'decentProxy':
        await _handleDecentProxyMessage(pluginId, msg);
        break;
    }
  }

  final Map<(String, int, int), ({String pluginId, Timer timer})> _timers = {};

  int get activeTimerCount => _timers.length;

  Map<String, int> get activeTimersByPlugin {
    final counts = <String, int>{};
    for (final record in _timers.values) {
      counts[record.pluginId] = (counts[record.pluginId] ?? 0) + 1;
    }
    return counts;
  }

  void _setTimer(String pluginId, int generation, int id, int delayMs) {
    if (!_plugins.containsKey(pluginId)) return;
    if (generation != (_pluginGenerations[pluginId] ?? 0)) return;
    final key = (pluginId, generation, id);
    _timers[key]?.timer.cancel();
    late final Timer timer;
    timer = Timer(Duration(milliseconds: delayMs < 0 ? 0 : delayMs), () {
      _fireTimer(pluginId, generation, id, timer);
    });
    _timers[key] = (pluginId: pluginId, timer: timer);
  }

  void _clearTimer(String pluginId, int generation, int id) {
    _timers.remove((pluginId, generation, id))?.timer.cancel();
  }

  void _fireTimer(String pluginId, int generation, int id, Timer timer) {
    final key = (pluginId, generation, id);
    if (!identical(_timers[key]?.timer, timer)) return;
    _timers.remove(key);
    if (_lifecycle != PluginManagerLifecycle.active) return;
    _realmOf(pluginId, generation)?.evaluate('globalThis.__fireTimer($id);');
  }

  void _cancelTimersForPlugin(String pluginId, String? pluginBridgeToken) {
    _timers.removeWhere((key, record) {
      if (record.pluginId == pluginId) {
        record.timer.cancel();
        return true;
      }
      return false;
    });
    if (pluginBridgeToken != null) {
      _realmOf(pluginId)?.evaluate(
        'globalThis.__cancelTimersForBridgeToken('
        '${jsonEncode(pluginBridgeToken)});',
      );
    }
  }

  /// Cancels pending operations and attempts to cancel active discoveries.
  ///
  /// A discovery whose shutdown cannot be confirmed stays tracked and keeps
  /// blocking replacement browsing until its shutdown is confirmed.
  Future<void> cancelAllOperations() {
    _ensureActive();
    return _cancelAllOperations().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _log.warning('cancelAllOperations failed', error, stackTrace);
    });
  }

  Future<void> _cancelAllOperations() async {
    Object? firstError;
    StackTrace? firstStackTrace;

    void attempt(void Function() action) {
      try {
        action();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }

    for (final op in _pendingOps.values.toList()) {
      attempt(() {
        _completeOp(op, error: 'manager disposal');
      });
    }
    for (final record in _timers.values) {
      record.timer.cancel();
    }
    _timers.clear();
    for (final realm in _realms.values.toList()) {
      attempt(() {
        realm.evaluate('''
          globalThis.__cancelAllTimers();
          globalThis.__cancelAllFetches("manager disposal");
          globalThis.__reaprimePluginBridge.cancelAll("manager disposal");
          globalThis.__rejectAllTransportPending("manager disposal");
          globalThis.__clearAllTransportListeners();
          globalThis.__rejectAllDevicePending("manager disposal");
          globalThis.__clearAllDeviceHandlers();
        ''');
      });
    }
    for (final active in _activeDiscovery.values.toList()) {
      try {
        await _cancelDiscoveryBrowse(active);
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    attempt(() {
      _httpClient?.close(force: true);
      _httpClient = null;
    });
    try {
      await _transportService.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
    try {
      await bleService.dispose();
      await deviceService.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }

  final Map<String, _PendingOp> _pendingOps = {};
  final Map<String, int> _pluginGenerations = {};
  HttpClient? _httpClient;

  int get activePendingOpCount => _pendingOps.length;

  Map<String, int> get activePendingOpsByType {
    final counts = <String, int>{};
    for (final op in _pendingOps.values) {
      counts[op.kind.name] = (counts[op.kind.name] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, int> get activePendingOpsByPlugin {
    final counts = <String, int>{};
    for (final op in _pendingOps.values) {
      counts[op.pluginId] = (counts[op.pluginId] ?? 0) + 1;
    }
    return counts;
  }

  HttpClient _getHttpClient() {
    // Direct, never through a proxy from the environment, so the peer
    // _hostApiFetchRefusal checks is the server the request goes to.
    return _httpClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..findProxy = (_) => 'DIRECT';
  }

  void _rejectOpsForPlugin(String pluginId) {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final op
        in _pendingOps.values.where((op) => op.pluginId == pluginId).toList()) {
      try {
        _completeOp(op, error: 'plugin unloaded');
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  void _completeOp(
    _PendingOp op, {
    Map<String, dynamic>? result,
    String? error,
    String? errorCode,
  }) {
    op.timeout?.cancel();
    if (!identical(_pendingOps[op.key], op)) return;
    _pendingOps.remove(op.key);
    final payload = error != null
        ? {'error': error, 'code': ?errorCode}
        : result;
    switch (op.kind) {
      case _PendingOpKind.fetch:
        if (error != null) {
          try {
            op.request?.abort();
          } catch (_) {}
        }
        final fetchPayload = error != null
            ? {'id': int.parse(op.requestId), 'error': error}
            : result;
        _realmOf(op.pluginId, op.generation)?.evaluate(
          'globalThis.__handleFetchResponse(${jsonEncode(fetchPayload)});',
        );
      case _PendingOpKind.pluginHttp:
        final completer = op.completer;
        if (completer == null || completer.isCompleted) return;
        if (error != null) {
          completer.completeError(PluginHttpError(error));
        } else {
          completer.complete(result);
        }
      case _PendingOpKind.decentProxy ||
          _PendingOpKind.localApi ||
          _PendingOpKind.discovery:
        _realmOf(op.pluginId, op.generation)?.evaluate(
          'globalThis.__reaprimePluginBridge.completeDecentProxyRequest('
          '${jsonEncode(op.pluginId)}, ${jsonEncode(op.requestId)}, '
          '${jsonEncode(payload)});',
        );
    }
  }

  Future<void> _handleDecentProxyMessage(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    final requestId = msg['requestId'] as String?;
    if (requestId == null) {
      _log.warning('Decent proxy message from $pluginId missing requestId');
      return;
    }
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    if (msg['bridgeToken'] != _realms[pluginId]?.bridgeToken) {
      _log.warning('Decent proxy message from $pluginId has invalid token');
      final op = _PendingOp(
        kind: _PendingOpKind.decentProxy,
        pluginId: pluginId,
        generation: generation,
        requestId: requestId,
      );
      _pendingOps[op.key] = op;
      _completeOp(op, error: 'Invalid plugin proxy caller');
      return;
    }

    if (generation != _pluginGenerations[pluginId] ||
        _plugins[pluginId]?.isAlive != true) {
      final op = _PendingOp(
        kind: _PendingOpKind.decentProxy,
        pluginId: pluginId,
        generation: generation,
        requestId: requestId,
      );
      _pendingOps[op.key] = op;
      _completeOp(op, error: 'Plugin generation changed');
      return;
    }
    if (_isRestrictedGeneration(pluginId, generation)) {
      final op = _PendingOp(
        kind: _PendingOpKind.decentProxy,
        pluginId: pluginId,
        generation: generation,
        requestId: requestId,
      );
      _pendingOps[op.key] = op;
      _completeOp(op, error: 'restore-triggered action is restricted');
      return;
    }

    final op = _PendingOp(
      kind: _PendingOpKind.decentProxy,
      pluginId: pluginId,
      generation: generation,
      requestId: requestId,
    );
    op.timeout = Timer(decentProxyTimeout, () {
      _completeOp(op, error: 'Decent proxy request timed out');
    });
    _pendingOps[op.key] = op;

    try {
      final response = await proxyDecentApiForManifest(
        pluginId: pluginId,
        manifest: _plugins[pluginId]?.manifest,
        path: msg['path'] as String?,
        method: (msg['method'] as String?) ?? 'GET',
        query: _stringMap(msg['query']),
        body: msg['body'] as String?,
        contentType: msg['contentType'] as String?,
        gzipBody: msg.containsKey('gzip') ? msg['gzip'] as bool : false,
      );
      _completeOp(op, result: response);
    } on DecentProxyConsentDeniedException catch (e) {
      _completeOp(
        op,
        error: e.toString(),
        errorCode: DecentProxyConsentDeniedException.code,
      );
    } on DecentAccountAuthInvalidException catch (e) {
      _completeOp(
        op,
        error: e.toString(),
        errorCode: 'account_authentication_required',
      );
    } on DecentAccountNotLinkedException catch (e) {
      _completeOp(
        op,
        error: e.toString(),
        errorCode: 'account_authentication_required',
      );
    } catch (e) {
      _completeOp(op, error: e.toString());
    }
  }

  PluginMdnsBrowseSession _startDiscoveryBrowse(
    PluginDiscoveryRequest request,
    bool Function(String name) accepts,
  ) {
    final legacy = mdnsBrowser;
    if (legacy != null) {
      return PluginMdnsFutureBrowse(
        legacy(request.serviceType, request.timeout, accepts),
      );
    }
    return mdnsBrowseStarter(request.serviceType, request.timeout, accepts);
  }

  Future<void> _cancelDiscoveryBrowse(_ActiveDiscoveryBrowse active) async {
    active.cancelled = true;
    await active.session.cancel();
    if (!active.session.shutdownConfirmed) {
      throw StateError('Discovery shutdown was not confirmed');
    }
    if (identical(_activeDiscovery[active.pluginId], active)) {
      _activeDiscovery.remove(active.pluginId);
    }
  }

  Future<void> _cancelActiveDiscoveryForPlugin(String pluginId) async {
    final active = _activeDiscovery[pluginId];
    if (active == null) return;
    await _cancelDiscoveryBrowse(active);
  }

  Future<void> _handleDiscoveryMessage(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    final requestId = msg['requestId'] as String?;
    if (requestId == null) {
      _log.warning('Discovery message from $pluginId missing requestId');
      return;
    }
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    final op = _PendingOp(
      kind: _PendingOpKind.discovery,
      pluginId: pluginId,
      generation: generation,
      requestId: requestId,
    );
    if (_pendingOps.containsKey(op.key)) {
      _log.warning('Discovery message from $pluginId reuses a request id');
      return;
    }
    _pendingOps[op.key] = op;

    final bridgeToken = msg['bridgeToken'];
    if (bridgeToken != _realms[pluginId]?.bridgeToken) {
      _log.warning('Discovery message from $pluginId has invalid token');
      _completeOp(op, error: 'Invalid plugin discovery caller');
      return;
    }
    if (generation != _pluginGenerations[pluginId] ||
        _plugins[pluginId]?.isAlive != true) {
      _completeOp(op, error: 'Plugin generation changed');
      return;
    }
    if (_isRestrictedGeneration(pluginId, generation)) {
      _completeOp(op, error: 'restore-triggered action is restricted');
      return;
    }
    final runtime = _plugins[pluginId];
    if (runtime == null ||
        !_hasPermission(pluginId, PluginPermissions.networkDiscovery)) {
      _completeOp(
        op,
        error: 'host.discovery requires the network.discovery permission',
        errorCode: 'permission',
      );
      return;
    }
    final PluginDiscoveryRequest request;
    try {
      request = resolvePluginDiscoveryRequest(
        runtime.manifest.mdnsDiscovery,
        msg['options'],
      );
    } on FormatException catch (e) {
      _completeOp(op, error: e.message, errorCode: 'validation');
      return;
    }
    final existingDiscovery = _activeDiscovery[pluginId];
    if (existingDiscovery != null) {
      // A still-running browse stays busy without being cancelled by a
      // competitor. A settled or cancelled browse may retain unresolved
      // teardown that must be released or retried before starting another.
      final finished =
          existingDiscovery.cancelled || existingDiscovery.completed;
      if (finished) {
        if (!existingDiscovery.session.shutdownConfirmed) {
          try {
            await _cancelDiscoveryBrowse(existingDiscovery);
          } catch (_) {}
        }
        if (existingDiscovery.session.shutdownConfirmed &&
            identical(_activeDiscovery[pluginId], existingDiscovery)) {
          _activeDiscovery.remove(pluginId);
        }
      }
      if (_activeDiscovery.containsKey(pluginId)) {
        _completeOp(
          op,
          error: 'A discovery browse is already running',
          errorCode: 'busy',
        );
        return;
      }
    }
    // The previous teardown wait above yields to unload, cancelAllOperations,
    // dispose and reload. Recheck every ownership condition immediately
    // before starting a native browse that cleanup would no longer reach.
    final stillCurrent =
        _lifecycle == PluginManagerLifecycle.active &&
        identical(_pendingOps[op.key], op) &&
        _pluginGenerations[pluginId] == generation &&
        _realms[pluginId]?.bridgeToken == bridgeToken &&
        identical(_plugins[pluginId], runtime) &&
        runtime.isAlive &&
        !_isRestrictedGeneration(pluginId, generation);
    if (!stillCurrent) {
      _completeOp(op, error: 'Discovery cancelled');
      return;
    }
    bool accepts(String name) =>
        pluginDiscoveryNameMatches(name, request.namePrefixes);
    final PluginMdnsBrowseSession session;
    try {
      session = _startDiscoveryBrowse(request, accepts);
    } catch (e) {
      _completeOp(op, error: 'Discovery failed: $e');
      return;
    }
    final active = _ActiveDiscoveryBrowse(pluginId: pluginId, session: session);
    _activeDiscovery[pluginId] = active;
    final timeoutCompleter = Completer<void>();
    // Allow the session's bounded native-stop confirmation to finish before
    // imposing the manager timeout, so a normal browse can still return its
    // collected results when shutdown confirmation is delayed.
    final timer = Timer(request.timeout + session.shutdownTimeoutGrace, () {
      if (!timeoutCompleter.isCompleted) timeoutCompleter.complete();
    });
    final outcome = await Future.any<Object?>([
      session.result.then<Object?>(
        (services) => services,
        onError: (Object error, StackTrace _) => _DiscoveryFailure(error),
      ),
      timeoutCompleter.future.then<Object?>((_) => const _DiscoveryTimedOut()),
    ]);
    timer.cancel();
    void releaseActive() {
      if (identical(_activeDiscovery[pluginId], active)) {
        _activeDiscovery.remove(pluginId);
      }
    }

    if (outcome is _DiscoveryTimedOut) {
      active.completed = true;
      try {
        await _cancelDiscoveryBrowse(active);
      } catch (error) {
        _log.warning(
          'Discovery timeout shutdown was not confirmed for $pluginId: $error',
        );
      }
      _completeOp(op, error: 'Discovery timed out');
      return;
    }
    if (outcome is _DiscoveryFailure) {
      if (session.shutdownConfirmed) {
        releaseActive();
      } else {
        active.completed = true;
        try {
          await _cancelDiscoveryBrowse(active);
        } catch (_) {}
      }
      final error = outcome.error;
      if (error is PluginDiscoveryTimeoutException) {
        _completeOp(op, error: 'Discovery timed out');
      } else if (error is PluginDiscoveryCancelledException) {
        _completeOp(op, error: 'Discovery cancelled');
      } else {
        _completeOp(op, error: 'Discovery failed: $error');
      }
      return;
    }
    if (!session.shutdownConfirmed) {
      active.completed = true;
      _completeOp(op, error: 'Discovery shutdown was not confirmed');
      return;
    }
    releaseActive();
    if (active.cancelled) {
      _completeOp(op, error: 'Discovery cancelled');
      return;
    }
    final services = outcome as List<PluginMdnsService>;
    _completeOp(
      op,
      result: {
        'services': services
            .where((service) => accepts(service.name))
            .take(maxPluginDiscoveryResults)
            .map((service) => service.toJson())
            .toList(),
      },
    );
  }

  Future<void> _handleLocalApiMessage(
    String pluginId,
    Map<String, dynamic> msg,
  ) async {
    final requestId = msg['requestId'] as String?;
    if (requestId == null) {
      _log.warning('Local API message from $pluginId missing requestId');
      return;
    }
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    final op = _PendingOp(
      kind: _PendingOpKind.localApi,
      pluginId: pluginId,
      generation: generation,
      requestId: requestId,
    );
    if (_pendingOps.containsKey(op.key)) {
      _log.warning('Local API message from $pluginId reuses a request id');
      return;
    }
    _pendingOps[op.key] = op;

    if (msg['bridgeToken'] != _realms[pluginId]?.bridgeToken) {
      _log.warning('Local API message from $pluginId has invalid token');
      _completeOp(op, error: 'Invalid plugin local API caller');
      return;
    }
    if (generation != _pluginGenerations[pluginId] ||
        _plugins[pluginId]?.isAlive != true) {
      _completeOp(op, error: 'Plugin generation changed');
      return;
    }
    if (_isRestrictedGeneration(pluginId, generation)) {
      _completeOp(op, error: 'restore-triggered action is restricted');
      return;
    }
    final grant = _extensionGrants[pluginId];
    if (!_hasPermission(pluginId, PluginPermissions.manageExtensions) ||
        grant == null ||
        !grant.isActive) {
      _completeOp(
        op,
        error: _permissionError(pluginId, PluginPermissions.manageExtensions),
      );
      return;
    }

    op.timeout = Timer(localApiTimeout, () {
      _completeOp(op, error: 'Local API request timed out');
    });
    try {
      final response = await _localApiBridge.request(
        grant: grant,
        path: msg['path'],
        method: msg['method'],
        body: msg['body'],
        contentType: msg['contentType'],
      );
      _completeOp(op, result: response);
    } catch (e) {
      _completeOp(op, error: e.toString());
    }
  }

  String _newBridgeToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes);
  }

  Future<Map<String, dynamic>> proxyDecentApiForManifest({
    required String pluginId,
    required PluginManifest? manifest,
    required String? path,
    String method = 'GET',
    Map<String, String>? query,
    String? body,
    String? contentType,
    bool gzipBody = false,
  }) async {
    _ensureActive();
    return _decentProxyBridge.proxyForPlugin(
      pluginId: pluginId,
      manifest: manifest,
      path: path,
      method: method,
      query: query,
      body: body,
      contentType: contentType,
      gzipBody: gzipBody,
    );
  }

  Map<String, String>? _stringMap(dynamic value) {
    if (value is! Map) return null;
    final out = <String, String>{};
    value.forEach((key, value) {
      if (value != null) {
        out[key.toString()] = value.toString();
      }
    });
    return out.isEmpty ? null : out;
  }

  Future<Object?> _runPluginStorage(
    String pluginId,
    PluginStorageCommand cmd, {
    bool waitForCapacity = false,
  }) {
    final namespace = pluginId;
    final identity = kvStore.namespaceIdentity(namespace);
    return switch (cmd.type) {
      PluginStorageCommandType.read => storageCoordinator.read(
        identity,
        cmd.key,
        () => kvStore.get(key: cmd.key, namespace: namespace),
        waitForCapacity: waitForCapacity,
      ),
      PluginStorageCommandType.write => storageCoordinator.write(
        identity,
        cmd.key,
        () => kvStore.set(
          key: cmd.key,
          namespace: namespace,
          value: cmd.data as Object,
        ),
        waitForCapacity: waitForCapacity,
      ),
    };
  }

  static Object? _requireJsonEncodable(Object? value) {
    try {
      jsonEncode(value);
    } on JsonUnsupportedObjectError {
      throw const StorageOperationException(StorageErrorCode.storageError);
    }
    return value;
  }

  Future<void> _handlePluginStorage(
    String pluginId,
    int generation,
    PluginStorageCommand cmd,
  ) async {
    final Object? value;
    try {
      value = _requireJsonEncodable(
        await _runPluginStorage(pluginId, cmd, waitForCapacity: true),
      );
    } on StorageOperationException catch (e) {
      _log.warning(
        'Plugin storage ${cmd.type.name} failed for $pluginId: '
        '${e.code.wireName}',
      );
      return;
    }
    if (!_isCurrentPluginMessage(pluginId, {'generation': generation})) {
      return;
    }
    switch (cmd.type) {
      case PluginStorageCommandType.read:
        dispatchEvent(pluginId, "storageRead", {
          "key": cmd.key,
          "value": value,
        });
      case PluginStorageCommandType.write:
        dispatchEvent(pluginId, "storageWrite", cmd.data);
    }
  }

  Future<void> _handleVersionedPluginStorage(
    String pluginId,
    int generation,
    Map<String, dynamic> payload,
  ) async {
    final requestId = PluginStorageCommand.requestIdFrom(payload['requestId']);
    final admission = (pluginId, generation);
    if (requestId == null ||
        requestId <= (_storageRequestHighWater[admission] ?? -1)) {
      if (_loggedStorageRequestDrops.add(admission)) {
        _log.warning(
          'Dropped plugin storage request from $pluginId: '
          'invalid or reused request ID; further drops for this generation '
          'are not logged',
        );
      }
      return;
    }
    _storageRequestHighWater[admission] = requestId;

    final type = payload['type'];
    final result = <String, dynamic>{
      'requestId': requestId,
      'operation': type == 'read' || type == 'write' ? type : null,
      'generation': generation,
    };
    try {
      final value = _requireJsonEncodable(
        await _runPluginStorage(
          pluginId,
          PluginStorageCommand.fromPlugin(payload),
        ),
      );
      result['ok'] = true;
      if (type == 'read') result['value'] = value;
    } on FormatException {
      result['ok'] = false;
      result['error'] = StorageErrorCode.invalidCommand.toJson();
    } on StorageOperationException catch (e) {
      result['ok'] = false;
      result['error'] = e.code.toJson();
    }
    if (_lifecycle == PluginManagerLifecycle.active &&
        _isCurrentPluginMessage(pluginId, {'generation': generation})) {
      dispatchEvent(pluginId, 'storageResult', result);
    }
  }

  void _handlePluginApiResponse(String pluginId, Map<String, dynamic> msg) {
    final requestId = msg['requestId'] as String?;
    final response = msg['payload'] as Map<String, dynamic>?;

    if (requestId == null || response == null) {
      _log.warning("Invalid HTTP response from plugin $pluginId");
      return;
    }

    final messageGeneration = _messageGeneration(pluginId, msg);
    final op = messageGeneration == null
        ? null
        : _pendingOps[_PendingOp.keyFor(
            _PendingOpKind.pluginHttp,
            pluginId,
            messageGeneration,
            requestId,
          )];
    if (op == null) {
      _log.fine(
        'Late or unknown HTTP response for request $requestId from $pluginId',
      );
      return;
    }
    final generation = _messageGeneration(pluginId, msg);
    if (op.pluginId != pluginId) {
      _log.warning(
        'Rejected HTTP response for $requestId from $pluginId; owned by ${op.pluginId}',
      );
      return;
    }
    if (generation != op.generation ||
        generation != _pluginGenerations[pluginId]) {
      _log.warning(
        'Rejected stale HTTP response for $requestId from $pluginId',
      );
      return;
    }
    _completeOp(op, result: response);
  }

  Future<Map<String, dynamic>> registerPendingHttp(
    String pluginId,
    String requestId,
  ) {
    _ensureActive();
    if (_plugins[pluginId]?.isAlive != true) {
      throw StateError('Plugin is not loaded: $pluginId');
    }
    final op = _PendingOp(
      kind: _PendingOpKind.pluginHttp,
      pluginId: pluginId,
      generation: _pluginGenerations[pluginId] ?? 0,
      requestId: requestId,
    );
    final completer = Completer<Map<String, dynamic>>();
    op.completer = completer;
    op.timeout = Timer(pluginHttpTimeout, () {
      _completeOp(op, error: 'Plugin did not respond in time');
    });
    _pendingOps[op.key] = op;
    return completer.future;
  }

  bool isPluginRuntimeActive(String pluginId) =>
      _plugins[pluginId]?.isAlive == true;

  List<PluginRuntime> get loadedPlugins => _plugins.values.toList();

  void attachWorkflowController(WorkflowController? controller) {
    _ensureActive();
    if (identical(controller, _workflowController)) return;

    _detachWorkflowController();
    if (controller == null) return;
    final generation = _workflowAttachmentGeneration;
    _workflowController = controller;
    _lastWorkflowRevision = controller.revision;

    void listener() {
      if (_lifecycle != PluginManagerLifecycle.active ||
          !identical(controller, _workflowController) ||
          generation != _workflowAttachmentGeneration) {
        return;
      }
      final revision = controller.revision;
      if (revision == _lastWorkflowRevision) return;
      _lastWorkflowRevision = revision;
      broadcastEvent('workflowUpdated', controller.currentWorkflow.toJson());
    }

    _workflowListener = listener;
    controller.addListener(listener);
    broadcastEvent('workflowUpdated', controller.currentWorkflow.toJson());
  }

  void _detachWorkflowController() {
    _workflowAttachmentGeneration += 1;
    final controller = _workflowController;
    final listener = _workflowListener;
    _workflowController = null;
    _workflowListener = null;
    _lastWorkflowRevision = null;
    if (controller != null && listener != null) {
      controller.removeListener(listener);
    }
  }

  Future<void> attachDe1Controller(De1Controller? controller) {
    _ensureActive();
    final generation = ++_attachmentGeneration;
    final attachment = _attachmentQueue.then(
      (_) => _replaceDe1Controller(controller, generation),
    );
    _attachmentQueue = attachment.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return attachment;
  }

  Future<void> _replaceDe1Controller(
    De1Controller? controller,
    int generation,
  ) async {
    await _cancelControllerSubscriptions();
    if (_lifecycle != PluginManagerLifecycle.active ||
        generation != _attachmentGeneration) {
      return;
    }

    _de1controller = controller;
    if (controller == null) return;

    _de1Subscription = controller.de1.listen((de1) {
      final snapshotGeneration = ++_snapshotGeneration;
      if (_lifecycle != PluginManagerLifecycle.active ||
          generation != _attachmentGeneration) {
        return;
      }
      final replacement = _snapshotQueue.then(
        (_) =>
            _replaceSnapshotSubscription(de1, generation, snapshotGeneration),
      );
      _snapshotQueue = replacement.then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          _log.warning(
            'Failed to replace plugin snapshot subscription',
            error,
            stackTrace,
          );
        },
      );
    });
  }

  Future<void> _replaceSnapshotSubscription(
    De1Interface? de1,
    int attachmentGeneration,
    int snapshotGeneration,
  ) async {
    final previous = _snapshotSubscription;
    _snapshotSubscription = null;
    await previous?.cancel();
    if (_lifecycle != PluginManagerLifecycle.active ||
        attachmentGeneration != _attachmentGeneration ||
        snapshotGeneration != _snapshotGeneration ||
        de1 == null) {
      return;
    }

    _snapshotSubscription = de1.currentSnapshot.listen((snapshot) {
      if (_lifecycle != PluginManagerLifecycle.active ||
          attachmentGeneration != _attachmentGeneration ||
          snapshotGeneration != _snapshotGeneration) {
        return;
      }
      broadcastEvent('stateUpdate', snapshot.toJson());
    });
  }

  Future<void> _cancelControllerSubscriptions() async {
    Object? firstError;
    StackTrace? firstStackTrace;
    final snapshot = _snapshotSubscription;
    _snapshotSubscription = null;
    try {
      await snapshot?.cancel();
    } catch (error, stackTrace) {
      firstError = error;
      firstStackTrace = stackTrace;
    }

    final de1 = _de1Subscription;
    _de1Subscription = null;
    try {
      await de1?.cancel();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
    _de1controller = null;

    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  Future<void> _handleFetch(String pluginId, Map<String, dynamic> msg) async {
    _ensureActive();
    final id = msg['id'];
    if (id is! int) {
      _log.warning('Invalid fetch message');
      return;
    }
    if (!_plugins.containsKey(pluginId)) {
      _realmOf(pluginId)?.evaluate(
        'globalThis.__handleFetchResponse('
        '${jsonEncode({'id': id, 'error': 'plugin not loaded'})});',
      );
      return;
    }
    final generation = msg['generation'] is num
        ? (msg['generation'] as num).toInt()
        : 0;
    if (generation != (_pluginGenerations[pluginId] ?? 0)) {
      _realmOf(pluginId, generation)?.evaluate(
        'globalThis.__handleFetchResponse('
        '${jsonEncode({'id': id, 'error': 'plugin generation changed'})});',
      );
      return;
    }
    if (_isRestrictedGeneration(pluginId, generation)) {
      _realmOf(pluginId, generation)?.evaluate(
        'globalThis.__handleFetchResponse('
        '${jsonEncode({'id': id, 'error': 'restore-triggered action is restricted'})});',
      );
      return;
    }
    if (!_hasPermission(pluginId, PluginPermissions.api)) {
      _realmOf(pluginId, generation)?.evaluate(
        'globalThis.__handleFetchResponse('
        '${jsonEncode({'id': id, 'error': _permissionError(pluginId, PluginPermissions.api)})});',
      );
      return;
    }

    final op = _PendingOp(
      kind: _PendingOpKind.fetch,
      pluginId: pluginId,
      generation: generation,
      requestId: id.toString(),
    );
    op.timeout = Timer(fetchTimeout, () {
      _completeOp(op, error: 'fetch timeout');
    });
    _pendingOps[op.key] = op;

    try {
      final response = await _performFetch(op, msg);
      _completeOp(op, result: response);
    } catch (e) {
      _completeOp(op, error: e.toString());
    }
  }

  /// Headers a redirect never repeats: the next hop has its own host and no
  /// body.
  static const _messageHeaders = {
    'host',
    'content-length',
    'transfer-encoding',
  };

  /// Headers HttpClient sends after a redirect only to the same origin.
  static const _credentialHeaders = {
    'authorization',
    'www-authenticate',
    'proxy-authorization',
    'proxy-authenticate',
    'cookie',
    'cookie2',
  };

  static final _extensionManagementRoutes = ExtensionManagementRouteMatcher(
    extensionManagementRoutes,
  );
  static final _settingsRoute = ExtensionManagementRouteMatcher(const [
    extensionManagementSettingsRoute,
  ]);

  /// Settings that pick, serve or update the skins and plugins the app runs.
  static const _extensionSettingsKeys = {
    ...extensionManagementSettingsKeys,
    'webUiPath',
  };
  static final _ownPluginManagementRoutes = ExtensionManagementRouteMatcher(
    const [
      ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/settings'),
      ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/enable'),
      ExtensionManagementRoute('POST', '/api/v1/plugins/<id>/disable'),
      ExtensionManagementRoute('DELETE', '/api/v1/plugins/<id>'),
    ],
  );

  static final _machineControlGrantPath = RegExp(
    r'^/api/v1/plugins/[^/]+/machine-control/?$',
  );

  /// The error a plugin `fetch` gets instead of reaching the host API, or
  /// null when the request may go out.
  Future<Map<String, String>?> _hostApiFetchRefusal(
    String pluginId,
    String method,
    Uri uri,
    Object? body,
    HttpConnectionInfo? peer,
  ) async {
    final path = _routePath(uri);
    final route = path.toLowerCase();
    final write = method != 'GET' && method != 'HEAD';
    final dataRoute = _isDataRoute(pluginId, path);
    final managesExtensions =
        !dataRoute && await _managesExtensions(pluginId, method, path, body);
    final rawSocket = route.startsWith('/ws/v1/machine/raw');
    final grantRoute = write && _machineControlGrantPath.hasMatch(route);
    final machineWrite =
        write &&
        (route == '/api/v1/machine' || route.startsWith('/api/v1/machine/'));
    if (!dataRoute &&
        !managesExtensions &&
        !rawSocket &&
        !grantRoute &&
        !machineWrite) {
      return null;
    }
    if (peer != null &&
        !await _isHostApiPeer(peer.remoteAddress, peer.remotePort)) {
      return null;
    }
    if (grantRoute) {
      return {
        'error': 'Plugins cannot change machine-control grants',
        'code': 'machine_control_forbidden',
      };
    }
    if (dataRoute) {
      return {
        'error':
            'Plugin $pluginId cannot back up, restore or sync app data, or '
            'reach another plugin\'s storage, through fetch. It keeps its '
            'own data with host.storage.',
        'code': 'plugin_data_forbidden',
      };
    }
    if (managesExtensions) {
      return {
        'error':
            'Plugin $pluginId cannot manage plugins or skins through fetch. '
            'Use host.localApi instead (requires the manage.extensions '
            'permission): it reaches the plugin and skin management routes '
            'and the defaultSkinId and automaticUpdateCheck settings.',
        'code': 'plugin_management_forbidden',
      };
    }
    if (rawSocket) {
      return {
        'error': 'Plugins cannot open the raw machine socket on the host',
        'code': 'machine_control_forbidden',
      };
    }
    if (route.startsWith('/api/v1/machine/firmware')) {
      return {
        'error': 'Plugins cannot update machine firmware',
        'code': 'machine_control_forbidden',
      };
    }
    if (machineControlGranted(pluginId)) return null;
    _askForMachineControl(pluginId);
    return {
      'error':
          'Plugin $pluginId is not allowed to control the machine. The user '
          'approves it only on the device running Decaid: Plugins on the '
          'Decaid dashboard, the plugin\'s card, "Allow machine control". '
          'A phone or browser cannot approve it.',
      'code': 'machine_control_not_granted',
    };
  }

  /// Whether [path] is app data a plugin's `fetch` may not reach: a backup,
  /// a restore, a sync or a pending import, or another plugin's storage
  /// namespace. These carry every plugin's storage and the skin and update
  /// settings, so a plugin would reach other plugins through them.
  bool _isDataRoute(String pluginId, String path) {
    final route = path.toLowerCase();
    if (route.startsWith('/api/v1/data/')) return true;
    final segments = path.split('/');
    return route.startsWith('/api/v1/store/') &&
        segments.length > 4 &&
        isForeignPluginStorage(segments[4], pluginId);
  }

  /// Whether [method] [path] with [body] is an extension-management write a
  /// plugin's `fetch` may not make: any plugin or skin management route but
  /// its own settings, enabled state or removal, and any settings write that
  /// names a skin, the served web UI folder or automatic updates. So it can
  /// neither reach another plugin, directly or through a skin it installs,
  /// nor change its own code or permissions.
  static Future<bool> _managesExtensions(
    String pluginId,
    String method,
    String path,
    Object? body,
  ) async {
    final target = shelf.Request(
      method,
      Uri(scheme: 'http', host: 'localhost', path: path.toLowerCase()),
    );
    if (await _settingsRoute.matches(target)) {
      return _namesExtensionSettings(body);
    }
    if (!await _extensionManagementRoutes.matches(target)) return false;
    return !await _ownPluginManagementRoutes.matches(target) ||
        path.split('/')[4] != pluginId;
  }

  /// Whether a settings [body] holds any of [_extensionSettingsKeys]. The
  /// server decodes the same UTF-8 JSON, so a body this cannot decode does
  /// not change settings either.
  static bool _namesExtensionSettings(Object? body) {
    Object? settings = body;
    if (body is String) {
      try {
        settings = jsonDecode(body);
      } on FormatException {
        return false;
      }
    }
    return settings is Map &&
        settings.keys.any(_extensionSettingsKeys.contains);
  }

  /// Asks once per load of [pluginId], so a plugin that keeps writing cannot
  /// bring the prompt back after the user dismissed it.
  void _askForMachineControl(String pluginId) {
    if (!_askedForMachineControl.add(pluginId)) return;
    final name = _plugins[pluginId]?.manifest.name ?? pluginId;
    unawaited(
      notifications
          .publish(
            NativeNotification(
              namespace: NotificationNamespace.plugin,
              sourceId: pluginId,
              sourceName: name,
              id: machineControlNoticeId,
              message:
                  '$name tried to control the machine and was refused. To '
                  'allow it, on this device open Plugins on the Decaid '
                  'dashboard and turn on "Allow machine control" on the $name '
                  'card. A phone or browser cannot allow it.',
            ),
          )
          .catchError(
            (Object error) =>
                _log.fine('Could not ask for machine control: $error'),
          ),
    );
  }

  /// Opens a plugin WebSocket without following redirects, as browsers do,
  /// and refuses it once connected when it reached the raw machine socket on
  /// the host.
  Future<WebSocket> _connectPluginWebSocket(
    String url, {
    Iterable<String>? protocols,
  }) async {
    // Direct, like plugin fetch, so the peer checked is the server itself.
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      return await WebSocket.connect(
        url,
        protocols: protocols,
        customClient: _CheckedWebSocketClient(client, _refuseRawMachineSocket),
      );
    } finally {
      client.close();
    }
  }

  Future<void> _refuseRawMachineSocket(
    Uri url,
    HttpConnectionInfo? peer,
  ) async {
    if (!_routePath(url).toLowerCase().startsWith('/ws/v1/machine/raw')) {
      return;
    }
    if (peer != null &&
        !await _isHostApiPeer(peer.remoteAddress, peer.remotePort)) {
      return;
    }
    throw const PluginTransportException(
      'Plugins cannot open the raw machine socket on the host',
      code: 'machine_control_forbidden',
    );
  }

  Future<T> _refuseHostApiSocket<T extends Socket>(T socket) async {
    if (await _isHostApiPeer(socket.remoteAddress, socket.remotePort)) {
      socket.destroy();
      throw const PluginTransportException(
        'Plugins cannot open raw connections to the host API',
        code: 'host_api_forbidden',
      );
    }
    return socket;
  }

  /// Percent-decoded path with dot segments and repeated slashes removed, so
  /// spelling variants of a route compare equal.
  static String _routePath(Uri uri) {
    var path = uri.path;
    try {
      path = Uri.decodeFull(path);
    } on ArgumentError {
      // Keep the raw path; the server will not route it either.
    }
    path = path.replaceAll(RegExp('/+'), '/');
    return Uri(path: path).normalizePath().path;
  }

  /// Whether [address]:[port] is this device's own API: the API port on
  /// loopback, the unspecified address or one of this device's interfaces.
  Future<bool> _isHostApiPeer(InternetAddress address, int port) async {
    final apiPort = hostApiPort();
    if (apiPort == null || port != apiPort) return false;
    var raw = address.rawAddress;
    if (raw.length == 16 &&
        raw.take(10).every((byte) => byte == 0) &&
        raw[10] == 0xff &&
        raw[11] == 0xff) {
      raw = raw.sublist(12);
      address = InternetAddress.fromRawAddress(raw);
    }
    if (address.isLoopback || raw.every((byte) => byte == 0)) return true;
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: true,
        includeLinkLocal: true,
      );
      return interfaces.any(
        (interface) => interface.addresses.any(
          (own) => own.rawAddress.join('.') == raw.join('.'),
        ),
      );
    } catch (error) {
      _log.fine('Could not list network interfaces: $error');
      return true;
    }
  }

  Future<Map<String, dynamic>> _performFetch(
    _PendingOp op,
    Map<String, dynamic> msg,
  ) async {
    var uri = Uri.parse(msg['url'] as String);
    var method = ((msg['method'] as String?) ?? 'GET').toUpperCase();
    final headers = {
      for (final MapEntry(:key, :value)
          in (msg['headers'] as Map? ?? {}).entries)
        key.toString(): value.toString(),
    };
    Object? body = msg['body'];

    // Redirects are followed here rather than by HttpClient, so every hop
    // passes the same check, with HttpClient's rules: GET and HEAD follow
    // 301, 302, 303, 307 and 308, a POST follows 303 as a GET, credentials
    // go only to the same origin, and a sixth redirect fails.
    HttpClientResponse response;
    for (var redirects = 0; ; redirects++) {
      final request = await _getHttpClient().openUrl(method, uri)
        ..followRedirects = false;
      op.request = request;
      // Checked against the peer this request is connected to, before any
      // header is sent, so no host name can resolve one way here and another
      // way for the connection.
      final refusal = await _hostApiFetchRefusal(
        op.pluginId,
        method,
        uri,
        body,
        request.connectionInfo,
      );
      if (refusal != null) {
        request.abort();
        return {
          'id': int.parse(op.requestId),
          'status': 403,
          'headers': {'content-type': 'application/json'},
          'body': jsonEncode(refusal),
        };
      }
      headers.forEach(request.headers.set);
      if (body != null) {
        request.add(
          body is String ? utf8.encode(body) : utf8.encode(jsonEncode(body)),
        );
      }
      response = await request.close();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null || !response.isRedirect) break;
      await response.drain<void>();
      if (redirects == 5) {
        throw const RedirectException('Redirect limit exceeded', []);
      }
      final next = uri.resolve(location);
      final sameOrigin =
          next.isScheme(uri.scheme) &&
          next.host == uri.host &&
          next.port == uri.port;
      headers.removeWhere((name, _) {
        final lower = name.toLowerCase();
        return _messageHeaders.contains(lower) ||
            (!sameOrigin && _credentialHeaders.contains(lower));
      });
      uri = next;
      if (method == 'POST') method = 'GET';
      body = null;
    }
    final bytes = await response.fold<List<int>>([], (acc, chunk) {
      if (acc.length + chunk.length > maxFetchResponseBytes) {
        throw StateError(
          'response exceeds maxFetchResponseBytes ($maxFetchResponseBytes)',
        );
      }
      return acc..addAll(chunk);
    });

    final responseHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      responseHeaders[name] = values.join(', ');
    });
    return {
      'id': int.parse(op.requestId),
      'status': response.statusCode,
      'headers': responseHeaders,
      'body': utf8.decode(bytes, allowMalformed: true),
    };
  }
}

/// The client `WebSocket.connect` uses for plugins: it only ever opens the
/// handshake request, which this client sends without following redirects
/// and only after [_check] accepts the peer it connected to.
class _CheckedWebSocketClient implements HttpClient {
  _CheckedWebSocketClient(this._inner, this._check);

  final HttpClient _inner;
  final Future<void> Function(Uri url, HttpConnectionInfo? peer) _check;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _inner.openUrl(method, url);
    request.followRedirects = false;
    try {
      await _check(url, request.connectionInfo);
    } catch (_) {
      request.abort();
      rethrow;
    }
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
