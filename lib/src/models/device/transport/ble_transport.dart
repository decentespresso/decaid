import 'dart:typed_data';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';

class BleGuardedWriteCancelledException implements Exception {
  const BleGuardedWriteCancelledException(this.reason);

  final String reason;

  @override
  String toString() => 'BleGuardedWriteCancelledException: $reason';
}

abstract class BLETransport extends DataTransport {
  @override
  TransportType get transportType => TransportType.ble;

  String get rawName => name;

  Future<List<String>> discoverServices();

  /// Characteristic UUIDs present on [serviceUUID], as discovered on this
  /// connection.
  ///
  /// Exists so a caller can check a characteristic is really there BEFORE
  /// subscribing to it. Subscribing blind is not a benign no-op: the CCCD write
  /// against a characteristic the peripheral never registered stalls the
  /// command queue, which is why optional characteristics were previously
  /// serial-only.
  ///
  /// Defaults to empty — a transport that cannot enumerate characteristics
  /// reports none, so callers fail CLOSED and simply skip the optional
  /// subscribe rather than risking the stall.
  Future<List<String>> discoverCharacteristics(String serviceUUID) async =>
      const [];

  Future<ConnectionState> getConnectionState();

  Future<void> disconnectConfirmed() => Future.error(
    UnsupportedError('Transport does not support confirmed BLE teardown'),
  );

  Future<void> unsubscribe(String serviceUUID, String characteristicUUID) =>
      Future.error(UnsupportedError('Transport does not support unsubscribe'));

  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  );

  Future<void> resetSubscription(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) => subscribe(serviceUUID, characteristicUUID, callback);

  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  });

  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  });

  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) => Future.error(
    UnsupportedError('Transport does not support guarded BLE writes'),
  );

  Future<void> setTransportPriority(bool prioritized);
}
