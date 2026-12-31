import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

class TasteMotion extends ChangeNotifier {
  static const double _glideTime = 0.05;
  static const double _fadeTime = 0.06;
  static const double _asideTime = 0.09;
  static const double _settled = 0.002;
  static const double _sideSwitch = 0.05;

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  bool _instant = false;

  Offset _target = Offset.zero;
  Offset _lag = Offset.zero;
  Offset _side = const Offset(-1, -1);
  Offset _aside = const Offset(-1, -1);
  bool _present = false;
  bool _pressed = false;
  double _presence = 0;
  double _press = 0;

  TasteMotion(TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
  }

  Offset get position => _target + _lag;

  Offset get target => _target;

  Offset get aside => _aside;

  double get presence => _presence;

  double get press => _press;

  set instant(bool value) {
    _instant = value;
    if (value) _finish();
  }

  void hold(bool pressed) {
    _pressed = pressed;
    _wake();
  }

  void follow(Offset point) {
    _target = point;
    _side = Offset(_sideOf(point.dx, _side.dx), _sideOf(point.dy, _side.dy));
    _wake();
  }

  void glideTo(Offset point) {
    if (_presence > 0) {
      _lag += _target - point;
    } else {
      _lag = Offset.zero;
      _side = Offset(point.dx > 0 ? -1 : 1, point.dy > 0 ? -1 : 1);
      _aside = _side;
    }
    _present = true;
    follow(point);
  }

  void hide() {
    _present = false;
    _pressed = false;
    _wake();
  }

  static double _sideOf(double value, double current) =>
      value.abs() < _sideSwitch ? current : -value.sign;

  void _wake() {
    if (_instant) {
      _finish();
    } else if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
    notifyListeners();
  }

  void _tick(Duration elapsed) {
    final seconds = (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    final glide = math.exp(-seconds / _glideTime);
    final fade = math.exp(-seconds / _fadeTime);
    _lag *= glide;
    _presence = _presenceGoal + (_presence - _presenceGoal) * fade;
    _press = _pressGoal + (_press - _pressGoal) * fade;
    _aside = _side + (_aside - _side) * math.exp(-seconds / _asideTime);
    if (_isSettled) {
      _finish();
      _ticker.stop();
    }
    notifyListeners();
  }

  double get _presenceGoal => _present ? 1 : 0;

  double get _pressGoal => _pressed ? 1 : 0;

  bool get _isSettled =>
      _lag.distance < _settled &&
      (_aside - _side).distance < _settled &&
      (_presence - _presenceGoal).abs() < _settled &&
      (_press - _pressGoal).abs() < _settled;

  void _finish() {
    _lag = Offset.zero;
    _aside = _side;
    _presence = _presenceGoal;
    _press = _pressGoal;
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}
