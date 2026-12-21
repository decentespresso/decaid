import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/sensor_controller.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/plugins/plugin_device_service.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

import 'plugin_test_helpers.dart';

const _omitRestriction =
    String.fromEnvironment('C7_FAULT_OMIT_RESTRICTION') == '1';

Future<HttpServer> _startWsServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    if (WebSocketTransformer.isUpgradeRequest(request)) {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((_) {});
    } else {
      request.response.statusCode = 404;
      await request.response.close();
    }
  });
  return server;
}

void main() {
  test(
    'restored generation keeps passive work but denies delayed fetch',
    () async {
      final admission = DeviceOperationAdmission();
      final manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        admission: admission,
      );
      addTearDown(manager.dispose);
      final lease = admission.tryAcquireRestoration().value!;
      addTearDown(() => admission.release(lease));

      final events = <Map<String, dynamic>>[];
      final subscription = manager.emitStream.listen(events.add);
      addTearDown(subscription.cancel);
      await manager.loadPlugin(
        id: 'restricted.passive.plugin',
        manifest: testManifest(
          'restricted.passive.plugin',
          permissions: const {
            PluginPermissions.log,
            PluginPermissions.api,
            PluginPermissions.emit,
            PluginPermissions.pluginStorage,
          },
        ),
        settings: const {},
        restorationLease: lease,
        restrictedRestoreGeneration: true,
        jsCode: '''
        function createPlugin(host) {
          return {
            id: "restricted.passive.plugin",
            onLoad() {
              host.log("passive startup log");
              host.storage({type: "write", key: "restored", data: true});
              host.emit("passive", "registered");
              setTimeout(() => {
                fetch("http://127.0.0.1:1/should-not-connect").then(
                  () => host.emit("action", "unexpected"),
                  error => host.emit("action", String(error))
                );
              }, 1);
            }
          };
        }
      ''',
      );
      admission.release(lease);

      final action = await manager.emitStream
          .where((event) => event['event'] == 'action')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      expect(action, contains('restore-triggered'));
      expect(
        events.any(
          (event) =>
              event['event'] == 'passive' && event['payload'] == 'registered',
        ),
        isTrue,
      );
      expect(
        await manager.kvStore.get(
          namespace: 'restricted.passive.plugin',
          key: 'restored',
        ),
        isTrue,
      );
    },
  );

  test(
    'onLoad continuation is fenced while a scoped connect invocation is active',
    () async {
      final server = await _startWsServer();
      addTearDown(() => server.close(force: true));
      final admission = DeviceOperationAdmission();
      final deviceService = PluginDeviceService();
      final deviceController = DeviceController([deviceService]);
      await deviceController.initialize();
      final sensorController = SensorController(controller: deviceController);
      final manager = PluginManager(
        kvStore: FakeKeyValueStoreService(),
        admission: admission,
        deviceService: deviceService,
      );
      addTearDown(() async {
        await manager.dispose();
        sensorController.dispose();
        deviceController.dispose();
      });
      final lease = admission.tryAcquireRestoration().value!;
      final registeredFuture = manager.emitStream
          .where((event) => event['event'] == 'registered')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      await manager.loadPlugin(
        id: 'restricted.connect.plugin',
        manifest: testManifest(
          'restricted.connect.plugin',
          permissions: const {
            PluginPermissions.api,
            PluginPermissions.emit,
            PluginPermissions.networkWebsocket,
          },
          drivers: const [
            PluginDriverDeclaration(
              id: 'sensor',
              type: PluginDriverType.sensor,
            ),
          ],
        ),
        settings: const {},
        restorationLease: lease,
        restrictedRestoreGeneration: !_omitRestriction,
        jsCode:
            '''
        function createPlugin(host) {
          return {
            id: "restricted.connect.plugin",
            onLoad() {
              setTimeout(() => {
                host.emit("timer", "ready");
                new Promise((resolve) => {
                  globalThis.releaseDelayed = resolve;
                }).then(() => {
                  host.transport.open({
                    kind: "websocket",
                    url: "ws://127.0.0.1:${server.port}/ambient"
                  }).then(
                    () => host.emit("ambient", "RESTORE_ASYNC_AUTHORITY_LEAK"),
                    error => host.emit("ambient", String(error))
                  );
                  fetch("http://127.0.0.1:1/fetch").then(
                    () => host.emit("fetch", "unexpected"),
                    error => host.emit("fetch", String(error))
                  );
                });
              }, 1);
              host.devices.register({
                driverId: "sensor",
                instanceId: "one",
                name: "One",
                vendor: "Test",
                dataChannels: [{key: "value", type: "number"}],
                commands: []
              }, {
                async connect(transport) {
                  await transport.open({
                    kind: "websocket",
                    url: "ws://127.0.0.1:${server.port}/scoped"
                  });
                  host.emit("scoped", "connected");
                  await new Promise((resolve) => {
                    globalThis.releaseConnect = resolve;
                  });
                },
                disconnect() {},
                execute() { return {}; }
              }).then(device => host.emit("registered", device.deviceId));
            }
          };
        }
      ''',
      );
      admission.release(lease);

      final registered = await registeredFuture;
      final sensor = deviceController.devices.whereType<Sensor>().firstWhere(
        (device) => device.deviceId == registered,
      );
      final timerFuture = manager.emitStream
          .where((event) => event['event'] == 'timer')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      final scopedFuture = manager.emitStream
          .where((event) => event['event'] == 'scoped')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      final ambientFuture = manager.emitStream
          .where((event) => event['event'] == 'ambient')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      final fetchFuture = manager.emitStream
          .where((event) => event['event'] == 'fetch')
          .map((event) => event['payload'] as String)
          .first
          .timeout(const Duration(seconds: 2));
      final connecting = sensor.onConnect();

      expect(await timerFuture, 'ready');
      final scoped = await scopedFuture;
      expect(scoped, 'connected');
      expect(manager.liveTransportCount, greaterThan(0));
      final js = manager.jsRealmOf('restricted.connect.plugin');
      js.evaluate('globalThis.releaseDelayed();');
      while (js.executePendingJob() > 0) {}
      expect(await ambientFuture, contains('Restore-triggered'));
      expect(await fetchFuture, contains('restore-triggered'));
      expect(manager.liveTransportCount, 1);
      js.evaluate('globalThis.releaseConnect();');
      while (js.executePendingJob() > 0) {}
      await connecting;
      await sensor.disconnect();
      await manager.unloadPlugin('restricted.connect.plugin');
      expect(manager.liveTransportCount, 0);
    },
  );
}
