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

  test('remembered Microprint aliases cannot quick-connect', () async {
    final harness = _Harness({
      '/dev/cu.Microprint': const _Metadata(),
      '/dev/tty.Microprint': const _Metadata(interfaceNumber: 4),
    });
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

      expect(device, isNull, reason: rememberedId);
    }
    expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
    expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
    expect(harness.ports.where((p) => p.isOpen), isEmpty);
    await harness.disposeAndCheck();
  });

  test(
    'known interface wins over unknown metadata sharing one stable ID',
    () async {
      final harness = _Harness({
        '/dev/ttyUSB-unknown': const _Metadata(
          serial: 'MIXED',
          interfaceNumber: null,
        ),
        '/dev/ttyUSB-primary': const _Metadata(
          serial: 'MIXED',
          interfaceNumber: 0,
        ),
      });
      addTearDown(harness.service.dispose);

      final devices = await _scan(harness);
      expect(devices, hasLength(1));
      expect(devices.single.implementation, DeviceImplementation.bengle);
      expect(devices.single.deviceId, 'usb-2e8a-a-MIXED');
      expect(
        harness.ports
            .where((port) => port.disposeCount == 0)
            .map((port) => port._path),
        ['/dev/ttyUSB-primary'],
      );
      expect(harness.ports.where((p) => p.openCount > 0), isEmpty);
      expect(harness.ports.where((p) => p.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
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
      expect(harness.ports.where((port) => port.openCount > 0), isEmpty);
      expect(harness.ports.where((port) => port.writeCount > 0), isEmpty);
      await harness.disposeAndCheck();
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
