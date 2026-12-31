import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:logging/logging.dart';

class ForegroundTaskService {
  static final _log = Logger("ForegroundTaskService");

  static ForegroundServiceGraceTimer? _graceTimer;
  static StreamSubscription? _machineSubscription;
  static Object? _machineWatchToken;
  static Future<bool>? _startFuture;
  static bool _keepRunning = false;

  static void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'foreground_service',
        channelName: 'Foreground Service Notification',
        channelDescription:
            'This notification appears when the foreground service is running.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(60000),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  static Future<bool> start() {
    return _startFuture ??= _start().whenComplete(() => _startFuture = null);
  }

  static Future<bool> _start() async {
    try {
      final isRunning = await FlutterForegroundTask.isRunningService;
      if (isRunning) {
        _log.info("Foreground service already running");
        return true;
      }

      final started = await FlutterForegroundTask.startService(
        notificationTitle: "Streamline Active",
        notificationText: "Maintaining connections",
        callback: startCallback,
      );

      switch (started) {
        case ServiceRequestSuccess():
          _log.info("Foreground service started successfully");
          return true;
        case ServiceRequestFailure(:final error):
          _log.warning("Failed to start foreground service: $error");
          return false;
      }
    } catch (e, st) {
      _log.severe("Error starting foreground service", e, st);
      return false;
    }
  }

  static Future<bool> _stopServiceOnly() async {
    try {
      final isRunning = await FlutterForegroundTask.isRunningService;
      if (!isRunning) {
        _log.fine("Foreground service not running, nothing to stop");
        return true;
      }

      final stopped = await FlutterForegroundTask.stopService();
      switch (stopped) {
        case ServiceRequestSuccess():
          _log.info("Foreground service stopped successfully");
          return true;
        case ServiceRequestFailure(:final error):
          _log.warning("Failed to stop foreground service: $error");
          return false;
      }
    } catch (e, st) {
      _log.severe("Error stopping foreground service", e, st);
      return false;
    }
  }

  static Future<void> stop() async {
    _machineWatchToken = null;
    _machineSubscription?.cancel();
    _machineSubscription = null;
    _graceTimer?.dispose();
    _graceTimer = null;
    await _stopServiceOnly();
  }

  static Object watchMachineConnection(Stream<dynamic> machineStream) {
    final token = Object();
    _machineWatchToken = token;
    _machineSubscription?.cancel();
    _graceTimer?.dispose();
    _graceTimer = ForegroundServiceGraceTimer(
      keepRunning: _keepRunning,
      onStop: () => _stopServiceOnly(),
      onStart: () => start(),
    );

    bool isFirstEmission = true;
    _machineSubscription = machineStream.listen((machine) {
      if (isFirstEmission && machine == null) {
        isFirstEmission = false;
        _graceTimer?.onMachineDisconnectedObserved();
        return;
      }
      isFirstEmission = false;
      if (machine != null) {
        _graceTimer?.onMachineConnected();
      } else {
        _graceTimer?.onMachineDisconnected();
      }
    });
    return token;
  }

  @visibleForTesting
  static ForegroundServiceGraceTimer? get graceTimerForTesting => _graceTimer;

  static void setKeepRunning(bool value) {
    if (value == _keepRunning) return;
    _keepRunning = value;
    _graceTimer?.setKeepRunning(value);
  }

  static Future<void> requestBatteryOptimizationExemption() async {
    try {
      if (await FlutterForegroundTask.isIgnoringBatteryOptimizations) return;
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    } catch (e, st) {
      _log.warning("Battery optimization exemption request failed", e, st);
    }
  }

  static void unwatchMachineConnection(Object token) {
    if (!identical(_machineWatchToken, token)) return;
    _machineWatchToken = null;
    _machineSubscription?.cancel();
    _machineSubscription = null;
    _graceTimer?.dispose();
    _graceTimer = null;
  }
}

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(FirstTaskHandler());
}

class FirstTaskHandler extends TaskHandler {
  final _log = Logger("ForegroundTaskHandler");
  int _eventCount = 0;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter sendPort) async {
    _log.info("Foreground service started at $timestamp");
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _log.info("Foreground service destroyed. Timeout: $isTimeout");
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    _eventCount++;

    if (_eventCount % 5 == 0) {
      _log.fine(
        'Foreground service heartbeat: $_eventCount events, uptime: ${_formatUptime()}',
      );
    }
  }

  @override
  void onNotificationPressed() {
    _log.info('Notification tapped - bringing app to foreground');
  }

  String _formatUptime() {
    final minutes = _eventCount;
    if (minutes < 60) {
      return '${minutes}m';
    }
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    return '${hours}h ${remainingMinutes}m';
  }
}

class ForegroundServiceGraceTimer {
  final Duration gracePeriod;
  final Future<bool> Function() onStop;
  final Future<bool> Function() onStart;
  final _log = Logger("ForegroundServiceGraceTimer");

  Timer? _graceTimer;
  bool _reconciling = false;
  bool _reconcilePending = false;
  bool _serviceStopped = false;
  bool _machineDisconnected = false;
  bool _keepRunning;
  bool _desiredRunning = true;
  String _startNotificationText = 'Connected to DE1';
  bool _disposed = false;

  ForegroundServiceGraceTimer({
    this.gracePeriod = const Duration(minutes: 5),
    required this.onStop,
    required this.onStart,
    this._keepRunning = false,
  });

  @visibleForTesting
  bool get keepRunningForTesting => _keepRunning;
  @visibleForTesting
  bool get machineDisconnectedForTesting => _machineDisconnected;
  @visibleForTesting
  bool get hasGraceTimerForTesting => _graceTimer != null;
  @visibleForTesting
  bool get serviceStoppedForTesting => _serviceStopped;

  Future<void> _updateNotification(String title, String text) async {
    try {
      final isRunning = await FlutterForegroundTask.isRunningService;
      if (isRunning) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
        );
      }
    } catch (e) {
      _log.warning('Failed to update notification: $e');
    }
  }

  void _kick() {
    if (_disposed) return;
    if (_reconciling) {
      _reconcilePending = true;
      return;
    }
    _reconciling = true;
    _reconcilePending = false;
    unawaited(_reconcile());
  }

  Future<void> _reconcile() async {
    try {
      while (!_disposed) {
        if (_desiredRunning && _serviceStopped) {
          final bool started;
          try {
            started = await onStart();
          } catch (e, st) {
            _log.warning('Failed to restart foreground service: $e', e, st);
            return;
          }
          if (_disposed) return;
          if (!started) {
            _log.warning('Failed to restart foreground service');
            return;
          }
          _serviceStopped = false;
          await _updateNotification(
            'Streamline Active',
            _startNotificationText,
          );
          if (_disposed) return;
          continue;
        }
        if (!_desiredRunning && !_serviceStopped) {
          final bool stopped;
          try {
            stopped = await onStop();
          } catch (e, st) {
            _log.warning('Failed to stop foreground service: $e', e, st);
            return;
          }
          if (_disposed) return;
          if (!stopped) {
            _log.warning('Failed to stop foreground service');
            return;
          }
          _serviceStopped = true;
          continue;
        }
        return;
      }
    } finally {
      _reconciling = false;
      if (!_disposed && _reconcilePending) {
        _reconcilePending = false;
        _kick();
      }
    }
  }

  void onMachineConnected() {
    _machineDisconnected = false;
    _desiredRunning = true;
    _startNotificationText = 'Connected to DE1';
    _graceTimer?.cancel();
    _graceTimer = null;

    if (_serviceStopped) {
      _log.info('Machine reconnected - restarting foreground service');
      _kick();
    } else {
      _updateNotification('Streamline Active', 'Connected to DE1');
    }
  }

  void setKeepRunning(bool value) {
    if (value == _keepRunning) return;
    _keepRunning = value;
    if (!value) {
      if (_machineDisconnected) onMachineDisconnected();
      return;
    }
    _graceTimer?.cancel();
    _graceTimer = null;
    _desiredRunning = true;
    _startNotificationText = _keepRunningText;
    if (_serviceStopped) {
      _log.info('Keep running enabled - restarting foreground service');
      _kick();
    } else if (_machineDisconnected) {
      _updateNotification('Streamline Active', _keepRunningText);
    }
  }

  static const _keepRunningText = 'Running in the background';

  void onMachineDisconnectedObserved() {
    _machineDisconnected = true;
  }

  void onMachineDisconnected() {
    _machineDisconnected = true;
    _graceTimer?.cancel();
    _graceTimer = null;
    if (_keepRunning) {
      _log.info('Machine disconnected - keeping foreground service running');
      _desiredRunning = true;
      _startNotificationText = _keepRunningText;
      if (_serviceStopped) {
        _kick();
      } else {
        _updateNotification('Streamline: Disconnected', _keepRunningText);
      }
      return;
    }
    _log.info(
      'Machine disconnected - starting ${gracePeriod.inMinutes}m grace period',
    );
    _graceTimer = Timer(gracePeriod, () {
      _log.info('Grace period expired - stopping foreground service');
      _graceTimer = null;
      _desiredRunning = false;
      _kick();
    });
    _updateNotification(
      'Streamline: Disconnected',
      'Will stop in ${gracePeriod.inMinutes} minutes if no reconnection',
    );
  }

  void dispose() {
    _disposed = true;
    _graceTimer?.cancel();
    _graceTimer = null;
  }
}
