import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences preferences;
  late NotificationCenter center;

  NativeNotification notice({
    String source = 'plugin',
    String id = 'condition',
    String message = 'Needs attention',
    NotificationNamespace namespace = NotificationNamespace.plugin,
    List<NotificationAction> actions = const [],
  }) => NativeNotification(
    namespace: namespace,
    sourceId: source,
    sourceName: source,
    id: id,
    message: message,
    actions: actions,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    center = NotificationCenter(preferences: preferences);
  });

  tearDown(() => center.dispose());

  test(
    'retains ordering, content, actions and read status across reconstruction',
    () async {
      await center.publish(
        notice(
          actions: [
            NotificationAction(
              id: 'help',
              label: 'Help',
              type: NotificationActionType.openExternalUrl,
              url: Uri.parse('https://example.com/help'),
            ),
          ],
        ),
      );
      await center.publish(notice(source: 'second'));
      await center.markRead(center.value);
      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);
      expect(restored.value.map((entry) => entry.sourceId), [
        'plugin',
        'second',
      ]);
      expect(restored.unreadCount, 0);
      expect(restored.value.first.actions.single.url!.host, 'example.com');
      expect(restored.isConfirmed(restored.value.first), isFalse);
    },
  );

  test(
    'identical publications retain read state and position after restart',
    () async {
      await center.publish(notice());
      await center.publish(notice(source: 'second'));
      await center.markRead(center.value);
      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);
      await restored.publish(notice());
      expect(restored.unreadCount, 0);
      expect(restored.value.first.sourceId, 'plugin');
      await restored.publish(notice(message: 'Changed'));
      expect(restored.unreadCount, 1);
      expect(restored.value.first.sourceId, 'plugin');
    },
  );

  test('opening marks only the captured content revisions read', () async {
    await center.publish(notice());
    final openingSnapshot = center.value;
    await center.publish(notice(message: 'Changed while opening'));
    await center.publish(notice(source: 'arrival'));
    await center.markRead(openingSnapshot);
    expect(center.unreadCount, 2);
    await center.markRead(center.value);
    expect(center.unreadCount, 0);
    await center.publish(notice(source: 'later'));
    expect(center.unreadCount, 1);
  });

  test('action changes mark a read notice unread', () async {
    await center.publish(notice());
    await center.markRead(center.value);
    await center.publish(
      notice(
        actions: [
          const NotificationAction(
            id: 'account',
            label: 'Sign In',
            type: NotificationActionType.openDecentAccount,
          ),
        ],
      ),
    );
    expect(center.unreadCount, 1);
  });

  test(
    'read changes preserve bindings but retirement invalidates stale actions',
    () async {
      final phases = <String>[];
      final binding = NotificationBinding(
        onAction: (_, phase) => phases.add(phase),
      );
      await center.publish(notice(), binding: binding);
      final ticket = center.activation(center.value.single);
      await center.markRead(center.value);
      expect(center.isCurrent(ticket), isTrue);
      center.retireSource(NotificationNamespace.plugin, 'plugin');
      expect(center.value, hasLength(1));
      expect(center.isConfirmed(center.value.single), isFalse);
      expect(center.isCurrent(ticket), isFalse);
      await center.publish(
        notice(),
        binding: NotificationBinding(onAction: (_, phase) => phases.add(phase)),
      );
      expect(center.isCurrent(ticket), isFalse);
      expect(center.unreadCount, 0);
    },
  );

  test(
    'source resolution is durable and a new occurrence becomes unread',
    () async {
      await center.publish(notice());
      await center.markRead(center.value);
      await center.removeSource(NotificationNamespace.plugin, 'plugin');
      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);
      expect(restored.value, isEmpty);
      await restored.publish(notice());
      expect(restored.unreadCount, 1);
    },
  );

  test(
    'failed saves preserve publication, read and resolution state',
    () async {
      var fail = false;
      final failing = NotificationCenter(save: (_) async => !fail);
      addTearDown(failing.dispose);
      await failing.publish(notice());
      final previous = failing.value;
      fail = true;
      await expectLater(
        failing.publish(notice(source: 'second')),
        throwsA(isA<NotificationStorageException>()),
      );
      await expectLater(
        failing.markRead(previous),
        throwsA(isA<NotificationStorageException>()),
      );
      await expectLater(
        failing.removeSource(NotificationNamespace.plugin, 'plugin'),
        throwsA(isA<NotificationStorageException>()),
      );
      expect(failing.value, same(previous));
      expect(failing.unreadCount, 1);
      expect(failing.error, isNotNull);
      fail = false;
      await failing.markRead(previous);
      expect(failing.unreadCount, 0);
      expect(failing.error, isNull);
    },
  );

  test(
    'corrupt or unknown snapshots are preserved and block destructive writes',
    () async {
      for (final raw in [
        'not JSON',
        '{"version":999,"notices":[]}',
        '{"version":1,"notices":[{}]}',
      ]) {
        await preferences.setString(NotificationCenter.storageKey, raw);
        final restored = NotificationCenter(preferences: preferences);
        expect(restored.error, isNotNull);
        await expectLater(
          restored.publish(notice()),
          throwsA(isA<NotificationStorageException>()),
        );
        expect(preferences.getString(NotificationCenter.storageKey), raw);
        restored.dispose();
      }
    },
  );

  test('serializes storage and exposes no unsaved mutations', () async {
    final saved = <Completer<bool>>[];
    final delayed = NotificationCenter(
      save: (_) {
        final completion = Completer<bool>();
        saved.add(completion);
        return completion.future;
      },
    );
    addTearDown(delayed.dispose);
    final first = delayed.publish(notice());
    final second = delayed.publish(notice(source: 'second'));
    await Future<void>.delayed(Duration.zero);
    expect(saved, hasLength(1));
    expect(delayed.value, isEmpty);
    saved.first.complete(true);
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(delayed.value, hasLength(1));
    expect(saved, hasLength(2));
    saved.last.complete(true);
    await second;
    expect(delayed.value, hasLength(2));
  });

  test(
    'plugin saturation reserves both host entries and recovers after removal',
    () async {
      for (var source = 0; source < 4; source++) {
        for (var id = 0; id < 5; id++) {
          await center.publish(notice(source: '$source', id: '$id'));
        }
      }
      await expectLater(
        center.publish(notice(source: 'fifth')),
        throwsA(isA<NotificationCapacityException>()),
      );
      await center.publish(
        notice(source: 'updates', namespace: NotificationNamespace.host),
      );
      await center.publish(
        notice(
          source: 'account-migration',
          namespace: NotificationNamespace.host,
        ),
      );
      expect(center.value, hasLength(22));
      await center.removeSource(NotificationNamespace.plugin, '0');
      await center.publish(notice(source: 'fifth'));
      expect(center.value, hasLength(18));
    },
  );

  test(
    'two host sources coexist and restore without consuming plugin capacity',
    () async {
      await center.publish(
        notice(source: 'app-update', namespace: NotificationNamespace.host),
      );
      await center.publish(
        notice(
          source: 'account-migration',
          namespace: NotificationNamespace.host,
        ),
      );
      await center.markRead(center.value);
      await expectLater(
        center.publish(
          notice(source: 'third-host', namespace: NotificationNamespace.host),
        ),
        throwsA(isA<NotificationCapacityException>()),
      );
      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);
      expect(restored.error, isNull);
      expect(restored.value.map((entry) => entry.sourceId), [
        'app-update',
        'account-migration',
      ]);
      expect(restored.unreadCount, 0);
      await restored.publish(
        notice(
          source: 'app-update',
          id: 'new-version',
          namespace: NotificationNamespace.host,
        ),
      );
      expect(restored.value, hasLength(2));
      expect(restored.value.last.sourceId, 'account-migration');
    },
  );

  test('restoring multiple notices from one host source preserves the rejected snapshot', () async {
    final raw = jsonEncode({
      'version': 1,
      'notices': [
        for (final id in ['one', 'two'])
          notice(
            source: 'app-update',
            id: id,
            namespace: NotificationNamespace.host,
          ).withState(revision: 1).toJson(),
      ],
    });
    await preferences.setString(NotificationCenter.storageKey, raw);
    final restored = NotificationCenter(preferences: preferences);
    addTearDown(restored.dispose);
    expect(restored.error, isNotNull);
    expect(restored.value, isEmpty);
    expect(preferences.getString(NotificationCenter.storageKey), raw);
  });

  test('host and plugin IDs cannot collide', () async {
    await center.publish(notice(source: 'updates'));
    await center.publish(
      notice(source: 'updates', namespace: NotificationNamespace.host),
    );
    await center.removeSource(NotificationNamespace.plugin, 'updates');
    expect(center.value.single.namespace, NotificationNamespace.host);
  });

  test(
    'machine-control Review notices survive restore with other notices',
    () async {
      const review = NotificationAction(
        id: 'review',
        label: 'Review',
        type: NotificationActionType.reviewMachineControl,
      );
      await center.publish(
        notice(
          source: 'skale.plugin',
          id: 'host.machine-control',
          message: 'Allow skale.plugin to control the machine?',
          actions: [review],
        ),
      );
      await center.publish(
        notice(source: 'other.plugin', id: 'condition', message: 'Other'),
      );

      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);

      expect(restored.error, isNull);
      expect(restored.value.map((entry) => entry.sourceId), [
        'skale.plugin',
        'other.plugin',
      ]);
      final machine = restored.value.first;
      expect(machine.id, 'host.machine-control');
      expect(
        machine.actions.single.type,
        NotificationActionType.reviewMachineControl,
      );

      await restored.publish(
        notice(source: 'third.plugin', id: 'later', message: 'Later'),
      );
      expect(restored.error, isNull);
      expect(
        restored.value.map((entry) => entry.sourceId),
        contains('third.plugin'),
      );
    },
  );

  test(
    'plugin-owned notices cannot restore host-only Review actions',
    () async {
      final raw = jsonEncode({
        'version': 1,
        'notices': [
          notice(
            source: 'plugin',
            id: 'setup',
            actions: [
              const NotificationAction(
                id: 'review',
                label: 'Review',
                type: NotificationActionType.reviewMachineControl,
              ),
            ],
          ).withState(revision: 1).toJson(),
        ],
      });
      await preferences.setString(NotificationCenter.storageKey, raw);
      final restored = NotificationCenter(preferences: preferences);
      addTearDown(restored.dispose);
      expect(restored.error, isNotNull);
      expect(restored.value, isEmpty);
    },
  );

  test(
    'replacement content and its action binding become visible together',
    () async {
      final phases = <String>[];
      const action = NotificationAction(
        id: 'account',
        label: 'Sign In',
        type: NotificationActionType.openDecentAccount,
      );
      await center.publish(
        notice(actions: [action]),
        binding: NotificationBinding(onAction: (_, _) => phases.add('old')),
      );
      center.addListener(() {
        final current = center.value.single;
        if (current.message == 'Changed') {
          center.reportAction(
            center.activation(current),
            current.actions.single,
            'activated',
          );
        }
      });
      await center.publish(
        notice(message: 'Changed', actions: [action]),
        binding: NotificationBinding(onAction: (_, _) => phases.add('new')),
      );
      expect(phases, ['new']);
    },
  );
}
