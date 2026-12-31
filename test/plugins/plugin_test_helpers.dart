import 'dart:async';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/storage/kv_store_service.dart';

Future<void> waitForNotification(
  NotificationCenter center,
  bool Function(List<NativeNotification> notices) condition,
) async {
  if (!condition(center.value)) {
    final completed = Completer<void>();
    void listener() {
      if (condition(center.value) && !completed.isCompleted) {
        completed.complete();
      }
    }

    center.addListener(listener);
    try {
      listener();
      await completed.future;
    } finally {
      center.removeListener(listener);
    }
  }
  await center.settled;
}

Future<void> waitForNotificationRemoval(
  NotificationCenter center,
  bool Function(NativeNotification notice) matches,
) async {
  final seen = Completer<void>();
  final removed = Completer<void>();
  void listener() {
    final present = center.value.any(matches);
    if (present && !seen.isCompleted) seen.complete();
    if (seen.isCompleted && !present && !removed.isCompleted) {
      removed.complete();
    }
  }

  center.addListener(listener);
  try {
    await seen.future;
    await removed.future;
  } finally {
    center.removeListener(listener);
  }
  await center.settled;
}

void useEmptyAssetBundle() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMessageHandler('flutter/assets', (_) async => null);
  addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
}

class FakeKeyValueStoreService implements KeyValueStoreService {
  @override
  String namespaceIdentity(String namespace) => namespace;

  final Map<String, Map<String, Object>> _store = {};

  @override
  Future<void> initialize() async {}

  @override
  Future<void> set({
    String namespace = 'default',
    required String key,
    required Object value,
  }) async {
    _store.putIfAbsent(namespace, () => {})[key] = value;
  }

  @override
  Future<bool> delete({
    String namespace = 'default',
    required String key,
  }) async {
    return _store[namespace]?.remove(key) != null;
  }

  @override
  Future<Object?> get({
    String namespace = 'default',
    required String key,
  }) async {
    return _store[namespace]?[key];
  }

  @override
  Future<List<String>> keys({String namespace = 'default'}) async {
    return _store[namespace]?.keys.toList() ?? [];
  }

  @override
  List<String> get namespaces => _store.keys.toList();

  @override
  Future<Map<String, Object>> getAll({String namespace = 'default'}) async {
    return Map<String, Object>.from(_store[namespace] ?? {});
  }
}

PluginManifest testManifest(
  String id, {
  Set<PluginPermissions> permissions = const {
    PluginPermissions.log,
    PluginPermissions.api,
    PluginPermissions.emit,
    PluginPermissions.pluginStorage,
  },
  List<PluginDriverDeclaration> drivers = const [],
  PluginApi? api,
}) {
  return PluginManifest(
    id: id,
    name: id,
    author: 'Test',
    description: 'Test',
    version: '1.0.0',
    apiVersion: 1,
    permissions: permissions,
    drivers: drivers,
    settings: {},
    api: api ?? PluginApi(endpoints: []),
  );
}

final _defaultEngineIsQuickJs =
    Platform.isAndroid || Platform.isLinux || Platform.isWindows;

bool get defaultEngineIsQuickJs => _defaultEngineIsQuickJs;

/// The engines plugin realm tests run on: the platform default, plus QuickJS
/// through the bridge library at `LIBQUICKJSC_PATH` when the default is not
/// already QuickJS.
Map<String, JavascriptRuntime Function()> pluginTestEngines() {
  final quickJsLibrary = Platform.environment['LIBQUICKJSC_PATH'];
  return {
    _defaultEngineIsQuickJs
        ? 'QuickJS (default engine)'
        : 'default engine': () =>
        getJavascriptRuntime(xhr: false),
    if (!_defaultEngineIsQuickJs && quickJsLibrary != null)
      'QuickJS ($quickJsLibrary)': () =>
          QuickJsRuntime2()..enableHandlePromises(),
  };
}
