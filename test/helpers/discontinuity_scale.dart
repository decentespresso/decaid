import 'dart:async';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';

import 'completing_cancel_stream.dart';

class _ReplayingStream<T> extends Stream<T> {
  _ReplayingStream(this._current, this._changes);

  final T Function() _current;
  final StreamController<T> _changes;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final replay = Stream<T>.multi((controller) {
      controller.add(_current());
      final changes = _changes.stream.listen(controller.add);
      controller.onCancel = () => unawaited(changes.cancel());
    });
    return CompletingCancelSubscription(
      replay.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      ),
    );
  }
}

class DiscontinuityScale implements Scale, MeasurementDiscontinuityScale {
  DiscontinuityScale(this.deviceId);

  @override
  final String deviceId;
  ConnectionState _state = ConnectionState.discovered;
  final _states = StreamController<ConnectionState>.broadcast();
  final _snapshots = StreamController<ScaleSnapshot>.broadcast();
  final _discontinuities = StreamController<String>.broadcast();
  bool disconnected = false;

  bool get discontinuitiesWatched => _discontinuities.hasListener;

  @override
  Stream<String> get measurementDiscontinuities => _discontinuities.stream;

  void announceDiscontinuity(String reason) => _discontinuities.add(reason);

  void _setState(ConnectionState state) {
    _state = state;
    _states.add(state);
  }

  @override
  String get name => deviceId;
  @override
  DeviceType get type => DeviceType.scale;
  @override
  DeviceImplementation get implementation => DeviceImplementation.unifiedDe1;
  @override
  TransportType get transportType => TransportType.unknown;
  @override
  Stream<ConnectionState> get connectionState =>
      _ReplayingStream(() => _state, _states);
  @override
  Stream<ScaleSnapshot> get currentSnapshot => _snapshots.stream;

  @override
  Future<void> onConnect() async => _setState(ConnectionState.connected);
  @override
  Future<void> disconnect() async {
    disconnected = true;
    _setState(ConnectionState.disconnected);
  }

  @override
  Future<void> tare() async {}
  @override
  Future<void> sleepDisplay() async {}
  @override
  Future<void> wakeDisplay() async {}
  @override
  Future<void> startTimer() async {}
  @override
  Future<void> stopTimer() async {}
  @override
  Future<void> resetTimer() async {}

  void emitAt(DateTime t, double weight) => _snapshots.add(
    ScaleSnapshot(timestamp: t, weight: weight, batteryLevel: 50),
  );
}
