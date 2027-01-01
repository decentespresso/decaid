import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/settings/plugin_surface_sheet.dart';

import 'plugin_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PluginManager manager;

  setUp(() => manager = PluginManager(kvStore: FakeKeyValueStoreService()));
  tearDown(() => manager.dispose());

  Future<void> load(
    String id, {
    bool allowed = true,
    String onLoad = '',
    bool reportResults = false,
  }) async {
    await manager.loadPlugin(
      id: id,
      manifest: testManifest(
        id,
        permissions: {
          PluginPermissions.emit,
          if (allowed) PluginPermissions.notifications,
        },
      ),
      settings: {},
      jsCode:
          '''
        function createPlugin(host) {
          return {
            id: '$id',
            onLoad() { $onLoad },
            onEvent(event) {
              if (event.name === 'notificationAction') host.emit('action', event.payload);
              if (event.name === 'notificationResult' && $reportResults) host.emit('result', event.payload);
            }
          };
        }
      ''',
    );
  }

  const notice = '''{
    id: 'condition', message: 'Attention',
    action: {id: 'help', type: 'openExternalUrl', label: 'Help', url: 'https://example.com/'}
  }''';

  test(
    'notification permission is recognized and enforced in JavaScript',
    () async {
      expect(
        PluginPermissions.fromString('notifications'),
        PluginPermissions.notifications,
      );
      await load('first', onLoad: 'host.notify($notice);');
      await waitForNotification(
        manager.notifications,
        (notices) => notices.any((notice) => notice.sourceId == 'first'),
      );
      expect(manager.notifications.value.single.sourceId, 'first');
      await expectLater(
        load('denied', allowed: false, onLoad: 'host.notify($notice);'),
        throwsA(
          predicate((error) => error.toString().contains('notifications')),
        ),
      );
      expect(manager.notifications.value.length, 1);
    },
  );

  test(
    'raw bridge cannot bypass permission checks or spoof another owner',
    () async {
      await load('first', onLoad: 'host.notify($notice);');
      await waitForNotification(
        manager.notifications,
        (notices) => notices.any((notice) => notice.sourceId == 'first'),
      );
      final checked = manager.emitStream.firstWhere(
        (event) => event['pluginId'] == 'denied' && event['event'] == 'checked',
      );
      await load(
        'denied',
        allowed: false,
        onLoad:
            '''
      pluginHostBridge.notify(pluginBridgeToken, pluginGeneration, $notice);
      globalThis.host.notify('first', pluginGeneration, $notice);
      host.emit('checked', 1);
    ''',
      );
      await checked;
      await manager.notifications.settled;
      expect(manager.notifications.value.single.sourceId, 'first');
    },
  );

  test('dismiss and unload cannot clear another plugin notification', () async {
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    await load('first', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) => notices.any((notice) => notice.sourceId == 'first'),
    );
    final removed = waitForNotificationRemoval(
      manager.notifications,
      (notice) => notice.sourceId == 'second',
    );
    await load(
      'second',
      onLoad: 'host.notify($notice); host.dismissNotification("condition");',
    );
    await removed;
    expect(manager.notifications.value.single.sourceId, 'first');
    await load('second', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) => notices.any((notice) => notice.sourceId == 'second'),
    );
    await manager.unloadPlugin('first');
    expect(manager.notifications.value.single.sourceId, 'second');
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test('a plugin cannot reword or dismiss a host notice', () async {
    const prompt = 'Allow first to control the machine?';
    await manager.notifications.publish(
      NativeNotification(
        namespace: NotificationNamespace.plugin,
        sourceId: 'first',
        sourceName: 'first',
        id: machineControlNoticeId,
        message: prompt,
      ),
    );
    final results = manager.emitStream
        .where((event) => event['event'] == 'result')
        .map((event) => event['payload'] as Map)
        .take(3)
        .toList();
    await load(
      'first',
      reportResults: true,
      onLoad:
          '''
        host.notify({id: '$machineControlNoticeId', message: 'Reworded'});
        host.notify({id: 'HOST.machine-control', message: 'Reworded'});
        host.dismissNotification('$machineControlNoticeId');
        host.dismissNotification();
        host.notify($notice);
      ''',
    );

    final delivered = await results;
    await manager.notifications.settled;
    expect(delivered.map((result) => result['status']), [
      'rejected',
      'rejected',
      'accepted',
    ]);
    expect(delivered.first['reason'], 'validation');
    expect(
      manager.notifications.value.map((notice) => (notice.id, notice.message)),
      unorderedEquals([
        (machineControlNoticeId, prompt),
        ('condition', 'Attention'),
      ]),
    );
  });

  test('reading preserves active conditions and source resolution emits no user event', () async {
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    await load('first', onLoad: 'host.notify($notice);');
    await load('second', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) => notices.map((notice) => notice.sourceId).toSet().containsAll(
        ['first', 'second'],
      ),
    );
    await manager.notifications.markRead(manager.notifications.value);
    await pumpEventQueue();
    expect(events, isEmpty);
    expect(manager.notifications.value, hasLength(2));
    await manager.unloadPlugin('first');
    await load('first', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) => notices.length == 2 && notices.last.sourceId == 'first',
    );
    await pumpEventQueue();
    expect(events, isEmpty);
    expect(manager.notifications.value.map((notice) => notice.sourceId), [
      'second',
      'first',
    ]);
  });

  test('delivery result events require notification permission', () async {
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    await load('denied', allowed: false, reportResults: true);
    manager.dispatchEvent('denied', 'notificationResult', {'id': 'condition'});
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test(
    'action routing is targeted and rejects retired plugin generations',
    () async {
      final events = <Map<String, dynamic>>[];
      final subscription = manager.emitStream.listen(events.add);
      addTearDown(subscription.cancel);
      await load('first', onLoad: 'host.notify($notice);');
      await load('second', onLoad: 'host.notify($notice);');
      await waitForNotification(
        manager.notifications,
        (notices) =>
            notices.length == 2 &&
            notices.first.sourceId == 'first' &&
            notices.last.sourceId == 'second',
      );
      final old = manager.notifications.value.first;
      final activation = manager.notifications.activation(old);
      final actionEvent = manager.emitStream.firstWhere(
        (event) => event['pluginId'] == 'first' && event['event'] == 'action',
      );
      manager.notifications.reportAction(
        activation,
        old.actions.single,
        'activated',
      );
      final delivered = await actionEvent;
      await pumpEventQueue();
      expect(delivered['pluginId'], 'first');
      expect(jsonEncode(delivered['payload']), contains('activated'));
      expect(events, hasLength(1));
      await manager.unloadPlugin('first');
      await load('first', onLoad: 'host.notify($notice);');
      manager.notifications.reportAction(
        activation,
        old.actions.single,
        'returned',
      );
      await pumpEventQueue();
      expect(events.length, 1);
    },
  );

  test(
    'notify returns a request ID and targeted durable delivery results',
    () async {
      await load('other', reportResults: true);
      final resultEvent = manager.emitStream.firstWhere(
        (event) => event['pluginId'] == 'first' && event['event'] == 'result',
      );
      await load(
        'first',
        reportResults: true,
        onLoad: 'globalThis.noticeRequest = host.notify($notice);',
      );
      final delivered = await resultEvent;
      final result = delivered['payload'] as Map;
      expect(
        result['requestId'],
        manager
            .jsRealmOf('first')
            .evaluate('globalThis.noticeRequest')
            .stringResult,
      );
      expect(result['id'], 'condition');
      expect(result['status'], 'accepted');
      expect(manager.notifications.unreadCount, 1);
    },
  );

  test(
    'validation and capacity rejections are explicit and targeted',
    () async {
      // One result per notify: the validation rejection, five accepted
      // notices and the capacity rejection. Wait for all seven rather than a
      // fixed delay, because each result round-trips through the plugin.
      final collected = manager.emitStream.take(7).toList();
      await load(
        'first',
        reportResults: true,
        onLoad: '''
      host.notify({id: 'valid-id', message: ''});
      for (let i = 0; i < 6; i++) host.notify({id: String(i), message: 'Attention'});
    ''',
      );
      final events = await collected;
      final results = events.map((event) => event['payload'] as Map).toList();
      expect(results.first['reason'], 'validation');
      expect(results.first['id'], 'valid-id');
      expect(results.last['reason'], 'capacity');
      expect(
        results.where((result) => result['status'] == 'accepted'),
        hasLength(5),
      );
      expect(events.every((event) => event['pluginId'] == 'first'), isTrue);
    },
  );

  test('storage rejection never reports acceptance', () async {
    await manager.dispose();
    final center = NotificationCenter(save: (_) async => false);
    manager = PluginManager(
      kvStore: FakeKeyValueStoreService(),
      notifications: center,
    );
    final resultEvent = manager.emitStream.firstWhere(
      (event) => event['event'] == 'result',
    );
    await load('first', reportResults: true, onLoad: 'host.notify($notice);');
    final delivered = await resultEvent;
    expect((delivered['payload'] as Map)['reason'], 'storage');
    expect(center.value, isEmpty);
  });

  test('runtime shutdown and reload retain notices while explicit unload removes them', () async {
    await load('first', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) => notices.any((notice) => notice.sourceId == 'first'),
    );
    await manager.notifications.markRead(manager.notifications.value);
    final old = manager.notifications.activation(
      manager.notifications.value.single,
    );
    await load('first');
    expect(manager.notifications.value, hasLength(1));
    expect(
      manager.notifications.isConfirmed(manager.notifications.value.single),
      isFalse,
    );
    expect(manager.notifications.isCurrent(old), isFalse);
    await load('first', onLoad: 'host.notify($notice);');
    await waitForNotification(
      manager.notifications,
      (notices) =>
          notices.length == 1 &&
          manager.notifications.isConfirmed(notices.single),
    );
    expect(manager.notifications.unreadCount, 0);
    expect(
      manager.notifications.isConfirmed(manager.notifications.value.single),
      isTrue,
    );
    await manager.dispose();
    expect(manager.notifications.value, hasLength(1));
    expect(
      manager.notifications.isConfirmed(manager.notifications.value.single),
      isFalse,
    );
  });

  test('a plugin notice may open its own declared setup surface', () async {
    final results = manager.emitStream
        .where(
          (event) =>
              event['pluginId'] == 'setup.owner' && event['event'] == 'result',
        )
        .map((event) => event['payload'] as Map)
        .take(2)
        .toList();
    await manager.loadPlugin(
      id: 'setup.owner',
      manifest: PluginManifest.fromJson({
        'id': 'setup.owner',
        'name': 'Setup owner',
        'author': 'Test',
        'description': 'Test',
        'version': '1.0.0',
        'apiVersion': 1,
        'permissions': ['api', 'emit', 'notifications'],
        'settings': <String, dynamic>{},
        'api': [
          {'id': 'setup', 'type': 'http', 'data': <String, dynamic>{}},
        ],
        'surfaces': [
          {'id': 'setup', 'role': 'setup', 'endpoint': 'setup'},
        ],
      }),
      settings: {},
      jsCode: '''
        function createPlugin(host) {
          const action = (surfaceId) => ({
            id: 'open', label: 'Set up', type: 'openPluginSurface', surfaceId
          });
          return {
            id: 'setup.owner',
            onLoad() {
              host.notify({ id: 'setup', message: 'Needs setup', action: action('setup') });
              host.notify({ id: 'bad', message: 'Bad', action: action('nope') });
            },
            onEvent(event) {
              if (event.name === 'notificationResult') host.emit('result', event.payload);
            }
          };
        }
      ''',
    );
    final delivered = await results;
    await manager.notifications.settled;

    final notice = manager.notifications.value.single;
    expect(notice.id, 'setup');
    expect(
      notice.actions.single.href,
      '/api/v1/plugins/setup.owner/setup?ui=1&surface=setup',
    );
    expect(
      delivered.map((result) => result['status']),
      containsAll(['accepted', 'rejected']),
    );
    expect(
      delivered.singleWhere((result) => result['status'] == 'rejected'),
      containsPair('reason', 'validation'),
    );
  });

  test('a device surface notice requires an active registration for the generation', () async {
    final results = manager.emitStream
        .where(
          (event) =>
              event['pluginId'] == 'device.owner' && event['event'] == 'result',
        )
        .map((event) => event['payload'] as Map)
        .take(3)
        .toList();
    await manager.loadPlugin(
      id: 'device.owner',
      manifest: PluginManifest.fromJson({
        'id': 'device.owner',
        'name': 'Device owner',
        'author': 'Test',
        'description': 'Test',
        'version': '1.0.0',
        'apiVersion': 1,
        'permissions': ['api', 'emit', 'notifications'],
        'settings': <String, dynamic>{},
        'api': [
          {
            'id': 'device-settings',
            'type': 'http',
            'data': <String, dynamic>{},
          },
        ],
        'drivers': [
          {
            'id': 'grinder',
            'type': 'sensor',
            'surfaces': [
              {
                'id': 'device-settings',
                'role': 'settings',
                'endpoint': 'device-settings',
              },
            ],
          },
        ],
      }),
      settings: {},
      jsCode: '''
          function createPlugin(host) {
            const action = (id, deviceId) => ({
              id, label: 'Open', type: 'openPluginSurface',
              surfaceId: 'device-settings', deviceId
            });
            return {
              id: 'device.owner',
              onLoad() {
                host.devices.register({
                  driverId: 'grinder',
                  instanceId: 'one',
                  name: 'Device',
                  vendor: 'Test',
                  dataChannels: [{ key: 'value', type: 'number', unit: '' }],
                  commands: []
                }, {
                  connect() {},
                  disconnect() {},
                  execute() { return { value: 1 }; }
                }).then((device) => {
                  host.notify({
                    id: 'valid', message: 'Valid',
                    action: action('valid', device.deviceId)
                  });
                  host.notify({
                    id: 'missing', message: 'Missing',
                    action: action('missing', 'plugin:device.owner:grinder:missing')
                  });
                  device.unregister().then(() => {
                    host.notify({
                      id: 'retired', message: 'Retired',
                      action: action('retired', device.deviceId)
                    });
                  });
                });
              },
              onEvent(event) {
                if (event.name === 'notificationResult') {
                  host.emit('result', event.payload);
                }
              }
            };
          }
        ''',
    );
    final delivered = await results;
    await manager.notifications.settled;

    final valid = delivered.singleWhere(
      (result) => result['status'] == 'accepted',
    );
    expect(valid['id'], 'valid');
    expect(
      delivered
          .where((result) => result['status'] == 'rejected')
          .every((result) => result['reason'] == 'validation'),
      isTrue,
    );
    final notice = manager.notifications.value.singleWhere(
      (notice) => notice.id == 'valid',
    );
    final href = Uri.parse(notice.actions.single.href!);
    expect(href.path, '/api/v1/plugins/device.owner/device-settings');
    expect(href.queryParameters['deviceId'], 'plugin:device.owner:grinder:one');
  });

  test(
    'device surface notice rejects activation after retirement or replacement',
    () async {
      const id = 'device.retire';
      await manager.loadPlugin(
        id: id,
        manifest: PluginManifest.fromJson({
          'id': id,
          'name': 'Device retire',
          'author': 'Test',
          'description': 'Test',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['api', 'emit', 'notifications'],
          'settings': <String, dynamic>{},
          'api': [
            {
              'id': 'device-settings',
              'type': 'http',
              'data': <String, dynamic>{},
            },
          ],
          'drivers': [
            {
              'id': 'grinder',
              'type': 'sensor',
              'surfaces': [
                {
                  'id': 'device-settings',
                  'role': 'settings',
                  'endpoint': 'device-settings',
                },
              ],
            },
          ],
        }),
        settings: {},
        jsCode:
            '''
        function createPlugin(host) {
          let device;
          const action = (deviceId) => ({
            id: 'open', label: 'Open', type: 'openPluginSurface',
            surfaceId: 'device-settings', deviceId
          });
          const register = () => host.devices.register({
            driverId: 'grinder',
            instanceId: 'one',
            name: 'Device',
            vendor: 'Test',
            dataChannels: [{ key: 'value', type: 'number', unit: '' }],
            commands: []
          }, {
            connect() {},
            disconnect() {},
            execute() { return { value: 1 }; }
          }).then((next) => {
            device = next;
            return next;
          });
          return {
            id: '$id',
            onLoad() {
              register().then((next) => host.notify({
                id: 'valid', message: 'Valid', action: action(next.deviceId)
              }));
            },
            onEvent(event) {
              if (event.name === 'unregister') {
                device.unregister().then(() => host.emit('unregistered', true));
              } else if (event.name === 'register') {
                register().then(() => host.emit('registered', true));
              }
            }
          };
        }
      ''',
      );
      await waitForNotification(
        manager.notifications,
        (notices) => notices.any((notice) => notice.id == 'valid'),
      );
      await manager.notifications.settled;
      final notice = manager.notifications.value.singleWhere(
        (notice) => notice.id == 'valid',
      );
      final opened = <String>[];
      final actions = NotificationActions(
        center: manager.notifications,
        onOpenAccount: () {},
        onOpenPluginSurface: (notice, href, {isStillValid}) async {
          opened.add(href);
          return PluginSurfaceLaunchOutcome.sheetClosed;
        },
      );
      addTearDown(actions.dispose);

      await actions.activate(notice, notice.actions.single);
      expect(opened, hasLength(1));
      expect(actions.errorFor(notice), isNull);

      Future<void> event(String name) async {
        final emitted = manager.emitStream.firstWhere(
          (event) => event['pluginId'] == id && event['event'] == name,
        );
        manager.dispatchEvent(
          id,
          name == 'unregistered' ? 'unregister' : 'register',
          const {},
        );
        await emitted;
      }

      await event('unregistered');
      await actions.activate(notice, notice.actions.single);
      expect(opened, hasLength(1), reason: 'retired device opened');
      expect(actions.errorFor(notice), isNotNull);

      await event('registered');
      await actions.activate(notice, notice.actions.single);
      expect(opened, hasLength(1), reason: 'replacement device opened');
      expect(actions.errorFor(notice), isNotNull);
    },
  );

  test(
    'device surface notice rechecks registration after an awaited lookup',
    () async {
      const id = 'device.pending';
      await manager.loadPlugin(
        id: id,
        manifest: PluginManifest.fromJson({
          'id': id,
          'name': 'Device pending',
          'author': 'Test',
          'description': 'Test',
          'version': '1.0.0',
          'apiVersion': 1,
          'permissions': ['api', 'emit', 'notifications'],
          'settings': <String, dynamic>{},
          'api': [
            {
              'id': 'device-settings',
              'type': 'http',
              'data': <String, dynamic>{},
            },
          ],
          'drivers': [
            {
              'id': 'grinder',
              'type': 'sensor',
              'surfaces': [
                {
                  'id': 'device-settings',
                  'role': 'settings',
                  'endpoint': 'device-settings',
                },
              ],
            },
          ],
        }),
        settings: {},
        jsCode:
            '''
        function createPlugin(host) {
          let device;
          const action = (deviceId) => ({
            id: 'open', label: 'Open', type: 'openPluginSurface',
            surfaceId: 'device-settings', deviceId
          });
          const register = () => host.devices.register({
            driverId: 'grinder',
            instanceId: 'one',
            name: 'Device',
            vendor: 'Test',
            dataChannels: [{ key: 'value', type: 'number', unit: '' }],
            commands: []
          }, {
            connect() {},
            disconnect() {},
            execute() { return { value: 1 }; }
          }).then((next) => {
            device = next;
            return next;
          });
          return {
            id: '$id',
            onLoad() {
              register().then((next) => host.notify({
                id: 'valid', message: 'Valid', action: action(next.deviceId)
              }));
            },
            onEvent(event) {
              if (event.name === 'unregister') {
                device.unregister().then(() => host.emit('unregistered', true));
              } else if (event.name === 'register') {
                register().then(() => host.emit('registered', true));
              }
            }
          };
        }
      ''',
      );
      await waitForNotification(
        manager.notifications,
        (notices) => notices.any((notice) => notice.id == 'valid'),
      );
      await manager.notifications.settled;
      final notice = manager.notifications.value.singleWhere(
        (notice) => notice.id == 'valid',
      );
      final lookupStarted = Completer<void>();
      final lookup = Completer<void>();
      final opened = <String>[];
      final actions = NotificationActions(
        center: manager.notifications,
        onOpenAccount: () {},
        onOpenPluginSurface: (notice, href, {isStillValid}) async {
          if (!lookupStarted.isCompleted) lookupStarted.complete();
          await lookup.future;
          if (isStillValid?.call() == false) {
            return PluginSurfaceLaunchOutcome.failed;
          }
          opened.add(href);
          return PluginSurfaceLaunchOutcome.sheetClosed;
        },
      );
      addTearDown(actions.dispose);

      Future<void> event(String name) async {
        final emitted = manager.emitStream.firstWhere(
          (event) => event['pluginId'] == id && event['event'] == name,
        );
        manager.dispatchEvent(
          id,
          name == 'unregistered' ? 'unregister' : 'register',
          const {},
        );
        await emitted;
      }

      final pending = actions.activate(notice, notice.actions.single);
      await lookupStarted.future;
      expect(opened, isEmpty);

      await event('unregistered');
      await event('registered');
      lookup.complete();
      await pending;

      expect(opened, isEmpty, reason: 'stale device registration opened');
      expect(actions.errorFor(notice), isNotNull);
    },
  );
}
