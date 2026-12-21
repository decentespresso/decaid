import 'package:flutter/foundation.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';

abstract class SerialGuardedWriteException implements Exception {
  const SerialGuardedWriteException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

class SerialGuardedWriteQueueFullException extends SerialGuardedWriteException {
  const SerialGuardedWriteQueueFullException([
    super.message = 'Serial guarded write queue is full',
  ]);
}

class SerialGuardedWriteCancelledException extends SerialGuardedWriteException {
  const SerialGuardedWriteCancelledException([
    super.message = 'Serial guarded write cancelled',
  ]);
}

class SerialWriteStalledException extends StateError {
  SerialWriteStalledException(super.message);
}

abstract class SerialTransport extends DataTransport {
  @override
  TransportType get transportType => TransportType.serial;

  Future<void> writeCommand(String command);
  Future<void> writeHexCommand(Uint8List command);
  Stream<String> get readStream;
  Stream<Uint8List> get rawStream;
}

abstract interface class GuardedSerialTransport implements SerialTransport {
  Future<void> writeCommandGuarded(
    String command, {
    required void Function() beforeDispatch,
  });
}
