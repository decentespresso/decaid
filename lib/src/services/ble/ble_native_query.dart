import 'package:universal_ble/universal_ble.dart';

abstract final class BleNativeQuery {
  static int _sequence = 0;

  static Future<BleConnectionState> connectionState(
    String deviceId, {
    Duration? timeout,
  }) => _run(
    (queueId) => UniversalBle.getConnectionState(
      deviceId,
      timeout: timeout,
      queueId: queueId,
    ),
  );

  static Future<bool> isScanning() =>
      _run((queueId) => UniversalBle.isScanning(queueId: queueId));

  static Future<List<BleDevice>> systemDevices() => _run(
    (queueId) =>
        UniversalBle.getSystemDevices(withServices: [], queueId: queueId),
  );

  static Future<AvailabilityState> availability() => _run(
    (queueId) => UniversalBle.getBluetoothAvailabilityState(queueId: queueId),
  );

  static Future<T> _run<T>(Future<T> Function(String queueId) query) async {
    final queueId = 'ble-native-query-${_sequence++}';
    try {
      return await query(queueId);
    } finally {
      UniversalBle.clearQueueWithError(
        queueId,
        error: UniversalBleException(
          code: UniversalBleErrorCode.operationCancelled,
          message: 'BLE query finished',
        ),
      );
    }
  }
}
