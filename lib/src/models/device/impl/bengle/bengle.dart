import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:rxdart/rxdart.dart';

class Bengle extends UnifiedDe1
    with
        IntegratedScaleCapability,
        LedStripCapability,
        ScaleCalibrationCapability,
        CupWarmerCapability,
        WakeScheduleCapability,
        PuckEstimatorCapability,
        PistonPurgeDevice
    implements BengleInterface {
  Bengle({required super.transport});

  @override
  DeviceImplementation get implementation => DeviceImplementation.bengle;

  @override
  String get name => "Bengle";

  @override
  Future<void> setCupWarmerTemperature(double celsius) =>
      writeMmrScaled(BengleMmr.matSetPoint, celsius);

  @override
  Future<double> getCupWarmerTemperature() =>
      readMmrScaled(BengleMmr.matSetPoint);

  @override
  @protected
  Future<void> beforeFirmwareUpload() async {
    await Future.delayed(Duration(milliseconds: 500), () async {
      await requestState(MachineState.fwUpgrade);
    });
  }

  @override
  @protected
  Duration get firmwareUploadBatchPause {
    return switch (transportType) {
      TransportType.serial => const Duration(milliseconds: 20),
      _ => Duration.zero,
    };
  }

  final BehaviorSubject<double> _stopAtTempTarget =
      BehaviorSubject<double>.seeded(0.0);
  final BehaviorSubject<bool> _probeAttached = BehaviorSubject<bool>.seeded(
    false,
  );
  final PublishSubject<double> _probeTemperature = PublishSubject<double>();
  StreamSubscription<ByteData>? _probeSub;

  @override
  Stream<double> get stopAtTemperatureTarget => _stopAtTempTarget.stream;

  @override
  Stream<bool> get probeAttached => _probeAttached.stream;

  @override
  Stream<double> get probeTemperature => _probeTemperature.stream;

  @override
  Future<void> setStopAtTemperatureTarget(double celsius) async {
    final clamped = celsius.clamp(0.0, 85.0).toDouble();
    if (!_stopAtTempTarget.isClosed) {
      _stopAtTempTarget.add(clamped);
    }
    await writeMmrScaled(BengleSteamMmr.targetMilkTemp, clamped);
  }

  @override
  Future<double> getStopAtTemperatureTarget() async {
    final value = await readMmrScaled(BengleSteamMmr.targetMilkTemp);
    if (!_stopAtTempTarget.isClosed) {
      _stopAtTempTarget.add(value);
    }
    return value;
  }

  void _handleProbeSample(ByteData frame) {
    final sample = decodeBengleShotSample(frame);
    if (sample == null) return;
    final attached = sample.milkTemperature != 0;
    if (!_probeAttached.isClosed && attached != _probeAttached.value) {
      _probeAttached.add(attached);
    }
    if (attached && !_probeTemperature.isClosed) {
      _probeTemperature.add(sample.milkTemperature);
    }
  }

  @override
  Future<void> onConnect() async {
    final owner = Object();
    final connecting = connectSession(owner);
    await connecting;
    if (!identical(currentPistonPurgeSessionOwner, owner)) {
      throw const PistonPurgeSessionChangedException();
    }
    if (!isBengleModelValue(connectedModelValue)) {
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        throw const PistonPurgeSessionChangedException();
      }
      await dispose();
      throw DeviceIdentityMismatchException(
        expected: 'Bengle',
        actualModelValue: connectedModelValue,
      );
    }
    try {
      await enableBengleShotSample();
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        throw const PistonPurgeSessionChangedException();
      }
      // Optional: only firmware that registers the characteristic has it, and on
      // serial it is already subscribed at connect. A false here is normal, not
      // an error -- the puck-estimator sensor simply never registers.
      await enableEstimator();
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        throw const PistonPurgeSessionChangedException();
      }
      final previousProbeSub = _probeSub;
      final probeSub = notificationsFor(Endpoint.bengleShotSample)
          .listen(_handleProbeSample);
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        await probeSub.cancel();
        throw const PistonPurgeSessionChangedException();
      }
      _probeSub = probeSub;
      if (previousProbeSub != null) unawaited(previousProbeSub.cancel());
      await initIntegratedScale();
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        throw const PistonPurgeSessionChangedException();
      }
      await initLedStrip();
      if (!identical(currentPistonPurgeSessionOwner, owner)) {
        throw const PistonPurgeSessionChangedException();
      }
      markPistonPurgeReady(owner: owner);
    } catch (_) {
      invalidatePistonPurgeNegotiation(owner: owner);
      rethrow;
    }
  }

  @override
  Future<void> onDisconnect() async {
    await _probeSub?.cancel();
    _probeSub = null;
    await disposeLedStrip();
    await disposeIntegratedScale();
    if (!_stopAtTempTarget.isClosed) {
      await _stopAtTempTarget.close();
    }
    if (!_probeAttached.isClosed) {
      await _probeAttached.close();
    }
    if (!_probeTemperature.isClosed) {
      await _probeTemperature.close();
    }
    await super.onDisconnect();
  }
}
