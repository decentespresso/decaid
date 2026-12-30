import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/charging_logic.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:rxdart/rxdart.dart';

class BatteryController {
  final De1Controller _de1Controller;
  final SettingsController _settingsController;
  final Battery _battery = Battery();
  final Logger _log = Logger("Battery");

  late Timer _checkTimer;
  bool _wasCharging = false;
  bool _released = false;

  bool? _lastAppliedCharge;
  DateTime? _lastChargeWrite;

  final BehaviorSubject<ChargingState> _stateSubject =
      BehaviorSubject<ChargingState>();

  Stream<ChargingState> get chargingState => _stateSubject.stream;
  ChargingState? get currentChargingState => _stateSubject.valueOrNull;

  BatteryController({
    required this._de1Controller,
    required this._settingsController,
  }) {
    _checkTimer = Timer.periodic(const Duration(seconds: 60), (_) => _tick());
    _tick();
  }

  Future<void> _tick() async {
    try {
      if (_de1Controller.connectedDe1OrNull == null) {
        _log.fine('No machine connected, skipping USB charger mode update');
        _lastAppliedCharge = null;
        return;
      }

      final batteryPercent = await _battery.batteryLevel;
      final now = DateTime.now();

      final chargingMode = _settingsController.chargingMode;
      final nightModeEnabled = _settingsController.nightModeEnabled;

      NightModeConfig? nightConfig;
      if (nightModeEnabled) {
        nightConfig = NightModeConfig(
          sleepTimeMinutes: _settingsController.nightModeSleepTime,
          morningTimeMinutes: _settingsController.nightModeMorningTime,
        );
      }

      final decision = decide(
        batteryPercent: batteryPercent,
        currentTime: now,
        chargingMode: chargingMode,
        nightModeConfig: nightConfig,
        wasCharging: _wasCharging,
      );

      _wasCharging = decision.shouldCharge;

      _log.fine(
        'Battery: $batteryPercent%, '
        'phase: ${decision.nightPhase.name}, '
        'charge: ${decision.shouldCharge}, '
        'reason: ${decision.reason}',
      );

      if (_released) return;

      if (shouldWriteChargerMode(
        shouldCharge: decision.shouldCharge,
        lastApplied: _lastAppliedCharge,
        now: now,
        lastWrite: _lastChargeWrite,
      )) {
        _log.info(
          'Battery $batteryPercent%, '
          'sending USB charger ${decision.shouldCharge ? 'ON' : 'OFF'} '
          '(reason: ${decision.reason}, phase: ${decision.nightPhase.name})',
        );
        try {
          await _de1Controller.runDeviceWrite(
            (device) => device.setUsbChargerMode(decision.shouldCharge),
          );
          _lastAppliedCharge = decision.shouldCharge;
          _lastChargeWrite = now;
        } catch (e) {
          _log.warning('Failed to set USB charger mode', e);
        }
      }

      _stateSubject.add(
        ChargingState(
          mode: chargingMode,
          nightModeEnabled: nightModeEnabled,
          currentPhase: decision.nightPhase,
          batteryPercent: batteryPercent,
          usbChargerOn: decision.shouldCharge,
          isEmergency: decision.reason == 'emergency',
        ),
      );
    } catch (e, st) {
      _log.warning('Battery check failed', e, st);
    }
  }

  Future<void> releaseCharger({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (_released) return;
    _released = true;
    _checkTimer.cancel();
    if (_de1Controller.connectedDe1OrNull == null) return;
    _log.info('App exiting, sending USB charger ON');
    try {
      await _de1Controller
          .runDeviceWrite((device) => device.setUsbChargerMode(true))
          .timeout(timeout);
    } catch (e) {
      _log.warning('Failed to turn USB charger on at exit', e);
    }
  }

  void dispose() {
    _checkTimer.cancel();
    _stateSubject.close();
  }
}
