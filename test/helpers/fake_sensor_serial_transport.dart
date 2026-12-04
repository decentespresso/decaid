import 'dart:async';
import 'dart:typed_data';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';

class FakeSensorSerialTransport implements SerialTransport {
  FakeSensorSerialTransport({
    this.id = 'fake-sensor-serial',
    this.name = 'Fake Sensor Serial',
  });

  @override
  final String id;

  @override
  final String name;

  StreamController<String> _read = StreamController<String>.broadcast();

  final List<String> writes = [];
  int connectCalls = 0;
  int disconnectCalls = 0;

  @override
  TransportType get transportType => TransportType.serial;

  @override
  Stream<ConnectionState> get connectionState =>
      Stream.value(ConnectionState.connected);

  @override
  Stream<String> get readStream => _read.stream;

  @override
  Stream<Uint8List> get rawStream => const Stream.empty();

  @override
  Future<void> connect() async {
    connectCalls++;
    if (_read.isClosed) {
      _read = StreamController<String>.broadcast();
    }
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
  }

  @override
  Future<void> writeCommand(String command) async {
    writes.add(command);
  }

  @override
  Future<void> writeHexCommand(Uint8List command) async {}

  void injectSerial(String chunk) => _read.add(chunk);

  void failSerial(Object error) => _read.addError(error);

  Future<void> closeSerial() => _read.close();

  @override
  Future<void> dispose() async {
    await _read.close();
  }
}
