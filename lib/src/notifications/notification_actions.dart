import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/update_check_service.dart';
import '../settings/plugin_surface_sheet.dart';
import 'native_notification.dart';
import 'notification_center.dart';

class NotificationActions extends ChangeNotifier with WidgetsBindingObserver {
  NotificationActions({
    required this.center,
    required this.onOpenAccount,
    this.onOpenPluginSurface,
    this.onReviewMachineControl,
    this.updateCheckService,
    Future<bool> Function(Uri)? launch,
  }) : _launch =
           launch ??
           ((url) => launchUrl(url, mode: LaunchMode.externalApplication)) {
    WidgetsBinding.instance.addObserver(this);
  }

  final NotificationCenter center;
  final VoidCallback onOpenAccount;
  final Future<PluginSurfaceLaunchOutcome> Function(
    NativeNotification notice,
    String href, {
    bool Function()? isStillValid,
  })?
  onOpenPluginSurface;
  final Future<void> Function(NativeNotification notice)?
  onReviewMachineControl;
  final UpdateCheckService? updateCheckService;
  final Future<bool> Function(Uri) _launch;
  List<(NotificationActivation, NotificationAction)> _pendingReturns = const [];
  bool _leftApplication = false;
  bool _returnedDuringLaunch = false;
  bool _launching = false;
  bool _disposed = false;
  NotificationActivation? _failed;

  bool get busy => _launching;
  String? errorFor(NativeNotification notice) =>
      _failed?.notice.key == notice.key && center.isCurrent(_failed!)
      ? 'Could not open notification action'
      : null;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _leftApplication = true;
    } else if (_leftApplication) {
      _leftApplication = false;
      if (_launching) {
        _returnedDuringLaunch = true;
      } else {
        _reportReturns();
      }
    }
  }

  void _resetReturnTrackingFor(NativeNotification notice) {
    _leftApplication = false;
    _returnedDuringLaunch = false;
    _pendingReturns = _pendingReturns
        .where(
          (pending) =>
              pending.$1.notice.key != notice.key &&
              center.isCurrent(pending.$1),
        )
        .toList();
  }

  void _reportReturns() {
    final pending = _pendingReturns;
    _pendingReturns = const [];
    for (final (activation, action) in pending) {
      center.reportAction(activation, action, 'returned');
    }
  }

  Future<void> activate(
    NativeNotification notice,
    NotificationAction action, {
    Future<void> Function()? beforeOpenUpdate,
  }) async {
    final activation = center.activation(notice);
    if (_disposed ||
        _launching ||
        !center.isCurrent(activation) ||
        !notice.actions.contains(action)) {
      return;
    }
    _launching = true;
    _failed = null;
    notifyListeners();
    try {
      if (activation.binding?.canActivate?.call(action) == false) {
        throw StateError('Notification action is no longer available');
      }
      if (action.type == NotificationActionType.openDecentAccount) {
        onOpenAccount();
        center.reportAction(activation, action, 'activated');
      } else if (action.type == NotificationActionType.openPluginSurface) {
        final open = onOpenPluginSurface;
        if (open == null) throw StateError('Plugin pages are unavailable');
        _resetReturnTrackingFor(notice);
        center.reportAction(activation, action, 'activated');
        bool isStillValid() =>
            !_disposed &&
            center.isCurrent(activation) &&
            activation.binding?.canActivate?.call(action) != false;
        final outcome = await open(
          notice,
          action.href!,
          isStillValid: isStillValid,
        );
        if (_disposed) return;
        switch (outcome) {
          case PluginSurfaceLaunchOutcome.failed:
            throw StateError('Plugin page could not be opened');
          case PluginSurfaceLaunchOutcome.sheetClosed:
            center.reportAction(activation, action, 'returned');
          case PluginSurfaceLaunchOutcome.externalBrowserOpened:
            if (center.isCurrent(activation)) {
              _pendingReturns = [..._pendingReturns, (activation, action)];
            }
        }
      } else if (action.type == NotificationActionType.reviewMachineControl) {
        await onReviewMachineControl?.call(notice);
      } else if (action.type == NotificationActionType.viewUpdate ||
          action.type == NotificationActionType.downloadUpdate ||
          action.type == NotificationActionType.skipUpdate) {
        if (action.type == NotificationActionType.viewUpdate ||
            action.type == NotificationActionType.downloadUpdate) {
          await beforeOpenUpdate?.call();
        }
        if (_disposed || !center.isCurrent(activation)) return;
        await activation.binding?.onActivate?.call(action);
      } else {
        _resetReturnTrackingFor(notice);
        center.reportAction(activation, action, 'activated');
        final opened = await _launch(action.url!);
        if (!opened) throw StateError('External browser is unavailable');
        if (!_disposed && center.isCurrent(activation)) {
          _pendingReturns = [..._pendingReturns, (activation, action)];
        }
      }
    } catch (error, stackTrace) {
      if (!_disposed) {
        center.reportAction(activation, action, 'failed');
        _failed = activation;
        Logger('NotificationActions')
            .warning('Could not open notification action', error, stackTrace);
      }
    } finally {
      if (!_disposed) {
        if (_returnedDuringLaunch) {
          _returnedDuringLaunch = false;
          _reportReturns();
        }
        _launching = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingReturns = const [];
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
