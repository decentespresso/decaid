import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/notifications/account_migration_notifications.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Account extends Fake implements DecentAccountService {
  final changes = StreamController<void>.broadcast(sync: true);
  bool migratable = true;
  bool loggedIn = true;
  Completer<bool>? gate;
  bool failCheck = false;

  @override
  Stream<void> get identityAuthorityChanges => changes.stream;

  @override
  Future<bool> legacyAccountMigratable() async {
    if (failCheck) throw StateError('unavailable');
    return gate?.future ?? migratable;
  }

  @override
  Future<bool> isLoggedIn() async => loggedIn;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences preferences;
  late NotificationCenter center;
  late _Account account;
  AccountMigrationNotifications? owner;

  AccountMigrationNotifications start() =>
      owner = AccountMigrationNotifications(center: center, account: account);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    center = NotificationCenter(preferences: preferences);
    account = _Account();
    owner = null;
  });

  tearDown(() async {
    await owner?.dispose();
    await account.changes.close();
    center.dispose();
  });

  test(
    'eligible legacy account gets one account-page action, not browser login',
    () async {
      await start().settled;
      final notice = center.value.single;
      expect(notice.sourceId, AccountMigrationNotifications.sourceId);
      expect(notice.namespace, NotificationNamespace.host);
      expect(
        notice.message,
        contains('your preferred method on the Decent website'),
      );
      expect(
        notice.actions.single.type,
        NotificationActionType.openDecentAccount,
      );
      var opened = 0;
      final actions = NotificationActions(
        center: center,
        onOpenAccount: () => opened++,
        launch: (_) async => throw StateError('must not launch a browser'),
      );
      addTearDown(actions.dispose);
      await actions.activate(notice, notice.actions.single);
      expect(opened, 1);
    },
  );

  for (final (migratable, loggedIn) in [
    (false, true),
    (false, false),
    (true, false),
  ]) {
    test(
      'no nudge when migratable=$migratable and loggedIn=$loggedIn',
      () async {
        account.migratable = migratable;
        account.loggedIn = loggedIn;
        await start().settled;
        expect(center.value, isEmpty);
      },
    );
  }

  test('repeated account events and restart preserve the read state', () async {
    await start().settled;
    await center.markRead(center.value);
    final revision = center.value.single.revision;
    account.changes.add(null);
    account.changes.add(null);
    await owner!.settled;
    expect(center.value, hasLength(1));
    expect(center.unreadCount, 0);
    expect(center.value.single.revision, revision);

    await owner!.dispose();
    center.dispose();
    center = NotificationCenter(preferences: preferences);
    expect(center.isConfirmed(center.value.single), isFalse);
    await start().settled;
    expect(center.unreadCount, 0);
    expect(center.value.single.revision, revision);
    expect(center.isConfirmed(center.value.single), isTrue);
  });

  test('migration removes only its own notice and retires stale actions immediately', () async {
    await center.publish(
      NativeNotification(
        namespace: NotificationNamespace.host,
        sourceId: 'app-update',
        sourceName: 'Decaid',
        id: 'next-version',
        message: 'Update available',
      ),
    );
    await start().settled;
    final migration = center.value.last;
    final activation = center.activation(migration);
    expect(center.value, hasLength(2));
    account.migratable = false;
    account.changes.add(null);
    expect(center.isCurrent(activation), isFalse);
    await owner!.settled;
    expect(center.value.single.sourceId, 'app-update');
  });

  test('unlink removes the migration notice', () async {
    await start().settled;
    account.loggedIn = false;
    account.changes.add(null);
    await owner!.settled;
    expect(center.value, isEmpty);
  });

  test(
    'a late eligibility result cannot publish after account changes',
    () async {
      final gate = Completer<bool>();
      account.gate = gate;
      start();
      await Future<void>.delayed(Duration.zero);
      account.gate = null;
      account.migratable = false;
      account.changes.add(null);
      gate.complete(true);
      await owner!.settled;
      expect(center.value, isEmpty);
    },
  );

  test('disposal cancels observation and fences pending checks', () async {
    final gate = Completer<bool>();
    account.gate = gate;
    start();
    await Future<void>.delayed(Duration.zero);
    final disposal = owner!.dispose();
    gate.complete(true);
    await disposal;
    expect(account.changes.hasListener, isFalse);
    expect(center.value, isEmpty);
    owner = null;
  });

  test('failed eligibility can recover on the next account event', () async {
    account.failCheck = true;
    await start().settled;
    expect(center.value, isEmpty);
    account.failCheck = false;
    account.changes.add(null);
    await owner!.settled;
    expect(center.value, hasLength(1));
  });
}
