import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';

class OnboardingSystemUiLease {
  const OnboardingSystemUiLease._(this.id);

  final int id;

  @override
  String toString() => 'OnboardingSystemUiLease($id)';
}

class OnboardingSystemUiChannel {
  const OnboardingSystemUiChannel();

  static const MethodChannel _platform = MethodChannel(
    'com.reaprime/onboarding_system_ui',
  );

  Future<void> begin(int token) => _platform.invokeMethod<void>('begin', token);

  Future<void> end(int token) => _platform.invokeMethod<void>('end', token);

  Future<void> reapply(int token) =>
      _platform.invokeMethod<void>('reapply', token);
}

class OnboardingSystemUi {
  OnboardingSystemUi({
    OnboardingSystemUiChannel? channel,
    bool? isAndroid,
    Duration? keyboardReapplyDelay,
    Duration Function()? clock,
  }) : _channel = channel ?? const OnboardingSystemUiChannel(),
       _isAndroid = isAndroid ?? Platform.isAndroid,
       _keyboardReapplyDelay = keyboardReapplyDelay ?? keyboardReapplyFloor,
       _clock = clock ?? _stopwatchClock();

  static Duration Function() _stopwatchClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  static final Logger _log = Logger('OnboardingSystemUi');
  static int _tokenSequence = 0;

  static const Duration keyboardReapplyFloor = Duration(milliseconds: 1100);

  final OnboardingSystemUiChannel _channel;
  final bool _isAndroid;
  final Duration _keyboardReapplyDelay;
  final Duration Function() _clock;

  OnboardingSystemUiLease? _lease;
  int? _appliedToken;
  bool _foreground = true;
  bool _resumed = true;
  bool _keyboardVisible = false;
  Timer? _keyboardReapply;
  Duration? _reapplyDueAt;
  bool _disposed = false;

  OnboardingSystemUiLease? begin() {
    if (_disposed || !_isAndroid) return null;
    final existing = _lease;
    if (existing != null) return existing;
    final lease = OnboardingSystemUiLease._(++_tokenSequence);
    _lease = lease;
    _sync();
    return lease;
  }

  void end(OnboardingSystemUiLease? lease) {
    final current = _lease;
    if (_disposed || lease == null || current == null) return;
    if (lease.id != current.id) return;
    _lease = null;
    _reapplyDueAt = null;
    _sync();
  }

  void reapply() {
    final token = _appliedToken;
    if (_disposed ||
        token == null ||
        !_foreground ||
        !_resumed ||
        _keyboardVisible) {
      return;
    }
    if (_holdForCooldown()) return;
    _send(_channel.reapply(token), 'reapply');
  }

  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    _sync();
  }

  void setLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    final resumed = state == AppLifecycleState.resumed;
    if (_resumed == resumed) return;
    _resumed = resumed;
    if (!resumed) {
      _cancelKeyboardReapply();
      return;
    }
    if (_reapplyDueAt != null) reapply();
  }

  void setKeyboardVisible(bool visible) {
    if (_disposed || _keyboardVisible == visible) return;
    _keyboardVisible = visible;
    _cancelKeyboardReapply();
    if (visible || _lease == null) {
      _reapplyDueAt = null;
      return;
    }
    _reapplyDueAt = _clock() + _keyboardReapplyDelay;
    reapply();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelKeyboardReapply();
    _reapplyDueAt = null;
    _lease = null;
    _release();
  }

  void _sync() {
    if (_disposed) return;
    if (_lease != null && _foreground) {
      if (_appliedToken == null) {
        final token = ++_tokenSequence;
        _appliedToken = token;
        _send(_channel.begin(token), 'begin');
        _holdForCooldown();
      }
      return;
    }
    _cancelKeyboardReapply();
    _release();
  }

  bool _holdForCooldown() {
    final due = _reapplyDueAt;
    if (due == null) return false;
    final remaining = due - _clock();
    if (remaining <= Duration.zero) {
      _reapplyDueAt = null;
      return false;
    }
    if (_resumed && !_keyboardVisible) {
      _keyboardReapply ??= Timer(remaining, _reapplyAfterKeyboard);
    }
    return true;
  }

  void _release() {
    final token = _appliedToken;
    if (token == null) return;
    _appliedToken = null;
    _send(_channel.end(token), 'end');
  }

  void _cancelKeyboardReapply() {
    _keyboardReapply?.cancel();
    _keyboardReapply = null;
  }

  void _reapplyAfterKeyboard() {
    _keyboardReapply = null;
    _reapplyDueAt = null;
    reapply();
  }

  void _send(Future<void> call, String method) {
    unawaited(
      call.catchError((Object error, StackTrace stack) {
        _log.fine('onboarding system UI $method failed', error, stack);
      }),
    );
  }
}
