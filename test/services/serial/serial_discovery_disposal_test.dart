import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';

class _Port extends Fake implements SerialPort {
  _Port(this.name, this.productName, this.address);

  @override
  final String name;
  @override
  final String productName;
  @override
  final int address;
  @override
  int get transport => SerialPortTransport.native;
  @override
  bool isOpen = false;
  bool freed = false;

  @override
  void dispose() {
    expect(isOpen, isFalse);
    expect(freed, isFalse);
    freed = true;
  }
}

void main() {
  for (final presentButExcluded in [false, true]) {
    final recovery = presentButExcluded ? 'excluded' : 'absent';
    test('scan retries retained owner when path is $recovery', () async {
      const path = '/dev/discovery-test';
      var paths = [path];
      var product = 'DE1';
      var allowClose = false;
      final ports = <_Port>[];
      final closeAttempts = <int>[];
      final service = SerialServiceDesktop(
        listPorts: () async => paths,
        createPort: (name) {
          final port = _Port(name, product, ports.length);
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          closeAttempts.add(address);
          if (!allowClose) return false;
          ports[address].isOpen = false;
          return true;
        },
      );
      addTearDown(() async {
        allowClose = true;
        await service.dispose();
      });

      await service.scanForDevices();
      expect(await service.devices.first, hasLength(1));
      final owner = ports.singleWhere((p) => !p.freed)..isOpen = true;

      paths = [];
      await service.scanForDevices();
      expect(await service.devices.first, isEmpty);
      expect(closeAttempts, [owner.address]);
      expect(owner.freed, isFalse);

      paths = [path];
      await service.scanForDevices();
      expect(await service.devices.first, isEmpty);
      expect(closeAttempts, List.filled(2, owner.address));
      expect(ports.where((p) => !p.freed), [owner]);

      allowClose = true;
      paths = presentButExcluded ? [path] : [];
      product = 'Not a candidate';
      await service.scanForDevices();
      expect(await service.devices.first, isEmpty);
      expect(closeAttempts, List.filled(3, owner.address));
      expect(ports.every((p) => p.freed), isTrue);

      paths = [path];
      product = 'DE1';
      await service.scanForDevices();
      expect(await service.devices.first, hasLength(1));
      expect(ports.singleWhere((p) => !p.freed), isNot(same(owner)));
      expect(closeAttempts, hasLength(3));
    });
  }
}
