import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/grinder_device.dart';
import 'package:reaprime/src/plugins/plugin_device_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

import 'extension_management_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('registration alone has no active grinder snapshot', () async {
    final service = PluginDeviceService();
    addTearDown(service.dispose);
    await service.register(
      pluginId: 'registered-only',
      generation: 1,
      registrationHandle: 'device_1',
      definition: {
        'driverId': 'grinder',
        'instanceId': 'one',
        'name': 'Grinder',
      },
      driver: PluginDriverDeclaration.fromJson({
        'id': 'grinder',
        'type': 'grinder',
        'capabilities': ['startStop'],
      }),
      invoke: (operation, payload) async => {},
    );
    final grinder = service.registeredGrinders.single;
    expect(await grinder.connectionState.first, ConnectionState.discovered);
    expect(grinder.latestSnapshot, isNull);
  });

  test('an unrelated callback cannot borrow cleanup authority while a stop '
      'invocation is active', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    final frames = <dynamic>[];
    final frameReceived = Completer<void>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      socket.listen((frame) {
        frames.add(frame);
        if (!frameReceived.isCompleted) frameReceived.complete();
      });
    });
    final harness = await ExtensionManagementHarness.start();
    addTearDown(() async {
      await harness.dispose();
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });
    const pluginId = 'restoration-native-stop.reaplugin';
    final manifest = PluginManifest(
      id: pluginId,
      name: pluginId,
      author: 'Test',
      description: 'Test',
      version: '1.0.0',
      apiVersion: 1,
      permissions: const {
        PluginPermissions.emit,
        PluginPermissions.networkWebsocket,
      },
      settings: const {},
      api: PluginApi(endpoints: []),
      drivers: [
        PluginDriverDeclaration.fromJson({
          'id': 'grinder',
          'type': 'grinder',
          'capabilities': ['startStop'],
        }),
      ],
    );
    await harness.manager.loadPlugin(
      id: pluginId,
      manifest: manifest,
      settings: const {},
      jsCode:
          '''
        function createPlugin(host) {
          let context;
          let handle;
          return {
            id: "$pluginId",
            onLoad() {
              return host.devices.register(
                {driverId: "grinder", instanceId: "one", name: "Grinder"},
                {
                  async connect(value) {
                    context = value;
                    const opened = await context.transport.open({
                      kind: "websocket",
                      url: "ws://127.0.0.1:${server.port}/"
                    });
                    handle = opened.handle;
                    await context.publish({state: "idle"});
                  },
                  async stop(_payload, capability) {
                    globalThis.releaseStop = null;
                    globalThis.noCapability = () => context.transport.send(handle, {
                      type: "text",
                      data: "NO_CAPABILITY"
                    }).then(
                      () => host.emit("noCapability", "ok"),
                      (error) => host.emit("noCapability", error.code || error.name)
                    );
                    globalThis.wrongCapability = () => context.transport.send(handle, {
                      type: "text",
                      data: "WRONG_CAPABILITY"
                    }, "wrong-capability").then(
                      () => host.emit("wrongCapability", "ok"),
                      (error) => host.emit("wrongCapability", error.code || error.name)
                    );
                    host.emit("stopReady", "ready");
                    await new Promise((resolve) => { globalThis.releaseStop = resolve; });
                    await context.transport.send(handle, {
                      type: "text",
                      data: "STOP"
                    }, capability);
                    await context.publish({state: "idle"});
                  },
                  start() { return context.publish({state: "grinding"}); },
                  disconnect() {}
                }
              );
            },
            onUnload() {}
          };
        }
      ''',
    );
    await Future<void>.delayed(Duration.zero);
    final grinder = harness.manager.deviceService.registeredGrinders.single;
    await grinder.onConnect();
    expect(grinder.latestSnapshot?.state, GrinderState.idle);
    final restoration = harness.manager.admission.tryAcquireRestoration();
    expect(restoration.isAdmitted, isTrue);
    addTearDown(() => harness.manager.admission.release(restoration.value!));

    await expectLater(
      grinder.start(),
      throwsA(
        isA<GrinderOperationException>().having(
          (error) => error.code,
          'code',
          'maintenance',
        ),
      ),
    );
    final stop = grinder.stop();
    final stopReady = harness.manager.emitStream
        .where((event) => event['event'] == 'stopReady')
        .map((event) => event['payload'] as String)
        .first;
    await stopReady.timeout(const Duration(seconds: 2));
    final noCapability = harness.manager.emitStream
        .where((event) => event['event'] == 'noCapability')
        .map((event) => event['payload'] as String)
        .first;
    final wrongCapability = harness.manager.emitStream
        .where((event) => event['event'] == 'wrongCapability')
        .map((event) => event['payload'] as String)
        .first;
    harness.evaluate(pluginId, 'globalThis.noCapability();');
    harness.evaluate(pluginId, 'globalThis.wrongCapability();');
    expect(
      await noCapability.timeout(const Duration(seconds: 2)),
      'maintenance',
    );
    expect(
      await wrongCapability.timeout(const Duration(seconds: 2)),
      'maintenance',
    );
    expect(frames, isEmpty, reason: 'SAME_CONTEXT_CLEANUP_AUTHORITY_LEAK');

    harness.evaluate(pluginId, 'globalThis.releaseStop();');
    await frameReceived.future.timeout(const Duration(seconds: 2));
    await stop;
    expect(frames, ['STOP'], reason: 'SAME_CONTEXT_CLEANUP_AUTHORITY_LEAK');
    expect(grinder.latestSnapshot?.state, GrinderState.idle);
  });

  test(
    'a pending stop invocation cannot authorize a foreign registration send',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <WebSocket>[];
      final frames = <dynamic>[];
      final frameReceived = Completer<void>();
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((frame) {
          frames.add(frame);
          if (!frameReceived.isCompleted) frameReceived.complete();
        });
      });
      final harness = await ExtensionManagementHarness.start();
      addTearDown(() async {
        await harness.dispose();
        for (final socket in sockets) {
          await socket.close();
        }
        await server.close(force: true);
      });
      const pluginId = 'foreign-cleanup-invocation.reaplugin';
      final manifest = PluginManifest(
        id: pluginId,
        name: pluginId,
        author: 'Test',
        description: 'Test',
        version: '1.0.0',
        apiVersion: 1,
        permissions: const {
          PluginPermissions.emit,
          PluginPermissions.networkWebsocket,
        },
        settings: const {},
        api: PluginApi(endpoints: []),
        drivers: [
          PluginDriverDeclaration.fromJson({
            'id': 'grinder-one',
            'type': 'grinder',
            'capabilities': ['startStop'],
          }),
          PluginDriverDeclaration.fromJson({
            'id': 'grinder-two',
            'type': 'grinder',
            'capabilities': ['startStop'],
          }),
        ],
      );
      final registered = harness.manager.emitStream
          .where((event) => event['event'] == 'registered')
          .take(2)
          .toList();
      final initialRestoration = harness.manager.admission
          .tryAcquireRestoration();
      expect(initialRestoration.isAdmitted, isTrue);
      await harness.manager.loadPlugin(
        id: pluginId,
        manifest: manifest,
        settings: const {},
        restorationLease: initialRestoration.value!,
        restrictedRestoreGeneration: true,
        jsCode:
            '''
        function createPlugin(host) {
          let firstContext;
          let firstHandle;
          let secondContext;
          let secondHandle;
          return {
            id: "$pluginId",
            onLoad() {
              globalThis.releaseFirstStop = null;
              const first = host.devices.register(
                {driverId: "grinder-one", instanceId: "one", name: "Grinder One"},
                {
                  async connect(context) {
                    firstContext = context;
                    firstHandle = (await context.transport.open({
                      kind: "websocket",
                      url: "ws://127.0.0.1:${server.port}/"
                    })).handle;
                    await context.publish({state: "idle"});
                  },
                  async stop(_payload, capability) {
                    await new Promise((resolve) => {
                      globalThis.releaseFirstStop = resolve;
                    });
                    await firstContext.transport.send(firstHandle, {
                      type: "text",
                      data: "STOP_ONE"
                    }, capability);
                    await firstContext.publish({state: "idle"});
                  },
                  start() { return firstContext.publish({state: "grinding"}); },
                  disconnect() {}
                }
              );
              const second = host.devices.register(
                {driverId: "grinder-two", instanceId: "two", name: "Grinder Two"},
                {
                  async connect(context) {
                    secondContext = context;
                    secondHandle = (await context.transport.open({
                      kind: "websocket",
                      url: "ws://127.0.0.1:${server.port}/"
                    })).handle;
                    globalThis.sendForeign = () =>
                      secondContext.transport.send(secondHandle, {
                        type: "text",
                        data: "FOREIGN"
                      }).then(
                        () => host.emit("foreign", "ok"),
                        (error) => host.emit("foreign", error.code || error.name)
                      );
                    await context.publish({state: "idle"});
                  },
                  stop() { return Promise.resolve(); },
                  start() { return Promise.resolve(); },
                  disconnect() {}
                }
              );
              Promise.all([first, second]).then((devices) => {
                devices.forEach((device) => host.emit("registered", device.deviceId));
              });
            },
            onUnload() {}
          };
        }
      ''',
      );
      harness.manager.admission.release(initialRestoration.value!);
      await registered.timeout(const Duration(seconds: 2));
      final grinders = harness.manager.deviceService.registeredGrinders;
      final firstGrinder = grinders.singleWhere(
        (grinder) => grinder.deviceId.endsWith(':one'),
      );
      final secondGrinder = grinders.singleWhere(
        (grinder) => grinder.deviceId.endsWith(':two'),
      );
      await firstGrinder.onConnect();
      await secondGrinder.onConnect();

      final restoration = harness.manager.admission.tryAcquireRestoration();
      expect(restoration.isAdmitted, isTrue);
      addTearDown(() => harness.manager.admission.release(restoration.value!));

      final stop = firstGrinder.stop();
      expect(harness.manager.activePendingDeviceInvocationCount, 1);
      final foreign = harness.manager.emitStream
          .where((event) => event['event'] == 'foreign')
          .map((event) => event['payload'] as String)
          .first;
      harness.evaluate(pluginId, 'globalThis.sendForeign();');
      expect(
        await foreign.timeout(const Duration(seconds: 2)),
        'maintenance',
        reason: 'CROSS_REGISTRATION_CLEANUP_AUTHORITY',
      );
      expect(frames, isEmpty, reason: 'CROSS_REGISTRATION_CLEANUP_AUTHORITY');

      harness.evaluate(pluginId, 'globalThis.releaseFirstStop();');
      await frameReceived.future.timeout(const Duration(seconds: 2));
      await stop;
      expect(frames, [
        'STOP_ONE',
      ], reason: 'CROSS_REGISTRATION_CLEANUP_AUTHORITY');
    },
  );

  test(
    'restoration still permits an emergency stop but refuses start',
    () async {
      final harness = await ExtensionManagementHarness.start();
      addTearDown(harness.dispose);
      const pluginId = 'restoration-grinder.reaplugin';
      final manifest = PluginManifest(
        id: pluginId,
        name: pluginId,
        author: 'Test',
        description: 'Test',
        version: '1.0.0',
        apiVersion: 1,
        permissions: const {PluginPermissions.log},
        settings: const {},
        api: PluginApi(endpoints: []),
        drivers: [
          PluginDriverDeclaration.fromJson({
            'id': 'grinder',
            'type': 'grinder',
            'capabilities': ['startStop', 'rpmControl'],
          }),
        ],
      );
      await harness.manager.loadPlugin(
        id: pluginId,
        manifest: manifest,
        settings: const {},
        jsCode:
            '''
        function createPlugin(host) {
          let transport;
          return {
            id: "$pluginId",
            onLoad() {
              return host.devices.register(
                {driverId: "grinder", instanceId: "one", name: "Grinder"},
                {
                  connect(value) {
                    transport = value;
                    return transport.publish({state: "idle"});
                  },
                  disconnect() {},
                  start() { return transport.publish({state: "grinding"}); },
                  stop() { return transport.publish({state: "idle"}); },
                  setRpm() {}
                }
              );
            },
            onUnload() {}
          };
        }
      ''',
      );
      await Future<void>.delayed(Duration.zero);
      final grinder = harness.manager.deviceService.registeredGrinders.single;
      await grinder.onConnect();
      await grinder.start();
      expect(grinder.latestSnapshot?.state, GrinderState.grinding);
      final restoration = harness.manager.admission.tryAcquireRestoration();
      expect(restoration.isAdmitted, isTrue);
      addTearDown(() => harness.manager.admission.release(restoration.value!));

      await expectLater(
        grinder.start(),
        throwsA(
          isA<GrinderOperationException>().having(
            (error) => error.code,
            'code',
            'maintenance',
          ),
        ),
      );
      await expectLater(
        grinder.setRpm(900),
        throwsA(
          isA<GrinderOperationException>().having(
            (error) => error.code,
            'code',
            'maintenance',
          ),
        ),
      );
      await expectLater(grinder.stop(), completes);
      expect(grinder.latestSnapshot?.state, GrinderState.idle);
    },
  );
}
