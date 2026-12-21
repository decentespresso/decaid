import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/services/webserver/data_export_handler.dart';
import 'package:reaprime/src/services/webserver/data_export/kv_store_export_section.dart';
import 'package:reaprime/src/services/webserver/extension_management_auth.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_plus/shelf_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pluginId = 'runtime-storage.reaplugin';
const _managerToken = 'runtime-manager-token';
const _restoredValue = {
  'device-one': {'squareButtonShot': false, 'usbPower': false},
  'device-two': {'squareButtonShot': true, 'usbPower': false},
};
const _changedValue = {
  'device-one': {'squareButtonShot': true, 'usbPower': true},
};

class _HttpReply {
  const _HttpReply(this.statusCode, this.body);

  final int statusCode;
  final Uint8List body;

  dynamic get json => jsonDecode(utf8.decode(body));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'real plugin storage survives loopback REST export and restore',
    () async {
      final root = await Directory.systemTemp.createTemp('plugin-runtime-');
      addTearDown(() async {
        await Hive.close();
        await root.delete(recursive: true);
      });
      Hive.init(root.path);
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger
        ..setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        )
        ..setMockMessageHandler('flutter/assets', (_) async => null);
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          )
          ..setMockMessageHandler('flutter/assets', null);
      });

      final store = HiveStoreService(defaultNamespace: 'plugins');
      await store.initialize();
      await store.set(
        namespace: _pluginId,
        key: 'perDevice',
        value: _restoredValue,
      );

      final loader = PluginLoaderService(kvStore: store);
      addTearDown(loader.dispose);
      await loader.initialize();
      final source = Directory('${root.path}/source')
        ..createSync(recursive: true);
      File('${source.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'id': _pluginId,
          'author': 'Test',
          'name': 'Runtime storage fixture',
          'description': 'Runtime storage fixture',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['emit', 'pluginStorage'],
          'settings': <String, dynamic>{},
          'api': <Object>[],
        }),
      );
      File('${source.path}/plugin.js').writeAsStringSync('''
function createPlugin(host) {
  return {
    id: "$_pluginId",
    onLoad() {
      host.storage({type: "read", key: "perDevice", version: 2, requestId: 1});
    },
    onUnload() {},
    onEvent(event) {
      if (event.name === "storageResult") host.emit("observed", event.payload);
    }
  };
}
''');
      await loader.addPlugin(source.path);
      final observations = <Map<String, dynamic>>[];
      Completer<void>? observationWaiter;
      var observationTarget = 0;
      final subscription = loader.pluginManager.emitStream.listen((event) {
        if (event['event'] == 'observed') {
          observations.add(Map<String, dynamic>.from(event['payload'] as Map));
          if (observationWaiter != null &&
              observations.length >= observationTarget &&
              !observationWaiter!.isCompleted) {
            observationWaiter!.complete();
          }
        }
      });
      Future<void> waitForObservation(int count) {
        if (observations.length >= count) return Future<void>.value();
        observationTarget = count;
        return (observationWaiter = Completer<void>()).future;
      }

      addTearDown(subscription.cancel);
      final firstObservation = waitForObservation(1);
      await loader.loadPlugin(_pluginId);
      await firstObservation;
      expect(observations.single['value'], _restoredValue);

      final admission = loader.pluginManager.admission;
      final coordinator = loader.pluginManager.storageCoordinator;
      final section = KvStoreExportSection(
        store: store,
        pluginStore: store,
        ownership: loader.ownershipRegistry,
        coordinator: coordinator,
        admission: admission,
      );
      final exportHandler = DataExportHandler(
        admission: admission,
        sections: [section],
        pluginStorageRestoreSafe: () async => true,
        tempDirParent: root,
      );
      addTearDown(exportHandler.dispose);
      final kvHandler = KvStoreHandler(
        coordinator: coordinator,
        store: store,
        ownership: loader.ownershipRegistry,
      );
      final router = Router().plus;
      kvHandler.addRoutes(router);
      exportHandler.addRoutes(router);
      final tokens = ProxyTokenService()
        ..registerToken(
          _managerToken,
          const ProxyCaller(
            id: 'api:runtime-test',
            scopes: {ProxyTokenService.scopeExtensionsManage},
          ),
        );
      final handler = const Pipeline()
          .addMiddleware(extensionManagementAuthMiddleware(tokens))
          .addHandler(router.call);
      final server = await shelf_io.serve(
        handler,
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final base = Uri.parse('http://127.0.0.1:${server.port}');

      final exported = await _request(
        base.resolve('/api/v1/data/export'),
        headers: {'authorization': 'Bearer $_managerToken'},
      );
      expect(exported.statusCode, HttpStatus.ok);
      final exportedStore = _storeFromArchive(exported.body);
      expect(
        exportedStore['namespaces'][_pluginId]['perDevice'],
        _restoredValue,
      );

      final unauthorizedExport = await _request(
        base.resolve('/api/v1/data/export'),
      );
      expect(unauthorizedExport.statusCode, HttpStatus.ok);
      final omittedStore = _storeFromArchive(unauthorizedExport.body);
      expect(omittedStore['namespaces'], isNot(contains(_pluginId)));
      expect(omittedStore['omissions'], contains('protected_plugin_storage'));

      final unauthorizedRead = await _request(
        base.resolve('/api/v1/store/$_pluginId/perDevice'),
      );
      expect(unauthorizedRead.statusCode, HttpStatus.unauthorized);
      final unauthorizedWrite = await _request(
        base.resolve('/api/v1/store/$_pluginId/perDevice'),
        method: 'POST',
        body: utf8.encode(jsonEncode(_changedValue)),
      );
      expect(unauthorizedWrite.statusCode, HttpStatus.unauthorized);
      expect(
        await store.get(namespace: _pluginId, key: 'perDevice'),
        _restoredValue,
      );

      final authorizedRead = await _request(
        base.resolve('/api/v1/store/$_pluginId/perDevice'),
        headers: {'authorization': 'Bearer $_managerToken'},
      );
      expect(authorizedRead.statusCode, HttpStatus.ok);
      expect(authorizedRead.json, _restoredValue);

      await store.set(
        namespace: _pluginId,
        key: 'perDevice',
        value: _changedValue,
      );
      await loader.unloadPlugin(_pluginId);
      final overwrite = await _request(
        base.resolve('/api/v1/data/import?onConflict=overwrite'),
        method: 'POST',
        headers: {
          'authorization': 'Bearer $_managerToken',
          'content-type': 'application/zip',
        },
        body: exported.body,
      );
      expect(
        overwrite.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.multiStatus),
        reason: utf8.decode(overwrite.body),
      );
      expect(
        await store.get(namespace: _pluginId, key: 'perDevice'),
        _restoredValue,
      );

      await store.set(
        namespace: _pluginId,
        key: 'perDevice',
        value: _changedValue,
      );
      final skip = await _request(
        base.resolve('/api/v1/data/import?onConflict=skip'),
        method: 'POST',
        headers: {
          'authorization': 'Bearer $_managerToken',
          'content-type': 'application/zip',
        },
        body: exported.body,
      );
      expect(
        skip.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.multiStatus),
        reason: utf8.decode(skip.body),
      );
      expect(
        await store.get(namespace: _pluginId, key: 'perDevice'),
        _changedValue,
      );
      final restoreForLoad = await _request(
        base.resolve('/api/v1/data/import?onConflict=overwrite'),
        method: 'POST',
        headers: {
          'authorization': 'Bearer $_managerToken',
          'content-type': 'application/zip',
        },
        body: exported.body,
      );
      expect(
        restoreForLoad.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.multiStatus),
        reason: utf8.decode(restoreForLoad.body),
      );

      final secondObservation = waitForObservation(2);
      await loader.loadPlugin(_pluginId);
      await secondObservation;
      expect(observations.last['value'], _restoredValue);
      expect(loader.pluginManager.activePendingDeviceInvocationCount, 0);

      final operation = admission.tryAcquireHostOperation(
        HostOperationKind.machineState,
      );
      expect(operation.isAdmitted, isTrue);
      final pending = await _request(
        base.resolve('/api/v1/data/import?onConflict=overwrite'),
        method: 'POST',
        headers: {
          'authorization': 'Bearer $_managerToken',
          'content-type': 'application/zip',
        },
        body: exported.body,
      );
      expect(pending.statusCode, HttpStatus.accepted);
      final importId = (pending.json as Map)['importId'] as String;
      final cancelled = await _request(
        base.resolve('/api/v1/data/import/$importId'),
        method: 'DELETE',
        headers: {'authorization': 'Bearer $_managerToken'},
      );
      expect(cancelled.statusCode, HttpStatus.ok);
      expect(cancelled.json['status'], 'cancelled');
      admission.release(operation.value!);
      tokens.revokeToken(_managerToken);
      final revokedStatus = await _request(
        base.resolve('/api/v1/data/import/$importId'),
        headers: {'authorization': 'Bearer $_managerToken'},
      );
      expect(revokedStatus.statusCode, HttpStatus.unauthorized);
    },
  );
}

Future<_HttpReply> _request(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const {},
  List<int>? body,
}) async {
  final socket = await Socket.connect(uri.host, uri.port);
  final requestHeaders = <String, String>{
    'Host': uri.authority,
    'Connection': 'close',
    ...headers,
    if (body != null) 'Content-Length': '${body.length}',
  };
  final request = StringBuffer()
    ..writeln(
      '$method ${uri.path}${uri.hasQuery ? '?${uri.query}' : ''} HTTP/1.1',
    );
  for (final entry in requestHeaders.entries) {
    request.writeln('${entry.key}: ${entry.value}');
  }
  request.writeln();
  socket.add(utf8.encode(request.toString()));
  if (body != null) socket.add(body);
  await socket.flush();
  final responseBytes = await socket.fold<List<int>>(
    <int>[],
    (buffer, chunk) => buffer..addAll(chunk),
  );
  await socket.close();
  final separator = _indexOf(responseBytes, const [13, 10, 13, 10]);
  if (separator < 0) fail('Malformed HTTP response');
  final headerBytes = responseBytes.sublist(0, separator);
  final bodyBytes = responseBytes.sublist(separator + 4);
  final headerLines = utf8.decode(headerBytes).split('\\r\\n');
  final statusCode = int.parse(headerLines.first.split(' ')[1]);
  return _HttpReply(statusCode, Uint8List.fromList(bodyBytes));
}

int _indexOf(List<int> source, List<int> target) {
  for (var i = 0; i <= source.length - target.length; i++) {
    var found = true;
    for (var j = 0; j < target.length; j++) {
      if (source[i + j] != target[j]) {
        found = false;
        break;
      }
    }
    if (found) return i;
  }
  return -1;
}

Map<String, dynamic> _storeFromArchive(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final file = archive.findFile('store.json');
  if (file == null) fail('REST export did not include store.json');
  return jsonDecode(utf8.decode(file.content)) as Map<String, dynamic>;
}
