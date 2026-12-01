import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/models/device/device.dart' show ConnectionState;
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';

class _OwnedPort extends Fake implements SerialPort {
  @override
  bool isOpen = true;
  @override
  int get address => 1;
  @override
  String get name => 'test-port';
  int frees = 0;

  @override
  void dispose() {
    expect(isOpen, isFalse);
    frees++;
  }
}

void main() {
  test(
    'failed disposal retains ownership and can be retried exactly once',
    () async {
      final port = _OwnedPort();
      var attempts = 0;
      final transport = createDesktopSerialPortForTest(
        port,
        closePort: (_) async {
          if (++attempts == 1) return false;
          port.isOpen = false;
          return true;
        },
      );
      await expectLater(transport.dispose(), throwsStateError);
      expect(port.frees, 0);
      expect(port.isOpen, isTrue);
      await expectLater(transport.connect(), throwsStateError);
      await Future.wait([transport.dispose(), transport.dispose()]);
      expect(attempts, 2);
      expect(port.frees, 1);
    },
  );

  test('already-closed port needs no native close', () async {
    final port = _OwnedPort()..isOpen = false;
    final transport = createDesktopSerialPortForTest(
      port,
      closePort: (_) async => fail('unexpected native close'),
    );
    await transport.disconnect();
    await transport.dispose();
    expect(port.frees, 1);
  });

  final rxName = Platform.environment['SERIAL_TEST_RX'];
  final txName = Platform.environment['SERIAL_TEST_TX'];
  test(
    'failed close rejects reconnect until it can rebuild both workers',
    () async {
      final port = SerialPort(rxName!);
      final peer = SerialPort(txName!);
      var failClose = false;
      final transport = createDesktopSerialPortForTest(
        port,
        closePort: (address) async {
          if (failClose) return false;
          return SerialPort.fromAddress(address).close();
        },
      );
      try {
        expect(await peer.openReadWrite(), isTrue);
        await transport.connect();
        failClose = true;
        await expectLater(transport.disconnect(), throwsStateError);
        expect(port.isOpen, isTrue);
        expect(
          await transport.connectionState.first,
          ConnectionState.disconnecting,
        );
        await expectLater(transport.connect(), throwsStateError);
        await expectLater(transport.writeCommand('x'), throwsStateError);
        failClose = false;
        await transport.connect();
        expect(
          await transport.connectionState.first,
          ConnectionState.connected,
        );
        await transport.writeHexCommand(Uint8List.fromList([42]));
        expect(await peer.read(1, timeout: 2000), [42]);
        final received = transport.rawStream.first.timeout(
          const Duration(seconds: 2),
        );
        expect(await peer.write(Uint8List.fromList([43]), timeout: 500), 1);
        expect(await received, [43]);
      } finally {
        failClose = false;
        await transport.dispose();
        await peer.close();
        peer.dispose();
      }
    },
    skip: rxName == null || txName == null
        ? 'Requires an isolated serial loopback pair'
        : false,
  );
}
