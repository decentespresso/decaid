import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:reaprime/src/debug_feature/debug_item_details_view.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/realtime_shot_feature/realtime_shot_feature.dart';
import 'package:reaprime/src/realtime_steam_feature/realtime_steam_feature.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:rxdart/rxdart.dart';

const _machineControlRoutes = {
  SkinView.routeName,
  RealtimeShotFeature.routeName,
  RealtimeSteamFeature.routeName,
  De1DebugView.routeName,
};

const _restingStates = {
  MachineState.idle,
  MachineState.schedIdle,
  MachineState.sleeping,
  MachineState.needsWater,
};

class TranslationReportGuard extends NavigatorObserver {
  TranslationReportGuard(Stream<De1Interface?> machine) {
    watch(machine);
  }

  final _allowed = ValueNotifier(false);
  final _pages = <PageRoute<dynamic>>[];
  StreamSubscription<bool>? _resting;
  bool _machineResting = false;

  ValueListenable<bool> get allowed => _allowed;

  void watch(Stream<De1Interface?> machine) {
    unawaited(_resting?.cancel());
    _setResting(false);
    _resting = machine
        .switchMap(
          (machine) => machine == null
              ? Stream.value(true)
              : machine.currentSnapshot
                    .map((s) => _restingStates.contains(s.state.state))
                    .startWith(false),
        )
        .listen(_setResting, onError: (_) => _setResting(false));
  }

  void dispose() {
    unawaited(_resting?.cancel());
    _allowed.dispose();
  }

  void _setResting(bool resting) {
    _machineResting = resting;
    _update();
  }

  void _update() {
    _allowed.value =
        _machineResting &&
        !_machineControlRoutes.contains(_pages.lastOrNull?.settings.name);
  }

  void _replace(Route<dynamic>? oldRoute, Route<dynamic>? newRoute) {
    final index = _pages.indexWhere((page) => identical(page, oldRoute));
    if (index >= 0) _pages.removeAt(index);
    if (newRoute is PageRoute) {
      _pages.insert(index >= 0 ? index : _pages.length, newRoute);
    }
    _update();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _replace(null, route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _replace(route, null);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _replace(route, null);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _replace(oldRoute, newRoute);
}
