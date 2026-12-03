import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/remembered_device.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';

class _Port extends Fake implements SerialPort {
  _Port(this._path, this._metadata, this.address);

  final String _path;
  final _Metadata _metadata;
  @override
  final int address;

  @override
  String get name => _metadata.name ?? _path.split('/').last;

  @override
  String? get productName => _metadata.productName;

  @override
  int? get vendorId => _metadata.vid;

  @override
  int? get productId => _metadata.pid;

  @override
  String? get serialNumber => _metadata.serial;

  @override
  int? get interfaceNumber {
    if (_metadata.interfaceThrows) throw StateError('interface unavailable');
    return _metadata.interfaceNumber;
  }

  @override
  int get transport => _metadata.transport;

  @override
  bool isOpen = false;

  int openCount = 0;
  int writeCount = 0;
  int closeCount = 0;
  int disposeCount = 0;

  @override
  Future<bool> open({required int mode}) async {
    openCount++;
    if (_metadata.rejectOpen) return false;
    isOpen = true;
    return true;
  }

  @override
  Future<bool> close() async {
    closeCount++;
    isOpen = false;
    return true;
  }

  @override
  Future<int> write(Uint8List bytes, {int timeout = -1}) async {
    writeCount++;
    return bytes.length;
  }

  @override
  void dispose() {
    expect(isOpen, isFalse);
    disposeCount++;
  }
}

class _Metadata {
  const _Metadata({
    this.productName = 'Bengle',
    this.vid = 0x2e8a,
    this.pid = 0x000a,
    this.serial = 'ABC123',
    this.interfaceNumber,
    this.interfaceThrows = false,
    this.name,
    this.transport = SerialPortTransport.usb,
    this.rejectOpen = false,
  });

  final String? productName;
  final int? vid;
  final int? pid;
  final String? serial;
  final int? interfaceNumber;
  final bool interfaceThrows;
  final String? name;
  final int transport;
  final bool rejectOpen;
}

class _Harness {
  _Harness(this.metadataByPath) {
    service = SerialServiceDesktop(
      listPorts: () async => metadataByPath.keys.toList(),
      createPort: (path) {
        final port = _Port(path, metadataByPath[path]!, ports.length);
        ports.add(port);
        return port;
      },
      closePort: (address) async => ports[address].close(),
    );
  }

  final Map<String, _Metadata> metadataByPath;
  final ports = <_Port>[];
  late final SerialServiceDesktop service;

  Future<void> disposeAndCheck() async {
    await service.dispose();
    expect(ports.every((port) => port.disposeCount == 1), isTrue);
  }
}

Future<List<Device>> _scan(_Harness harness) async {
  await harness.service.scanForDevices();
  return harness.service.devices.first;
}

void main() {
  test(
    'classifies Bengle interfaces and explicitly ignores Microprint',
    () async {
      final harness = _Harness({
        '/dev/ttyACM-if00': const _Metadata(interfaceNumber: 0),
        '/dev/ttyACM-if02': const _Metadata(interfaceNumber: 2),
        '/dev/ttyACM-if04': const _Metadata(interfaceNumber: 4),
      });
      addTearDown(harness.service.dispose);
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);

      final devices = await _scan(harness);

      expect(
        records.any((record) => record.message.contains('Microprint')),
        isTrue,
      );
      expect(
        devices.where((d) => d.implementation == DeviceImplementation.bengle),
        hasLength(1),
      );
      expect(
        devices.where(
          (d) => d.implementation == DeviceImplementation.bengleDebugPort,
        ),
        hasLength(1),
      );
      expect(devices.map((d) => d.deviceId), {
        'usb-2e8a-a-ABC123',
        'usb-2e8a-a-ABC123-if02',
      });
      expect(harness.ports.where((p) => p.isOpen), isEmpty);
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    },
  );

  test('primary and tap remain valid controls', () async {
    final harness = _Harness({
      '/dev/ttyACM-if00': const _Metadata(interfaceNumber: 0),
      '/dev/ttyACM-if02': const _Metadata(interfaceNumber: 2),
    });
    addTearDown(harness.service.dispose);

    final devices = await _scan(harness);

    expect(
      devices.map((device) => device.implementation),
      containsAll([
        DeviceImplementation.bengle,
        DeviceImplementation.bengleDebugPort,
      ]),
    );
    expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
    expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
    await harness.disposeAndCheck();
  });

  test(
    'repeated scans and removal reconcile without auxiliary discovery',
    () async {
      final harness = _Harness({
        '/dev/ttyACM-if00': const _Metadata(interfaceNumber: 0),
        '/dev/ttyACM-if02': const _Metadata(interfaceNumber: 2),
        '/dev/ttyACM-if04': const _Metadata(interfaceNumber: 4),
      });
      addTearDown(harness.service.dispose);

      expect((await _scan(harness)).map((d) => d.deviceId), {
        'usb-2e8a-a-ABC123',
        'usb-2e8a-a-ABC123-if02',
      });
      expect((await _scan(harness)).map((d) => d.deviceId), {
        'usb-2e8a-a-ABC123',
        'usb-2e8a-a-ABC123-if02',
      });

      harness.metadataByPath.remove('/dev/ttyACM-if00');
      expect((await _scan(harness)).map((d) => d.deviceId), {
        'usb-2e8a-a-ABC123-if02',
      });

      harness.metadataByPath['/dev/ttyACM-if00'] = const _Metadata(
        interfaceNumber: 0,
      );
      expect((await _scan(harness)).map((d) => d.deviceId), {
        'usb-2e8a-a-ABC123',
        'usb-2e8a-a-ABC123-if02',
      });
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    },
  );

  test(
    'metadata order permutations preserve primary and tap identities',
    () async {
      for (final entries in [
        [
          const MapEntry('/dev/ttyACM-if00', _Metadata(interfaceNumber: 0)),
          const MapEntry('/dev/ttyACM-if02', _Metadata(interfaceNumber: 2)),
          const MapEntry('/dev/ttyACM-if04', _Metadata(interfaceNumber: 4)),
        ],
        [
          const MapEntry('/dev/ttyACM-if04', _Metadata(interfaceNumber: 4)),
          const MapEntry('/dev/ttyACM-if02', _Metadata(interfaceNumber: 2)),
          const MapEntry('/dev/ttyACM-if00', _Metadata(interfaceNumber: 0)),
        ],
      ]) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);
        final devices = await _scan(harness);
        expect(devices.map((d) => d.deviceId).toSet(), {
          'usb-2e8a-a-ABC123',
          'usb-2e8a-a-ABC123-if02',
        });
        await harness.disposeAndCheck();
      }
    },
  );

  test('Windows COM metadata follows the same Bengle classification', () async {
    final harness = _Harness({
      'COM7': const _Metadata(
        name: 'COM7',
        transport: SerialPortTransport.usb,
        interfaceNumber: 0,
      ),
      'COM8': const _Metadata(
        name: 'COM8',
        transport: SerialPortTransport.usb,
        interfaceNumber: 2,
      ),
      'COM9': const _Metadata(
        name: 'COM9',
        transport: SerialPortTransport.usb,
        interfaceNumber: 4,
      ),
    });
    addTearDown(harness.service.dispose);

    final devices = await _scan(harness);
    expect(devices.map((d) => d.deviceId).toSet(), {
      'usb-2e8a-a-ABC123',
      'usb-2e8a-a-ABC123-if02',
    });
    expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
    expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
    await harness.disposeAndCheck();
  });

  test(
    'known unsupported and invalid tap interfaces never allocate transport',
    () async {
      final harness = _Harness({
        '/dev/ttyACM-if02-wrong-pid': const _Metadata(
          interfaceNumber: 2,
          pid: 0x1234,
        ),
        '/dev/ttyACM-if02-missing-vid': const _Metadata(
          interfaceNumber: 2,
          vid: null,
        ),
        '/dev/ttyACM-if02-missing-pid': const _Metadata(
          interfaceNumber: 2,
          pid: null,
        ),
        '/dev/ttyACM-if04': const _Metadata(interfaceNumber: 4),
        '/dev/ttyACM-if05': const _Metadata(interfaceNumber: 5),
      });
      addTearDown(harness.service.dispose);

      expect(await _scan(harness), isEmpty);
      expect(harness.ports, hasLength(5));
      expect(harness.ports.every((p) => p.disposeCount == 1), isTrue);
      expect(harness.ports.every((p) => p.openCount == 0), isTrue);
      expect(harness.ports.every((p) => p.writeCount == 0), isTrue);

      expect(await _scan(harness), isEmpty);
      expect(harness.ports, hasLength(10));
      expect(harness.ports.every((p) => p.disposeCount == 1), isTrue);
      expect(harness.ports.every((p) => p.openCount == 0), isTrue);
      expect(harness.ports.every((p) => p.writeCount == 0), isTrue);
      await harness.disposeAndCheck();
    },
  );

  test(
    'rejected same-ID generic ports do not hide a later healthy DE1',
    () async {
      final harness = _Harness({
        '/dev/ttyUSB0': const _Metadata(
          productName: 'Generic Serial',
          vid: 0x2e8a,
          pid: 0x000a,
          serial: null,
          rejectOpen: true,
        ),
        '/dev/ttyUSB1': const _Metadata(
          productName: 'DE1',
          vid: 0x2e8a,
          pid: 0x000a,
          serial: null,
        ),
      });
      addTearDown(harness.service.dispose);

      expect(await _scan(harness), isEmpty);
      final firstProbePorts = harness.ports
          .where((port) => port._path == '/dev/ttyUSB0' && port.openCount > 0)
          .toList();
      expect(firstProbePorts, hasLength(1));
      expect(firstProbePorts.single.openCount, 1);
      expect(firstProbePorts.single.disposeCount, 1);

      expect((await _scan(harness)).map((device) => device.implementation), [
        DeviceImplementation.unifiedDe1,
      ]);
      final secondOwner = harness.service.transportForPath('/dev/ttyUSB1');
      expect(secondOwner, isNotNull);
      expect(
        harness.ports
            .where((port) => port._path == '/dev/ttyUSB1')
            .every((port) => port.openCount == 0),
        isTrue,
      );

      expect((await _scan(harness)).map((device) => device.implementation), [
        DeviceImplementation.unifiedDe1,
      ]);
      expect(
        harness.service.transportForPath('/dev/ttyUSB1'),
        same(secondOwner),
      );
      expect(firstProbePorts.single.disposeCount, 1);
      expect(
        harness.ports
            .where((port) => port._path == '/dev/ttyUSB0' && port.openCount > 0)
            .single
            .openCount,
        1,
      );
      await harness.disposeAndCheck();
    },
  );

  test(
    'DE1, HDS, and non-Bengle shared-Pico controls retain discovery paths',
    () async {
      final harness = _Harness({
        '/dev/ttyACM-de1': const _Metadata(productName: 'DE1', serial: 'DE1'),
        '/dev/ttyACM-hds': const _Metadata(
          productName: 'Half Decent Scale',
          serial: 'HDS',
        ),
        '/dev/not-a-candidate': const _Metadata(
          productName: 'Other device',
          serial: 'OTHER',
          name: 'other-port',
        ),
      });
      addTearDown(harness.service.dispose);

      final devices = await _scan(harness);
      expect(
        devices.map((device) => device.implementation),
        containsAll([
          DeviceImplementation.unifiedDe1,
          DeviceImplementation.hdsSerial,
        ]),
      );
      expect(
        devices.where(
          (device) => device.implementation == DeviceImplementation.bengle,
        ),
        isEmpty,
      );
      await harness.disposeAndCheck();
    },
  );

  test(
    'remembered compatible tty alias quick-connects through cu owner',
    () async {
      for (final entries in [
        [
          const MapEntry(
            '/dev/cu.Bengle',
            _Metadata(interfaceNumber: 0, rejectOpen: true),
          ),
          const MapEntry(
            '/dev/tty.Bengle',
            _Metadata(interfaceNumber: 0, rejectOpen: true),
          ),
        ],
        [
          const MapEntry('/dev/cu.Bengle', _Metadata(rejectOpen: true)),
          const MapEntry(
            '/dev/tty.Bengle',
            _Metadata(interfaceNumber: 0, rejectOpen: true),
          ),
        ],
      ]) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);

        final device = await harness.service.tryQuickConnect(
          RememberedDevice(
            id: 'serial-tty.Bengle',
            name: 'Bengle',
            type: DeviceType.machine,
            implementation: DeviceImplementation.bengle,
            transportType: TransportType.serial,
          ),
        );

        expect(device, isNull);
        expect(
          harness.ports
              .where((port) => port._path == '/dev/cu.Bengle')
              .fold(0, (total, port) => total + port.openCount),
          1,
        );
        expect(
          harness.ports
              .where((port) => port._path == '/dev/tty.Bengle')
              .fold(0, (total, port) => total + port.openCount),
          0,
        );
        expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
        await harness.disposeAndCheck();
      }
    },
  );

  test('remembered Microprint aliases cannot quick-connect', () async {
    for (final entries in [
      [
        const MapEntry('/dev/cu.Microprint', _Metadata(interfaceNumber: 4)),
        const MapEntry('/dev/tty.Microprint', _Metadata(interfaceNumber: 4)),
      ],
      [
        const MapEntry('/dev/tty.Microprint', _Metadata(interfaceNumber: 4)),
        const MapEntry('/dev/cu.Microprint', _Metadata(interfaceNumber: 4)),
      ],
    ]) {
      final harness = _Harness(Map.fromEntries(entries));
      addTearDown(harness.service.dispose);

      for (final rememberedId in [
        'usb-2e8a-a-ABC123-if04',
        'serial-cu.Microprint',
        'serial-tty.Microprint',
      ]) {
        final device = await harness.service.tryQuickConnect(
          RememberedDevice(
            id: rememberedId,
            name: 'Bengle',
            type: DeviceType.machine,
            implementation: DeviceImplementation.bengle,
            transportType: TransportType.serial,
          ),
        );

        expect(device, isNull, reason: '$entries $rememberedId');
      }
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.isOpen), isEmpty);
      await harness.disposeAndCheck();
    }
  });

  test('conflicting alias legacy IDs keep own primary path but reject Microprint', () async {
    for (final entries in [
      [
        const MapEntry(
          '/dev/cu.Bengle',
          _Metadata(interfaceNumber: 4, rejectOpen: true),
        ),
        const MapEntry(
          '/dev/tty.Bengle',
          _Metadata(interfaceNumber: 0, rejectOpen: true),
        ),
      ],
      [
        const MapEntry(
          '/dev/cu.Bengle',
          _Metadata(interfaceNumber: 0, rejectOpen: true),
        ),
        const MapEntry(
          '/dev/tty.Bengle',
          _Metadata(interfaceNumber: 4, rejectOpen: true),
        ),
      ],
    ]) {
      for (final rememberedId in ['serial-cu.Bengle', 'serial-tty.Bengle']) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);
        final device = await harness.service.tryQuickConnect(
          RememberedDevice(
            id: rememberedId,
            name: 'Bengle',
            type: DeviceType.machine,
            implementation: DeviceImplementation.bengle,
            transportType: TransportType.serial,
          ),
        );
        expect(device, isNull, reason: rememberedId);
        final primaryPath = entries
            .firstWhere((entry) => entry.value.interfaceNumber == 0)
            .key;
        final microprintPath = entries
            .firstWhere((entry) => entry.value.interfaceNumber == 4)
            .key;
        final primaryOpenCount = harness.ports
            .where((port) => port._path == primaryPath)
            .fold(0, (total, port) => total + port.openCount);
        final microprintOpenCount = harness.ports
            .where((port) => port._path == microprintPath)
            .fold(0, (total, port) => total + port.openCount);
        final isPrimaryAlias = rememberedId.startsWith(
          'serial-${primaryPath.split('/').last.split('.').first}.',
        );
        expect(
          primaryOpenCount > 0,
          isPrimaryAlias,
          reason:
              '$entries $rememberedId primary=$primaryOpenCount microprint=$microprintOpenCount',
        );
        expect(
          microprintOpenCount,
          0,
          reason:
              '$entries $rememberedId primary=$primaryOpenCount microprint=$microprintOpenCount',
        );
        expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
        await harness.disposeAndCheck();
      }
    }
  });

  test(
    'a later known primary replaces an idle tracked ambiguous owner',
    () async {
      final harness = _Harness({
        '/dev/ttyUSB-unknown': const _Metadata(
          serial: 'MIXED',
          interfaceNumber: null,
        ),
      });
      addTearDown(harness.service.dispose);
      final emissions = <List<Device>>[];
      final subscription = harness.service.devices.listen(emissions.add);
      addTearDown(subscription.cancel);

      final first = (await _scan(harness)).single;
      final oldOwner = harness.ports.singleWhere(
        (port) => port.disposeCount == 0,
      );
      harness.metadataByPath['/dev/ttyUSB-primary'] = const _Metadata(
        serial: 'MIXED',
        interfaceNumber: 0,
      );

      await harness.service.reconcileForTesting();
      final devices = await harness.service.devices.first;
      final replacement = devices.single;

      expect(replacement, isNot(same(first)));
      expect(replacement.deviceId, first.deviceId);
      expect(oldOwner.disposeCount, 1);
      expect(
        harness.ports.where(
          (port) =>
              port._path == '/dev/ttyUSB-primary' && port.disposeCount == 0,
        ),
        hasLength(1),
      );
      expect(emissions, hasLength(3));
      expect(emissions.last.single, same(replacement));

      await harness.service.reconcileForTesting();
      expect(emissions, hasLength(3));
      expect(await harness.service.devices.first, [same(replacement)]);
      expect(oldOwner.disposeCount, 1);
      expect(
        harness.ports.where(
          (port) =>
              port._path == '/dev/ttyUSB-primary' && port.disposeCount == 0,
        ),
        hasLength(1),
      );
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    },
  );

  test('missing-product conflicting aliases keep auxiliary off the physical cu path', () async {
    for (final entries in [
      [
        const MapEntry(
          '/dev/cu.usbmodemBengle',
          _Metadata(
            productName: null,
            vid: null,
            pid: null,
            serial: null,
            interfaceNumber: 4,
          ),
        ),
        const MapEntry(
          '/dev/tty.usbmodemBengle',
          _Metadata(vid: null, pid: null, serial: null, interfaceNumber: 0),
        ),
      ],
      [
        const MapEntry(
          '/dev/tty.usbmodemBengle',
          _Metadata(vid: null, pid: null, serial: null, interfaceNumber: 0),
        ),
        const MapEntry(
          '/dev/cu.usbmodemBengle',
          _Metadata(
            productName: null,
            vid: null,
            pid: null,
            serial: null,
            interfaceNumber: 4,
          ),
        ),
      ],
      [
        const MapEntry(
          '/dev/cu.usbmodemBengle',
          _Metadata(productName: null, interfaceNumber: 2),
        ),
        const MapEntry(
          '/dev/tty.usbmodemBengle',
          _Metadata(interfaceNumber: 0),
        ),
      ],
      [
        const MapEntry('/dev/cu.usbmodemBengle', _Metadata(interfaceNumber: 0)),
        const MapEntry(
          '/dev/tty.usbmodemBengle',
          _Metadata(productName: null, interfaceNumber: 4),
        ),
      ],
      [
        const MapEntry(
          '/dev/tty.usbmodemBengle',
          _Metadata(productName: null, interfaceNumber: 4),
        ),
        const MapEntry('/dev/cu.usbmodemBengle', _Metadata(interfaceNumber: 0)),
      ],
    ]) {
      final harness = _Harness(Map.fromEntries(entries));
      addTearDown(harness.service.dispose);
      final primaryPath = entries
          .firstWhere((entry) => entry.value.interfaceNumber == 0)
          .key;
      final auxiliaryPath = entries
          .firstWhere((entry) => entry.value.interfaceNumber != 0)
          .key;

      final devices = await _scan(harness);

      final missingUsbIdentity = entries.first.value.vid == null;
      final expectedDeviceId = missingUsbIdentity
          ? 'serial-${primaryPath.split('/').last}'
          : 'usb-2e8a-a-ABC123';
      expect(devices.map((device) => device.deviceId), [expectedDeviceId]);
      expect(
        harness.service.transportForPath(primaryPath)?.id,
        expectedDeviceId,
      );
      expect(harness.service.transportForPath(auxiliaryPath), isNull);
      expect(harness.ports, hasLength(3));
      expect(
        harness.ports
            .where((port) => port._path == auxiliaryPath)
            .fold(0, (total, port) => total + port.openCount),
        0,
      );
      expect(
        harness.ports
            .where((port) => port._path == auxiliaryPath)
            .fold(0, (total, port) => total + port.writeCount),
        0,
      );
      expect(
        harness.ports
            .where((port) => port._path == auxiliaryPath)
            .every((port) => port.disposeCount == 1),
        isTrue,
      );
      expect(harness.ports.where((port) => port.openCount > 0), isEmpty);
      expect(harness.ports.where((port) => port.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    }
  });

  test(
    'missing-product conflicting aliases keep remembered cu ids off auxiliary',
    () async {
      for (final entries in [
        [
          const MapEntry(
            '/dev/cu.usbmodemBengle',
            _Metadata(
              productName: null,
              vid: null,
              pid: null,
              serial: null,
              interfaceNumber: 4,
              rejectOpen: true,
            ),
          ),
          const MapEntry(
            '/dev/tty.usbmodemBengle',
            _Metadata(
              vid: null,
              pid: null,
              serial: null,
              interfaceNumber: 0,
              rejectOpen: true,
            ),
          ),
        ],
        [
          const MapEntry(
            '/dev/tty.usbmodemBengle',
            _Metadata(
              vid: null,
              pid: null,
              serial: null,
              interfaceNumber: 0,
              rejectOpen: true,
            ),
          ),
          const MapEntry(
            '/dev/cu.usbmodemBengle',
            _Metadata(
              productName: null,
              vid: null,
              pid: null,
              serial: null,
              interfaceNumber: 4,
              rejectOpen: true,
            ),
          ),
        ],
        [
          const MapEntry(
            '/dev/cu.usbmodemBengle',
            _Metadata(interfaceNumber: 0, rejectOpen: true),
          ),
          const MapEntry(
            '/dev/tty.usbmodemBengle',
            _Metadata(productName: null, interfaceNumber: 4, rejectOpen: true),
          ),
        ],
      ]) {
        final primaryPath = entries
            .firstWhere((entry) => entry.value.interfaceNumber == 0)
            .key;
        for (final rememberedId in [
          'usb-2e8a-a-ABC123',
          'serial-cu.usbmodemBengle',
          'serial-tty.usbmodemBengle',
        ]) {
          final harness = _Harness(Map.fromEntries(entries));
          addTearDown(harness.service.dispose);

          final device = await harness.service.tryQuickConnect(
            RememberedDevice(
              id: rememberedId,
              name: 'Bengle',
              type: DeviceType.machine,
              implementation: DeviceImplementation.bengle,
              transportType: TransportType.serial,
            ),
          );

          expect(device, isNull);
          final auxiliaryPath = entries
              .firstWhere((entry) => entry.value.interfaceNumber != 0)
              .key;
          final primaryOpens = harness.ports
              .where((port) => port._path == primaryPath)
              .fold(0, (total, port) => total + port.openCount);
          final auxiliaryOpens = harness.ports
              .where((port) => port._path == auxiliaryPath)
              .fold(0, (total, port) => total + port.openCount);
          final auxiliaryWrites = harness.ports
              .where((port) => port._path == auxiliaryPath)
              .fold(0, (total, port) => total + port.writeCount);
          final primaryAlias = 'serial-${primaryPath.split('/').last}';
          final missingUsbIdentity = entries.first.value.vid == null;
          final expectedPrimaryOpen = missingUsbIdentity
              ? rememberedId == primaryAlias
                    ? 1
                    : 0
              : rememberedId == 'usb-2e8a-a-ABC123' ||
                    rememberedId == primaryAlias
              ? 1
              : 0;
          expect(primaryOpens, expectedPrimaryOpen, reason: rememberedId);
          expect(auxiliaryOpens, 0, reason: rememberedId);
          expect(auxiliaryWrites, 0, reason: rememberedId);
          expect(
            harness.service.transportForPath(auxiliaryPath),
            isNull,
            reason: rememberedId,
          );
          expect(
            harness.ports,
            hasLength(expectedPrimaryOpen == 1 ? 3 : 2),
            reason: rememberedId,
          );
          expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
          await harness.disposeAndCheck();
        }
      }
    },
  );

  test(
    'known tty primary with ambiguous cu keeps the cu endpoint owner',
    () async {
      for (final entries in [
        [
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 0)),
          const MapEntry('/dev/cu.Bengle', _Metadata()),
        ],
        [
          const MapEntry('/dev/cu.Bengle', _Metadata()),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 0)),
        ],
      ]) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);
        final records = <LogRecord>[];
        final subscription = Logger.root.onRecord.listen(records.add);
        addTearDown(subscription.cancel);

        final devices = await _scan(harness);

        expect(devices, hasLength(1));
        expect(devices.single.implementation, DeviceImplementation.bengle);
        expect(
          records.where((record) => record.message.contains('ambiguous')),
          isEmpty,
        );
        final owners = harness.ports
            .where((port) => port.disposeCount == 0)
            .toList();
        expect(owners, hasLength(1));
        expect(owners.single._path, '/dev/cu.Bengle');
        await harness.disposeAndCheck();
      }
    },
  );

  test('cross-scan compatible aliases retain the tracked cu owner', () async {
    final harness = _Harness({
      '/dev/cu.Bengle': const _Metadata(interfaceNumber: null),
    });
    addTearDown(harness.service.dispose);
    final emissions = <List<Device>>[];
    final subscription = harness.service.devices.listen(emissions.add);
    addTearDown(subscription.cancel);

    final first = (await _scan(harness)).single;
    expect(harness.service.transportForPath('/dev/cu.Bengle'), isNotNull);

    harness.metadataByPath['/dev/tty.Bengle'] = const _Metadata(
      interfaceNumber: 0,
    );
    await harness.service.reconcileForTesting();

    expect(await harness.service.devices.first, [same(first)]);
    expect(harness.service.transportForPath('/dev/cu.Bengle'), isNotNull);
    expect(harness.service.transportForPath('/dev/tty.Bengle'), isNull);
    expect(
      harness.ports
          .where((port) => port._path == '/dev/tty.Bengle')
          .every((port) => port.disposeCount == 1),
      isTrue,
    );
    expect(emissions, hasLength(2));

    await harness.service.reconcileForTesting();
    expect(await harness.service.devices.first, [same(first)]);
    expect(emissions, hasLength(2));
    expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
    expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
    await harness.disposeAndCheck();
  });

  test(
    'conflicting Bengle aliases preserve independent primary and tap roles',
    () async {
      for (final entries in [
        [
          const MapEntry('/dev/cu.Bengle', _Metadata(interfaceNumber: 4)),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 0)),
        ],
        [
          const MapEntry('/dev/cu.Bengle', _Metadata(interfaceNumber: 0)),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 4)),
        ],
        [
          const MapEntry('/dev/cu.Bengle', _Metadata(interfaceNumber: 2)),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 0)),
        ],
        [
          const MapEntry('/dev/cu.Bengle', _Metadata(interfaceNumber: 0)),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 2)),
        ],
      ]) {
        for (final batch in [entries, entries.reversed.toList()]) {
          final harness = _Harness(Map.fromEntries(batch));
          addTearDown(harness.service.dispose);
          final records = <LogRecord>[];
          final subscription = Logger.root.onRecord.listen(records.add);
          addTearDown(subscription.cancel);

          final devices = await _scan(harness);
          final primaryPath = batch
              .firstWhere((entry) => entry.value.interfaceNumber == 0)
              .key;
          final tapEntries = batch
              .where((entry) => entry.value.interfaceNumber == 2)
              .toList();
          final tapPath = tapEntries.isEmpty ? null : tapEntries.single.key;
          final microprintEntries = batch
              .where((entry) => entry.value.interfaceNumber == 4)
              .toList();
          final microprintPath = microprintEntries.isEmpty
              ? null
              : microprintEntries.single.key;

          final expected = <String, DeviceImplementation>{
            'usb-2e8a-a-ABC123': DeviceImplementation.bengle,
            if (tapPath != null)
              'usb-2e8a-a-ABC123-if02': DeviceImplementation.bengleDebugPort,
          };
          expect({
            for (final device in devices)
              device.deviceId: device.implementation,
          }, expected);
          expect(
            records.any((record) => record.message.contains('conflict')),
            isTrue,
          );
          expect(
            harness.service.transportForPath(primaryPath)?.id,
            'usb-2e8a-a-ABC123',
          );
          if (tapPath != null) {
            expect(
              harness.service.transportForPath(tapPath)?.id,
              'usb-2e8a-a-ABC123-if02',
            );
          }
          if (microprintPath != null) {
            expect(harness.service.transportForPath(microprintPath), isNull);
          }
          expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
          expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);

          final stableDevices = await _scan(harness);
          expect(
            stableDevices.map((device) => device.deviceId).toSet(),
            expected.keys.toSet(),
          );
          expect(
            harness.service.transportForPath(primaryPath)?.id,
            'usb-2e8a-a-ABC123',
          );
          if (tapPath != null) {
            expect(
              harness.service.transportForPath(tapPath)?.id,
              'usb-2e8a-a-ABC123-if02',
            );
          }
          await harness.disposeAndCheck();
        }
      }
    },
  );

  test(
    'partial Bengle aliases reject invalid tap metadata during scan',
    () async {
      final harness = _Harness({
        '/dev/cu.Bengle': const _Metadata(
          vid: null,
          pid: 0x000a,
          interfaceNumber: 2,
        ),
        '/dev/tty.Bengle': const _Metadata(pid: 0x1234, interfaceNumber: null),
      });
      addTearDown(harness.service.dispose);

      expect(await _scan(harness), isEmpty);
      expect(harness.ports, hasLength(2));
      expect(harness.ports.every((port) => port.disposeCount == 1), isTrue);
      expect(harness.ports.every((port) => port.openCount == 0), isTrue);
      expect(harness.ports.every((port) => port.writeCount == 0), isTrue);
      await harness.disposeAndCheck();
    },
  );

  test(
    'partial Bengle aliases preserve valid tap metadata during scan',
    () async {
      final harness = _Harness({
        '/dev/cu.Bengle': const _Metadata(
          vid: null,
          pid: 0x000a,
          interfaceNumber: 2,
        ),
        '/dev/tty.Bengle': const _Metadata(interfaceNumber: null),
      });
      addTearDown(harness.service.dispose);

      final devices = await _scan(harness);

      expect(devices, hasLength(1));
      expect(
        devices.single.implementation,
        DeviceImplementation.bengleDebugPort,
      );
      expect(devices.single.deviceId, 'usb-2e8a-a-ABC123-if02');
      expect(
        harness.ports
            .where((port) => port.disposeCount == 0)
            .map((port) => port._path),
        ['/dev/cu.Bengle'],
      );
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    },
  );

  test(
    'partial Bengle aliases preserve Microprint metadata during scan',
    () async {
      for (final entries in [
        [
          const MapEntry(
            '/dev/cu.Bengle',
            _Metadata(vid: null, pid: 0x000a, interfaceNumber: 4),
          ),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: null)),
        ],
        [
          const MapEntry(
            '/dev/cu.Bengle',
            _Metadata(productName: null, interfaceNumber: null),
          ),
          const MapEntry('/dev/tty.Bengle', _Metadata(interfaceNumber: 4)),
        ],
      ]) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);

        final devices = await _scan(harness);

        expect(devices, isEmpty);
        expect(harness.ports, hasLength(2));
        expect(harness.ports.every((port) => port.disposeCount == 1), isTrue);
        expect(harness.ports.every((port) => port.openCount == 0), isTrue);
        expect(harness.ports.every((port) => port.writeCount == 0), isTrue);
        await harness.disposeAndCheck();
      }
    },
  );

  test(
    'partial Bengle aliases cannot quick-connect through legacy IDs',
    () async {
      for (final entries in [
        [
          const MapEntry(
            '/dev/cu.Bengle',
            _Metadata(
              vid: null,
              pid: 0x000a,
              interfaceNumber: 4,
              rejectOpen: true,
            ),
          ),
          const MapEntry(
            '/dev/tty.Bengle',
            _Metadata(interfaceNumber: null, rejectOpen: true),
          ),
        ],
        [
          const MapEntry(
            '/dev/cu.Bengle',
            _Metadata(productName: null, rejectOpen: true),
          ),
          const MapEntry(
            '/dev/tty.Bengle',
            _Metadata(interfaceNumber: 4, rejectOpen: true),
          ),
        ],
      ]) {
        final harness = _Harness(Map.fromEntries(entries));
        addTearDown(harness.service.dispose);

        final device = await harness.service.tryQuickConnect(
          RememberedDevice(
            id: 'serial-cu.Bengle',
            name: 'Bengle',
            type: DeviceType.machine,
            implementation: DeviceImplementation.bengle,
            transportType: TransportType.serial,
          ),
        );

        expect(device, isNull);
        expect(harness.ports, hasLength(2));
        expect(harness.ports.every((port) => port.disposeCount == 1), isTrue);
        expect(harness.ports.every((port) => port.openCount == 0), isTrue);
        expect(harness.ports.every((port) => port.writeCount == 0), isTrue);
        await harness.disposeAndCheck();
      }
    },
  );

  test(
    'ambiguous metadata remains stable with primary, tap, and Microprint',
    () async {
      for (final ambiguous in [
        const _Metadata(interfaceNumber: null),
        const _Metadata(interfaceNumber: -1),
        const _Metadata(interfaceThrows: true),
      ]) {
        for (final entries in [
          [
            MapEntry('/dev/ttyACM-ambiguous', ambiguous),
            const MapEntry(
              '/dev/ttyACM-primary',
              _Metadata(interfaceNumber: 0),
            ),
            const MapEntry('/dev/ttyACM-tap', _Metadata(interfaceNumber: 2)),
            const MapEntry(
              '/dev/ttyACM-microprint',
              _Metadata(interfaceNumber: 4),
            ),
          ],
          [
            const MapEntry(
              '/dev/ttyACM-primary',
              _Metadata(interfaceNumber: 0),
            ),
            MapEntry('/dev/ttyACM-ambiguous', ambiguous),
            const MapEntry('/dev/ttyACM-tap', _Metadata(interfaceNumber: 2)),
            const MapEntry(
              '/dev/ttyACM-microprint',
              _Metadata(interfaceNumber: 4),
            ),
          ],
        ]) {
          final harness = _Harness(Map.fromEntries(entries));
          addTearDown(harness.service.dispose);

          final devices = await _scan(harness);

          expect(devices.map((device) => device.implementation).toSet(), {
            DeviceImplementation.bengle,
            DeviceImplementation.bengleDebugPort,
          });
          expect(
            harness.ports
                .where((port) => port.disposeCount == 0)
                .map((port) => port._path)
                .toSet(),
            {'/dev/ttyACM-primary', '/dev/ttyACM-tap'},
          );
          await harness.disposeAndCheck();
        }
      }
    },
  );

  test(
    'unknown interface metadata falls back and logs each ambiguity',
    () async {
      final harness = _Harness({
        '/dev/ttyACM-unknown': const _Metadata(serial: 'UNKNOWN'),
        '/dev/ttyACM-negative': const _Metadata(
          serial: 'NEGATIVE',
          interfaceNumber: -1,
        ),
        '/dev/ttyACM-throws': const _Metadata(
          serial: 'THROWS',
          interfaceThrows: true,
        ),
      });
      addTearDown(harness.service.dispose);
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);

      final devices = await _scan(harness);

      expect(
        devices.where((d) => d.implementation == DeviceImplementation.bengle),
        hasLength(3),
      );
      expect(
        records.where((record) => record.message.contains('ambiguous')),
        hasLength(3),
      );
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
    },
  );
}
