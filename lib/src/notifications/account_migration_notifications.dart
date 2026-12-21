import 'dart:async';

import 'package:logging/logging.dart';

import '../services/account/decent_account_service.dart';
import 'native_notification.dart';
import 'notification_center.dart';

class AccountMigrationNotifications {
  AccountMigrationNotifications({required this.center, required this.account}) {
    _subscription = account.identityAuthorityChanges.listen((_) => _schedule());
    _schedule();
  }

  static const sourceId = 'account-migration';
  final NotificationCenter center;
  final DecentAccountService account;
  late final StreamSubscription<void> _subscription;
  Future<void> _pending = Future.value();
  int _generation = 0;
  bool _disposed = false;

  Future<void> get settled async {
    await Future<void>.delayed(Duration.zero);
    await _pending;
  }

  void _schedule() {
    if (_disposed) return;
    final generation = ++_generation;
    center.retireSource(NotificationNamespace.host, sourceId);
    _pending = _pending.then((_) => _synchronize(generation)).catchError((
      Object _,
    ) {
      Logger('AccountMigrationNotifications')
          .warning('Could not update the account migration notification');
    });
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  Future<void> _synchronize(int generation) async {
    if (!_isCurrent(generation)) return;
    final eligible =
        await account.legacyAccountMigratable() && await account.isLoggedIn();
    if (!_isCurrent(generation)) return;
    if (!eligible) {
      await center.removeSource(NotificationNamespace.host, sourceId);
      return;
    }
    await center.publish(
      NativeNotification(
        namespace: NotificationNamespace.host,
        sourceId: sourceId,
        sourceName: 'Decaid',
        id: 'browser-sign-in-v1',
        message:
            'Your Decent account uses password sign-in. Switch to browser '
            'sign-in with your preferred method on the Decent website, without '
            'keeping your password in Decaid. '
            'Your current login keeps working until you switch.',
        actions: const [
          NotificationAction(
            id: 'open-account',
            label: 'Update sign-in',
            type: NotificationActionType.openDecentAccount,
          ),
        ],
      ),
      binding: NotificationBinding(
        owner: this,
        isAlive: () => _isCurrent(generation),
      ),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    center.retireSource(NotificationNamespace.host, sourceId);
    await _subscription.cancel();
    await _pending;
  }
}
