import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_center.dart';

import 'plugin_test_helpers.dart';

void main() {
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
    await Future<void>.delayed(const Duration(milliseconds: 20));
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
      await load(
        'denied',
        allowed: false,
        onLoad:
            '''
      pluginHostBridge.notify(pluginBridgeToken, pluginGeneration, $notice);
      globalThis.host.notify('first', pluginGeneration, $notice);
    ''',
      );
      expect(manager.notifications.value.single.sourceId, 'first');
    },
  );

  test('dismiss and unload cannot clear another plugin notification', () async {
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    await load('first', onLoad: 'host.notify($notice);');
    await load(
      'second',
      onLoad: 'host.notify($notice); host.dismissNotification("condition");',
    );
    expect(manager.notifications.value.single.sourceId, 'first');
    await load('second', onLoad: 'host.notify($notice);');
    await manager.unloadPlugin('first');
    expect(manager.notifications.value.single.sourceId, 'second');
    await Future<void>.delayed(const Duration(milliseconds: 20));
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
    await manager.notifications.markRead(manager.notifications.value);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events, isEmpty);
    expect(manager.notifications.value, hasLength(2));
    await manager.unloadPlugin('first');
    await load('first', onLoad: 'host.notify($notice);');
    await Future<void>.delayed(const Duration(milliseconds: 20));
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
    await Future<void>.delayed(const Duration(milliseconds: 20));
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
      final old = manager.notifications.value.first;
      final activation = manager.notifications.activation(old);
      manager.notifications.reportAction(
        activation,
        old.actions.single,
        'activated',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.single['pluginId'], 'first');
      expect(jsonEncode(events.single['payload']), contains('activated'));
      await manager.unloadPlugin('first');
      await load('first', onLoad: 'host.notify($notice);');
      manager.notifications.reportAction(
        activation,
        old.actions.single,
        'returned',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events.length, 1);
    },
  );

  test(
    'notify returns a request ID and targeted durable delivery results',
    () async {
      final events = <Map<String, dynamic>>[];
      final subscription = manager.emitStream.listen(events.add);
      addTearDown(subscription.cancel);
      await load('other', reportResults: true);
      await load(
        'first',
        reportResults: true,
        onLoad: 'globalThis.noticeRequest = host.notify($notice);',
      );
      expect(events.single['pluginId'], 'first');
      final result = events.single['payload'] as Map;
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
    final events = <Map<String, dynamic>>[];
    final subscription = manager.emitStream.listen(events.add);
    addTearDown(subscription.cancel);
    await load('first', reportResults: true, onLoad: 'host.notify($notice);');
    expect((events.single['payload'] as Map)['reason'], 'storage');
    expect(center.value, isEmpty);
  });

  test('runtime shutdown and reload retain notices while explicit unload removes them', () async {
    await load('first', onLoad: 'host.notify($notice);');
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
    final results = <Object?>[];
    final sub = manager.emitStream.listen((e) => results.add(e['payload']));
    addTearDown(sub.cancel);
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
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final notice = manager.notifications.value.single;
    expect(notice.id, 'setup');
    expect(
      notice.actions.single.href,
      '/api/v1/plugins/setup.owner/setup?ui=1&surface=setup',
    );
    expect(
      results.map((r) => (r as Map)['status'] ?? r).toList(),
      containsAll(['accepted', 'rejected']),
    );
    expect(
      results.whereType<Map>().where((r) => r['status'] == 'rejected').single,
      containsPair('reason', 'validation'),
    );
  });
}
