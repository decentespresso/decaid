import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';

class _Port extends Fake implements SerialPort {
  _Port(
    this.name,
    this.productName,
    this.address, {
    this.interfaceNumberValue,
    this.events,
  });

  @override
  final String name;
  @override
  final String productName;
  @override
  final int address;
  @override
  int get transport => SerialPortTransport.native;
  @override
  int get vendorId => 0x2e8a;
  @override
  int get productId => 0x000a;
  @override
  String get serialNumber => 'owner';
  final int? interfaceNumberValue;
  final List<String>? events;
  @override
  int? get interfaceNumber => interfaceNumberValue;
  @override
  bool isOpen = false;
  bool freed = false;
  int disposeCount = 0;
  int openCount = 0;
  Completer<bool>? openCompleter;

  @override
  Future<bool> open({required int mode}) async {
    openCount++;
    final completer = openCompleter;
    if (completer != null && !await completer.future) return false;
    isOpen = true;
    return true;
  }

  @override
  Future<bool> close() async {
    isOpen = false;
    return true;
  }

  @override
  void dispose() {
    expect(isOpen, isFalse);
    expect(freed, isFalse);
    events?.add('dispose:$name:$address');
    disposeCount++;
    freed = true;
  }
}

void main() {
  test('defers idle replacement while native transport is open', () async {
    const path = '/dev/replace-owner';
    final metadataByPath = <String, String>{path: 'Bengle'};
    final ports = <_Port>[];
    final events = <String>[];
    final service = SerialServiceDesktop(
      listPorts: () async => metadataByPath.keys.toList(),
      createPort: (name) {
        final port = _Port(
          name,
          metadataByPath[name]!,
          ports.length,
          interfaceNumberValue: name.endsWith('primary') ? 0 : null,
          events: events,
        );
        ports.add(port);
        events.add('create:$name:${port.address}');
        return port;
      },
      closePort: (address) async {
        events.add('close:${ports[address].name}');
        ports[address].isOpen = false;
        return true;
      },
    );
    addTearDown(service.dispose);

    await service.scanForDevices();
    final original = ports.singleWhere((port) => !port.freed);
    original.isOpen = true;
    metadataByPath['/dev/replace-primary'] = 'Bengle';

    await service.scanForDevices();

    expect(original.freed, isFalse);
    expect(
      ports.where((port) => port.name == '/dev/replace-primary' && !port.freed),
      isEmpty,
    );

    original.isOpen = false;
    await service.scanForDevices();

    final replacement = ports.singleWhere(
      (port) => port.name == '/dev/replace-primary' && !port.freed,
    );
    expect(original.freed, isTrue);
    final oldDispose = events.indexOf('dispose:$path:${original.address}');
    final replacementCreate = events.lastIndexWhere(
      (event) => event == 'create:/dev/replace-primary:${replacement.address}',
    );
    expect(oldDispose, greaterThanOrEqualTo(0));
    expect(replacementCreate, greaterThanOrEqualTo(0));
    expect(oldDispose, lessThan(replacementCreate));
    expect(original.freed, isTrue);
    expect(original.disposeCount, 1);
    expect(replacement.freed, isFalse);
    expect(
      ports.where((port) => port.address == original.address),
      hasLength(1),
    );
  });

  test(
    'defers replacement during pending connect and retires late connect',
    () async {
      const path = '/dev/pending-owner';
      final metadataByPath = <String, String>{path: 'Bengle'};
      final ports = <_Port>[];
      var startPendingConnect = false;
      Future<void>? pendingConnect;
      late SerialTransport ownerTransport;
      final service = SerialServiceDesktop(
        listPorts: () async => metadataByPath.keys.toList(),
        createPort: (name) {
          if (startPendingConnect &&
              pendingConnect == null &&
              name == '/dev/pending-primary') {
            pendingConnect = ownerTransport.connect();
          }
          final port = _Port(
            name,
            metadataByPath[name]!,
            ports.length,
            interfaceNumberValue: name.endsWith('primary') ? 0 : null,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
      );
      addTearDown(service.dispose);

      await service.scanForDevices();
      final original = ports.singleWhere((port) => !port.freed);
      final openCompleter = Completer<bool>();
      original.openCompleter = openCompleter;
      ownerTransport = service.transportForPath(path)!;
      metadataByPath['/dev/pending-primary'] = 'Bengle';
      startPendingConnect = true;

      await service.scanForDevices();
      final transport = ownerTransport;

      expect(original.freed, isFalse);
      expect(
        ports.where(
          (port) => port.name == '/dev/pending-primary' && !port.freed,
        ),
        isEmpty,
      );

      openCompleter.complete(false);
      await expectLater(pendingConnect, throwsA(anything));
      await service.scanForDevices();

      final replacement = ports.singleWhere(
        (port) => port.name == '/dev/pending-primary' && !port.freed,
      );
      expect(original.freed, isTrue);
      final opensBeforeLateConnect = original.openCount;
      await expectLater(transport.connect(), throwsA(anything));
      expect(original.openCount, opensBeforeLateConnect);
      expect(replacement.freed, isFalse);
    },
  );

  test(
    'passive rediscovery follows successful vanished orphan disposal',
    () async {
      const path = '/dev/discovery-test';
      var paths = [path];
      var allowClose = false;
      final ports = <_Port>[];
      final closeAttempts = <int>[];
      final service = SerialServiceDesktop(
        listPorts: () async => paths,
        createPort: (name) {
          final port = _Port(name, 'DE1', ports.length);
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
      final original = ports.singleWhere((port) => !port.freed);
      original.isOpen = true;
      paths = [];
      await service.reconcileForTesting();
      expect(await service.devices.first, isEmpty);
      expect(original.freed, isFalse);
      expect(closeAttempts, [original.address]);

      allowClose = true;
      await service.reconcileForTesting();
      expect(original.freed, isTrue);
      expect(closeAttempts, [original.address, original.address]);

      paths = [path];
      await service.reconcileForTesting();
      await service.reconcileForTesting();

      expect(await service.devices.first, hasLength(1));
      expect(ports.where((port) => !port.freed), hasLength(1));
      expect(closeAttempts, hasLength(2));
    },
  );

  test(
    'self-disconnected discovered DE1 stays suppressed on passive scans',
    () async {
      const path = '/dev/self-disconnected';
      final ports = <_Port>[];
      final service = SerialServiceDesktop(
        listPorts: () async => [path],
        createPort: (name) {
          final port = _Port(name, 'DE1', ports.length);
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
      );
      addTearDown(service.dispose);

      await service.scanForDevices();
      final transport = service.transportForPath(path)!;
      await transport.disconnect();
      await service.reconcileForTesting();
      expect(await service.devices.first, isEmpty);
      final createdAfterDisconnect = ports.length;

      await service.reconcileForTesting();
      await service.reconcileForTesting();

      expect(await service.devices.first, isEmpty);
      expect(ports.length, greaterThan(createdAfterDisconnect));
      expect(ports.where((port) => !port.freed), isEmpty);
      expect(ports.where((port) => port.openCount > 0), isEmpty);
    },
  );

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
