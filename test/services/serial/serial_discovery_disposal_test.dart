import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';
import 'package:reaprime/src/services/telemetry/telemetry_service.dart';

import '../../helpers/fake_time.dart';

class _RecordingTelemetry implements TelemetryService {
  final Map<String, Object> customKeys = {};

  @override
  Future<void> initialize() async {}

  @override
  Future<void> recordError(
    Object error,
    StackTrace? stackTrace, {
    bool fatal = false,
  }) async {}

  @override
  Future<void> log(String message) async {}

  @override
  Future<void> setCustomKey(String key, Object value) async {
    customKeys[key] = value;
  }

  @override
  Future<void> setConsentEnabled(bool enabled) async {}

  @override
  Future<void> recordTrace(String name, Map<String, int> metrics) async {}

  @override
  String getLogBuffer() => '';
}

class _Port extends Fake implements SerialPort {
  _Port(
    this.name,
    String productName,
    this.address, {
    this.interfaceNumberValue,
    this.serialNumberValue,
    this.events,
  }) : productNameValue = productName;

  @override
  final String name;
  final String productNameValue;
  Object? productNameFailure;
  @override
  String get productName {
    final failure = productNameFailure;
    if (failure != null) throw failure;
    return productNameValue;
  }

  @override
  final int address;
  @override
  int get transport => SerialPortTransport.native;
  @override
  int get vendorId => 0x2e8a;
  @override
  int get productId => 0x000a;
  @override
  String get serialNumber => serialNumberValue ?? 'owner';
  final int? interfaceNumberValue;
  final String? serialNumberValue;
  final List<String>? events;
  @override
  int? get interfaceNumber => interfaceNumberValue;
  bool _isOpen = false;
  Object? isOpenFailure;
  Object? disposeFailure;
  bool failDisposeOnce = false;
  bool freed = false;
  int disposeAttempts = 0;
  int disposeCount = 0;
  int openCount = 0;
  Completer<bool>? openCompleter;

  @override
  bool get isOpen {
    final failure = isOpenFailure;
    if (failure != null) throw failure;
    return _isOpen;
  }

  set isOpen(bool value) => _isOpen = value;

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
    disposeAttempts++;
    expect(isOpen, isFalse);
    expect(freed, isFalse);
    events?.add('dispose:$name:$address');
    final failure = disposeFailure;
    if (failure != null) throw failure;
    if (failDisposeOnce) {
      failDisposeOnce = false;
      throw StateError('dispose failed once');
    }
    disposeCount++;
    freed = true;
  }
}

void main() {
  test(
    'public rescans republish the filtered inventory after discovery latches',
    () async {
      final time = FakeTime();
      const ownerPath = '/dev/disposal-only-owner';
      const siblingPath = '/dev/healthy-discovered-sibling';
      final paths = <String>[ownerPath, siblingPath];
      final ports = <_Port>[];
      var listCalls = 0;
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      List<LogRecord> nativeDiagnostics() => records
          .where(
            (record) =>
                record.loggerName == 'Serial service' &&
                record.level >= Level.SEVERE &&
                identical(record.error, failure),
          )
          .toList();
      final service = SerialServiceDesktop(
        listPorts: () async {
          listCalls++;
          return paths;
        },
        createPort: (name) {
          final port = _Port(
            name,
            'DE1',
            ports.length,
            serialNumberValue: name,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      final controller = DeviceController([service]);
      final telemetry = _RecordingTelemetry();
      controller.telemetryService = telemetry;
      addTearDown(() async {
        controller.dispose();
        for (final port in ports) {
          port.disposeFailure = null;
        }
        await service.dispose();
        await subscription.cancel();
        Logger.root.level = previousLevel;
      });

      await time.run(() async {
        await controller.initialize();
        final initialScan = controller.scanForDevices();
        await time.elapse(const Duration(milliseconds: 200));
        await initialScan;
      });

      final sibling = controller.devices.singleWhere(
        (device) => device.deviceId == 'usb-2e8a-a-$siblingPath',
      );
      final siblingTransport = service.transportForPath(siblingPath);
      final ownerTransport = service.transportForPath(ownerPath);
      final ownerPort = ports.singleWhere(
        (port) => port.name == ownerPath && !port.freed,
      );
      ownerPort.disposeFailure = failure;
      paths.remove(ownerPath);
      final listedAfterInitialScan = listCalls;
      Future<void> explicitScan() async {
        await time.run(() async {
          final scan = controller.scanForDevices();
          await time.elapse(const Duration(milliseconds: 200));
          await scan;
        });
      }

      await explicitScan();
      expect(service.discoveryAvailable, isFalse);
      expect(controller.devices, [sibling]);
      expect(controller.devices.single, same(sibling));
      expect(service.transportForPath(ownerPath), same(ownerTransport));
      expect(service.transportForPath(siblingPath), same(siblingTransport));
      expect(ownerPort.disposeAttempts, 1);
      expect(ownerPort.freed, isFalse);
      final latchedDiagnostic = nativeDiagnostics().single;

      final countersAfterLatch = ports
          .map((port) => port.disposeAttempts)
          .toList();
      Future<void> expectLatchedRescan() async {
        await explicitScan();
        expect(controller.devices, [sibling]);
        expect(controller.devices.single, same(sibling));
        expect(service.transportForPath(ownerPath), same(ownerTransport));
        expect(service.transportForPath(siblingPath), same(siblingTransport));
        expect(listCalls, listedAfterInitialScan + 1);
        expect(ports.map((port) => port.disposeAttempts), countersAfterLatch);
        expect(nativeDiagnostics(), [same(latchedDiagnostic)]);
      }

      await expectLatchedRescan();
      await expectLatchedRescan();
    },
  );

  test('preserves healthy detected siblings when another detection disables discovery', () async {
    const healthyPath = '/dev/healthy-sibling';
    const failingPath = '/dev/failing-sibling';
    final ports = <_Port>[];
    final detectionCalls = <String, int>{};
    final failure = ArgumentError(
      "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
    );
    final service = SerialServiceDesktop(
      listPorts: () async => [healthyPath, failingPath],
      createPort: (name) {
        final call = (detectionCalls[name] ?? 0) + 1;
        detectionCalls[name] = call;
        if (name == failingPath && call > 1) throw failure;
        final port = _Port(name, 'DE1', ports.length, serialNumberValue: name);
        ports.add(port);
        return port;
      },
      closePort: (address) async {
        ports[address].isOpen = false;
        return true;
      },
      guardNativeSerialFailures: true,
    );
    addTearDown(() async {
      await service.dispose();
    });

    await service.scanForDevices();

    expect(service.discoveryAvailable, isFalse);
    expect(await service.devices.first, hasLength(1));
    expect(service.transportForPath(healthyPath), isNotNull);
    expect(service.transportForPath(failingPath), isNull);
    expect(ports.where((port) => !port.freed), hasLength(1));
  });

  test('publishes after orphan retry removes owner before permanent enumeration failure', () async {
    const path = '/dev/orphan-publish';
    final ports = <String>[path];
    final created = <_Port>[];
    var listCalls = 0;
    final failure = ArgumentError(
      "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
    );
    final service = SerialServiceDesktop(
      listPorts: () async {
        listCalls++;
        if (listCalls == 1) return ports;
        throw failure;
      },
      createPort: (name) {
        final port = _Port(name, 'DE1', created.length);
        created.add(port);
        return port;
      },
      closePort: (address) async {
        created[address].isOpen = false;
        return true;
      },
      guardNativeSerialFailures: true,
    );
    addTearDown(() async {
      for (final port in created) {
        port.disposeFailure = null;
      }
      await service.dispose();
    });

    await service.scanForDevices();
    expect(await service.devices.first, hasLength(1));
    final transport = service.transportForPath(path)!;
    final transportPort = created[1];
    transportPort.disposeFailure = failure;
    await expectLater(transport.dispose(), throwsA(same(failure)));
    transportPort.disposeFailure = null;

    await service.scanForDevices();

    expect(service.discoveryAvailable, isFalse);
    expect(service.transportForPath(path), isNull);
    expect(await service.devices.first, isEmpty);
    expect(transportPort.freed, isTrue);
    expect(listCalls, 2);
  });

  test('publishes after vanished device is reaped before permanent metadata failure', () async {
    const vanishedPath = '/dev/vanished-device';
    const failingPath = '/dev/metadata-failure';
    final paths = <String>[vanishedPath];
    final created = <_Port>[];
    final failure = ArgumentError(
      "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
    );
    final service = SerialServiceDesktop(
      listPorts: () async => paths,
      createPort: (name) {
        final port = _Port(name, 'DE1', created.length);
        if (name == failingPath) port.productNameFailure = failure;
        created.add(port);
        return port;
      },
      closePort: (address) async {
        created[address].isOpen = false;
        return true;
      },
      guardNativeSerialFailures: true,
    );
    addTearDown(() async {
      for (final port in created) {
        port.productNameFailure = null;
      }
      await service.dispose();
    });

    await service.scanForDevices();
    expect(await service.devices.first, hasLength(1));
    paths
      ..clear()
      ..add(failingPath);

    await service.scanForDevices();

    expect(service.discoveryAvailable, isFalse);
    expect(service.transportForPath(vanishedPath), isNull);
    expect(await service.devices.first, isEmpty);
    expect(
      created.where((port) => port.name == vanishedPath),
      everyElement(predicate<_Port>((port) => port.freed)),
    );
  });

  test(
    'permanent native reservation failure disables tracked reconciliation',
    () async {
      const path = '/dev/tracked-role';
      final interfaceByPath = <String, int?>{path: 0};
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => interfaceByPath.keys.toList(),
        createPort: (name) {
          final port = _Port(
            name,
            'Bengle',
            ports.length,
            interfaceNumberValue: interfaceByPath[name],
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        for (final port in ports) {
          port.isOpenFailure = null;
        }
        await service.dispose();
      });

      await service.scanForDevices();
      final original = ports.singleWhere((port) => !port.freed);
      interfaceByPath[path] = 2;
      original.isOpenFailure = failure;

      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(service.transportForPath(path), isNotNull);
      expect(original.freed, isFalse);
      expect(original.disposeAttempts, isZero);
      expect(ports, hasLength(3));
      expect(await service.devices.first, isEmpty);
    },
  );

  for (final guarded in [true, false]) {
    test(
      '${guarded ? 'guarded transient' : 'unguarded permanent'} reservation failure '
      'is thrown by an explicit scan',
      () async {
        const path = '/dev/reservation-failure';
        final interfaceByPath = <String, int?>{path: 0};
        final ports = <_Port>[];
        final failure = guarded
            ? StateError('reservation failed')
            : ArgumentError(
                "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
              );
        final service = SerialServiceDesktop(
          listPorts: () async => interfaceByPath.keys.toList(),
          createPort: (name) {
            final port = _Port(
              name,
              'Bengle',
              ports.length,
              interfaceNumberValue: interfaceByPath[name],
            );
            ports.add(port);
            return port;
          },
          closePort: (address) async {
            ports[address].isOpen = false;
            return true;
          },
          guardNativeSerialFailures: guarded,
        );
        addTearDown(() async {
          for (final port in ports) {
            port.isOpenFailure = null;
          }
          await service.dispose();
        });

        await service.scanForDevices();
        final original = ports.singleWhere((port) => !port.freed);
        final originalTransport = service.transportForPath(path);
        interfaceByPath[path] = 2;
        original.isOpenFailure = failure;

        await expectLater(service.scanForDevices(), throwsA(same(failure)));

        expect(service.discoveryAvailable, isTrue);
        expect(service.transportForPath(path), same(originalTransport));
        expect(original.disposeAttempts, isZero);
      },
    );
  }

  test(
    'coalesced periodic and explicit scans contain reservation failure once',
    () async {
      final time = FakeTime();
      const path = '/dev/coalesced-reservation';
      final interfaceByPath = <String, int?>{path: 0};
      final ports = <_Port>[];
      final gate = Completer<List<String>>();
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_open': dlsym(sp_open): symbol not found",
      );
      final records = <LogRecord>[];
      final previousLevel = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      late SerialServiceDesktop service;
      var listed = 0;
      try {
        await time.run(() async {
          service = SerialServiceDesktop(
            reconcileInterval: const Duration(seconds: 1),
            listPorts: () async {
              listed++;
              if (listed == 3) return gate.future;
              return interfaceByPath.keys.toList();
            },
            createPort: (name) {
              final port = _Port(
                name,
                'Bengle',
                ports.length,
                interfaceNumberValue: interfaceByPath[name],
              );
              ports.add(port);
              return port;
            },
            closePort: (address) async {
              ports[address].isOpen = false;
              return true;
            },
            guardNativeSerialFailures: true,
          );
          await service.initialize();
          await service.scanForDevices();
          final original = ports.singleWhere((port) => !port.freed);
          final originalTransport = service.transportForPath(path);
          interfaceByPath[path] = 2;
          original.isOpenFailure = failure;

          await time.elapse(const Duration(seconds: 1));
          final first = service.scanForDevices();
          final second = service.scanForDevices();
          gate.complete(interfaceByPath.keys.toList());
          await Future.wait<void>([first, second]);

          expect(service.discoveryAvailable, isFalse);
          expect(time.pendingTimers, isEmpty);
          expect(listed, 3);
          expect(service.transportForPath(path), same(originalTransport));
          expect(original.disposeAttempts, isZero);
          expect(await service.devices.first, isEmpty);
        });
      } finally {
        await subscription.cancel();
        Logger.root.level = previousLevel;
      }

      final severe = records
          .where(
            (record) =>
                record.loggerName == 'Serial service' &&
                record.level >= Level.SEVERE &&
                identical(record.error, failure),
          )
          .toList();
      expect(severe, hasLength(1));
      expect(
        severe.single.stackTrace.toString(),
        contains('serial_discovery_disposal_test.dart'),
      );
      for (final port in ports) {
        port.isOpenFailure = null;
      }
      await service.dispose();
    },
  );

  test(
    'permanent native disposal failure disables explicit scans without retries',
    () async {
      const path = '/dev/disposal-failure';
      final paths = <String>[path];
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => paths,
        createPort: (name) {
          final port = _Port(name, 'DE1', ports.length);
          ports.add(port);
          if (ports.length == 2) port.disposeFailure = failure;
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        ports[1].disposeFailure = null;
        await service.dispose();
      });

      await service.scanForDevices();
      final originalTransport = service.transportForPath(path);
      paths.clear();
      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(ports, hasLength(2));
      expect(ports[1].freed, isFalse);
      expect(service.transportForPath(path), same(originalTransport));
      expect(ports[1].disposeAttempts, 1);
      expect(ports[1].disposeCount, isZero);
      expect(await service.devices.first, isEmpty);
      await service.scanForDevices();
      expect(ports, hasLength(2));
      expect(ports[1].disposeAttempts, 1);
      expect(ports[1].disposeCount, isZero);
    },
  );

  test(
    'permanent native orphan retry failure disables subsequent scans',
    () async {
      const path = '/dev/orphan-disposal';
      const siblingPath = '/dev/orphan-sibling';
      final paths = <String>[path, siblingPath];
      final ports = <_Port>[];
      var listed = 0;
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async {
          listed++;
          return paths;
        },
        createPort: (name) {
          final port = _Port(
            name,
            'DE1',
            ports.length,
            serialNumberValue: name,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        for (final port in ports) {
          port.disposeFailure = null;
        }
        await service.dispose();
      });

      await service.scanForDevices();
      final originalTransport = service.transportForPath(path);
      final siblingTransport = service.transportForPath(siblingPath);
      final transportPort = ports.singleWhere(
        (port) => port.name == path && !port.freed,
      );
      transportPort.failDisposeOnce = true;
      paths.remove(path);
      await service.scanForDevices();
      transportPort.disposeFailure = failure;

      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(listed, 2);
      expect(service.transportForPath(path), same(originalTransport));
      expect(service.transportForPath(siblingPath), same(siblingTransport));
      expect(transportPort.disposeAttempts, 2);
      expect(transportPort.freed, isFalse);
      expect(await service.devices.first, hasLength(1));
      expect(await service.devices.first, contains(isNotNull));
      await service.scanForDevices();
      expect(listed, 2);
      expect(transportPort.disposeAttempts, 2);
    },
  );

  test(
    'permanent native role disposal failure disables tracked reconciliation',
    () async {
      const path = '/dev/role-disposal';
      final interfaceByPath = <String, int?>{path: 0};
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => interfaceByPath.keys.toList(),
        createPort: (name) {
          final port = _Port(
            name,
            'Bengle',
            ports.length,
            interfaceNumberValue: interfaceByPath[name],
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        for (final port in ports) {
          port.disposeFailure = null;
        }
        await service.dispose();
      });

      await service.scanForDevices();
      final original = ports[1];
      final originalTransport = service.transportForPath(path);
      interfaceByPath[path] = 2;
      original.disposeFailure = failure;

      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(service.transportForPath(path), same(originalTransport));
      expect(original.freed, isFalse);
      expect(original.disposeAttempts, 1);
      expect(await service.devices.first, isEmpty);
    },
  );

  test(
    'permanent native replacement disposal failure stops candidate work',
    () async {
      const path = '/dev/replace-failure';
      const replacementPath = '/dev/replace-failure-primary';
      final metadataByPath = <String, String>{path: 'Bengle'};
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => metadataByPath.keys.toList(),
        createPort: (name) {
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
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        for (final port in ports) {
          port.disposeFailure = null;
        }
        await service.dispose();
      });

      await service.scanForDevices();
      final original = ports[1];
      final originalTransport = service.transportForPath(path);
      original.disposeFailure = failure;
      metadataByPath[replacementPath] = 'Bengle';

      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(service.transportForPath(path), same(originalTransport));
      expect(service.transportForPath(replacementPath), isNull);
      expect(original.freed, isFalse);
      expect(original.disposeAttempts, 1);
      expect(await service.devices.first, isEmpty);
      await service.scanForDevices();
      expect(service.transportForPath(replacementPath), isNull);
      expect(original.disposeAttempts, 1);
    },
  );

  test(
    'permanent orphan retry excludes retained owner but keeps healthy sibling',
    () async {
      const path = '/dev/orphan-replacement';
      const replacementPath = '/dev/orphan-replacement-primary';
      const siblingPath = '/dev/orphan-healthy-sibling';
      final metadataByPath = <String, String>{path: 'Bengle'};
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => metadataByPath.keys.toList(),
        createPort: (name) {
          final product = metadataByPath[name]!;
          final port = _Port(
            name,
            product,
            ports.length,
            interfaceNumberValue: name.endsWith('primary') ? 0 : null,
            serialNumberValue: name == replacementPath ? path : name,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(() async {
        for (final port in ports) {
          port.disposeFailure = null;
        }
        await service.dispose();
      });

      await service.scanForDevices();
      final originalTransport = service.transportForPath(path);
      final original = ports.singleWhere(
        (port) => port.name == path && !port.freed,
      );
      original.failDisposeOnce = true;
      metadataByPath[replacementPath] = 'Bengle';
      metadataByPath[siblingPath] = 'DE1';

      await service.scanForDevices();
      final siblingTransport = service.transportForPath(siblingPath);
      original.disposeFailure = failure;

      await service.scanForDevices();

      expect(service.discoveryAvailable, isFalse);
      expect(service.transportForPath(path), same(originalTransport));
      expect(service.transportForPath(siblingPath), same(siblingTransport));
      expect(siblingTransport, isNotNull);
      expect(original.freed, isFalse);
      expect(original.disposeAttempts, 2);
      expect(await service.devices.first, hasLength(1));
      await service.scanForDevices();
      expect(original.disposeAttempts, 2);
      expect(service.transportForPath(siblingPath), same(siblingTransport));
    },
  );

  test('transient disposal failures retain orphan retry behavior', () async {
    const path = '/dev/transient-disposal';
    final paths = <String>[path];
    final ports = <_Port>[];
    final service = SerialServiceDesktop(
      listPorts: () async => paths,
      createPort: (name) {
        final port = _Port(name, 'DE1', ports.length);
        ports.add(port);
        if (ports.length == 2) port.failDisposeOnce = true;
        return port;
      },
      closePort: (address) async {
        ports[address].isOpen = false;
        return true;
      },
      guardNativeSerialFailures: true,
    );
    addTearDown(service.dispose);

    await service.scanForDevices();
    paths.clear();
    await service.scanForDevices();

    expect(service.discoveryAvailable, isTrue);
    expect(service.transportForPath(path), isNotNull);
    await service.scanForDevices();

    expect(service.transportForPath(path), isNull);
    expect(ports[1].disposeAttempts, 2);
    expect(ports[1].disposeCount, 1);
    expect(await service.devices.first, isEmpty);
  });

  test(
    'unguarded disposal failure preserves non-macOS retry behavior',
    () async {
      const path = '/dev/unguarded-disposal';
      final paths = <String>[path];
      final ports = <_Port>[];
      final failure = ArgumentError(
        "Failed to lookup symbol 'sp_close': dlsym(sp_close): symbol not found",
      );
      final service = SerialServiceDesktop(
        listPorts: () async => paths,
        createPort: (name) {
          final port = _Port(name, 'DE1', ports.length);
          ports.add(port);
          if (ports.length == 2) port.disposeFailure = failure;
          return port;
        },
        closePort: (address) async {
          ports[address].isOpen = false;
          return true;
        },
        guardNativeSerialFailures: false,
      );
      addTearDown(() async {
        ports[1].disposeFailure = null;
        await service.dispose();
      });

      await service.scanForDevices();
      paths.clear();
      await service.scanForDevices();

      expect(service.discoveryAvailable, isTrue);
      expect(service.transportForPath(path), isNotNull);
      expect(ports[1].disposeAttempts, 1);
      await service.scanForDevices();
      expect(service.discoveryAvailable, isTrue);
      expect(ports, hasLength(2));
      expect(ports[1].disposeAttempts, 2);
    },
  );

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
