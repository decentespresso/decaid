part of 'unified_de1.dart';

mixin ScaleCalibrationCapability on UnifiedDe1 {
  static const double _minCalibrationWeightGrams = 1.0;
  static const double _maxCalibrationWeightGrams = 10000.0;
  static const int _acceptanceReads = 5;
  static const Duration _acceptanceReadInterval = Duration(milliseconds: 50);

  Future<void> _calCommandQueue = Future<void>.value();

  Future<ScaleCalibrationState> getScaleCalibrationState() async {
    final raw = await readMmrInt(BengleMmr.scaleCalState);
    return ScaleCalibrationState.decode(raw);
  }

  Future<bool> startScaleCalibration(
    ScaleCalibrationCommand command, {
    double? weightGrams,
  }) {
    final run = _calCommandQueue.then(
      (_) => _startScaleCalibration(command, weightGrams: weightGrams),
    );
    _calCommandQueue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<bool> _startScaleCalibration(
    ScaleCalibrationCommand command, {
    double? weightGrams,
  }) async {
    final aborting = command == ScaleCalibrationCommand.abort;
    final before = await getScaleCalibrationState();
    if (before.isInProgress && !aborting) return false;
    if (command == ScaleCalibrationCommand.latch) {
      final weight = (weightGrams ?? 200.0).clamp(
        _minCalibrationWeightGrams,
        _maxCalibrationWeightGrams,
      );
      await writeMmrScaled(BengleMmr.scaleCalWeight, weight);
    }
    await writeMmrInt(BengleMmr.scaleCalCmd, command.wireValue);
    for (var read = 0; read < _acceptanceReads; read++) {
      if (read > 0) await Future<void>.delayed(_acceptanceReadInterval);
      final step = (await getScaleCalibrationState()).step;
      if (aborting ? step == ScaleCalibrationStep.idle : step != before.step) {
        return true;
      }
    }
    return false;
  }
}
