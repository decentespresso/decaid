import 'device.dart';

abstract class Scale extends Device {
  Stream<ScaleSnapshot> get currentSnapshot;

  Future<void> tare();

  Future<void> sleepDisplay();

  Future<void> wakeDisplay();

  Future<void> startTimer() async {}
  Future<void> stopTimer() async {}
  Future<void> resetTimer() async {}
}

class ScaleOperationException implements Exception {
  final String message;
  final String code;

  const ScaleOperationException(this.message, {required this.code});

  @override
  String toString() => message;
}

abstract interface class TransportHandoffScale {
  Future<void> disconnectForHandoff();
}

abstract interface class ScaleSnapshotHandoff {
  void activateSnapshots();
}

abstract interface class DisconnectToSleepScale {
  bool get disconnectsToSleep;
}

abstract interface class MeasurementDiscontinuityScale {
  Stream<String> get measurementDiscontinuities;
}

abstract interface class TareRetryIntervalScale {
  Duration get tareRetryInterval;
}

class ScaleSnapshot {
  final DateTime timestamp;
  final double weight;
  final int? batteryLevel;
  final Duration? timerValue;
  final double? flow;

  ScaleSnapshot({
    required this.timestamp,
    required this.weight,
    required this.batteryLevel,
    this.timerValue,
    this.flow,
  });

  Map<String, dynamic> toJson() {
    return {
      'timestamp': timestamp.toIso8601String(),
      'weight': weight,
      'batteryLevel': batteryLevel,
      'timerValue': timerValue?.inMilliseconds,
      'flow': flow,
    };
  }
}
