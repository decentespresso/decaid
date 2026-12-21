import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/main.dart' as app;
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/remembered_device.dart';
import 'package:reaprime/src/models/device/scan_filter.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/services/serial/serial_service_desktop.dart';
import 'package:reaprime/src/services/telemetry/error_report_throttle.dart';
import 'package:reaprime/src/services/telemetry/log_buffer.dart';
import 'package:reaprime/src/services/telemetry/noop_telemetry_service.dart';
import 'package:reaprime/src/services/telemetry/telemetry_forwarder_filter.dart';

import '../../helpers/fake_time.dart';
import '../../helpers/mock_device_discovery_service.dart';
import '../../helpers/test_sensor.dart';

abstract final class _FfiDiagnostic {
  static ArgumentError loadFailure() => ArgumentError(
    'Failed to load dynamic library '
    "'/Applications/Decaid.app/Contents/Frameworks/libserialport.framework/"
    "libserialport': dlopen(/Applications/Decaid.app/Contents/Frameworks/"
    'libserialport.framework/libserialport, 0x0001): tried: '
    "'/Applications/Decaid.app/Contents/Frameworks/libserialport.framework/"
    "libserialport' (no such file)",
  );

  static ArgumentError symbolLookupFailure() => ArgumentError(
    "Failed to lookup symbol 'sp_list_ports': "
    'dlsym(0x363a1ba00, sp_list_ports): symbol not found',
  );

  static ArgumentError portLookupFailure() => ArgumentError(
    "Failed to lookup symbol 'sp_get_port_by_name': "
    'dlsym(0x363a1ba00, sp_get_port_by_name): symbol not found',
  );

  static ArgumentError transportLookupFailure() => ArgumentError(
    "Failed to lookup symbol 'sp_get_port_transport': "
    'dlsym(0x363a1ba00, sp_get_port_transport): symbol not found',
  );

  static ArgumentError openLookupFailure() => ArgumentError(
    "Failed to lookup symbol 'sp_open': "
    'dlsym(0x363a1ba00, sp_open): symbol not found',
  );

  static ArgumentError descriptionLookupFailure() => ArgumentError(
    "Failed to lookup symbol 'sp_get_port_description': "
    'dlsym(0x363a1ba00, sp_get_port_description): symbol not found',
  );
}

class _ScriptedPort extends Fake implements SerialPort {
  _ScriptedPort(
    this.path, {
    this.productNameValue = 'DE1',
    this.transportFailure,
    this.openFailure,
    this.descriptionFailure,
    this.manufacturerFailure,
    this.disposeFailure,
    this.leaveOpenOnOpenFailure = false,
    this.refuseOpen = false,
  });

  final String path;
  final String? productNameValue;
  final Object? transportFailure;
  final Object? openFailure;
  final Object? descriptionFailure;
  final Object? manufacturerFailure;
  final Object? disposeFailure;
  final bool leaveOpenOnOpenFailure;
  final bool refuseOpen;
  bool nativeIsOpen = false;
  int openCount = 0;
  int disposeCount = 0;

  @override
  String get name => path;

  @override
  int get transport {
    final failure = transportFailure;
    if (failure != null) throw failure;
    return SerialPortTransport.native;
  }

  @override
  String? get productName => productNameValue;

  @override
  int get vendorId => 0x2e8a;

  @override
  int get productId => 0x000a;

  @override
  String? get serialNumber => 'scripted';

  @override
  int? get interfaceNumber => null;

  @override
  int get address => 1;

  @override
  bool get isOpen => nativeIsOpen;

  @override
  String? get description {
    final failure = descriptionFailure;
    if (failure != null) throw failure;
    return 'scripted description';
  }

  @override
  String? get manufacturer {
    final failure = manufacturerFailure;
    if (failure != null) throw failure;
    return 'scripted manufacturer';
  }

  @override
  Future<bool> open({required int mode}) async {
    openCount++;
    if (refuseOpen) return false;
    final failure = openFailure;
    if (failure != null) {
      nativeIsOpen = leaveOpenOnOpenFailure;
      throw failure;
    }
    nativeIsOpen = true;
    return true;
  }

  @override
  Future<bool> close() async {
    nativeIsOpen = false;
    return true;
  }

  @override
  void dispose() {
    disposeCount++;
    final failure = disposeFailure;
    if (failure != null) throw failure;
  }
}

class _RecordingTelemetryService extends NoOpTelemetryService {
  final List<Object> errors = [];
  final List<StackTrace?> stacks = [];
  final List<bool> fatalFlags = [];

  @override
  Future<void> recordError(
    Object error,
    StackTrace? stackTrace, {
    bool fatal = false,
  }) async {
    errors.add(error);
    stacks.add(stackTrace);
    fatalFlags.add(fatal);
  }
}

class _HandledReportCapture {
  final LogBuffer _logBuffer = LogBuffer();
  final ErrorReportThrottle _throttle = ErrorReportThrottle();
  final _RecordingTelemetryService _telemetry = _RecordingTelemetryService();
  final List<LogRecord> records = [];
  StreamSubscription<LogRecord>? _subscription;

  void start() {
    _subscription = Logger.root.onRecord.listen((record) {
      records.add(record);
      forwardLogRecordToTelemetry(
        record,
        logBuffer: _logBuffer,
        throttle: _throttle,
        telemetry: _telemetry,
      );
    });
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
  }

  List<LogRecord> get serialRecords =>
      records.where((record) => record.loggerName == 'Serial service').toList();

  List<LogRecord> get severeSerialRecords =>
      serialRecords.where((record) => record.level >= Level.SEVERE).toList();

  List<Object> get reportedErrors => _telemetry.errors;
  List<StackTrace?> get reportedStacks => _telemetry.stacks;
  List<bool> get reportedFatalFlags => _telemetry.fatalFlags;
}

SerialServiceDesktop _serialService({
  required Future<List<String>> Function() listPorts,
  Duration reconcileInterval = const Duration(seconds: 8),
  bool guardNativeSerialFailures = true,
}) => SerialServiceDesktop(
  listPorts: listPorts,
  reconcileInterval: reconcileInterval,
  guardNativeSerialFailures: guardNativeSerialFailures,
);

class _FailingDiscoveryService implements DeviceDiscoveryService {
  @override
  Stream<List<Device>> get devices => const Stream<List<Device>>.empty();

  @override
  Future<void> initialize() async =>
      throw StateError('second discovery backend unavailable');

  @override
  Future<void> scanForDevices({ScanFilter? filter}) async {}

  @override
  void stopScan() {}

  @override
  Future<Device?> tryQuickConnect(RememberedDevice remembered) async => null;
}

const _rememberedSerialScale = RememberedDevice(
  id: 'hds-usb',
  name: 'Scale',
  type: DeviceType.scale,
  implementation: DeviceImplementation.hdsSerial,
  transportType: TransportType.serial,
);

const _rememberedLegacyScale = RememberedDevice(
  id: 'serial-cu.usbmodem-detect',
  name: 'Scale',
  type: DeviceType.scale,
  implementation: DeviceImplementation.hdsSerial,
  transportType: TransportType.serial,
);

void main() {
  late Level previousLevel;
  late _HandledReportCapture capture;

  setUp(() {
    previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    capture = _HandledReportCapture()..start();
  });

  tearDown(() async {
    await capture.stop();
    Logger.root.level = previousLevel;
  });

  test(
    'a confirmed load failure disables discovery instead of failing init',
    () async {
      var calls = 0;
      final service = _serialService(
        listPorts: () async {
          calls++;
          throw _FfiDiagnostic.loadFailure();
        },
      );
      addTearDown(service.dispose);

      await service.initialize();

      expect(calls, 1);
      expect(capture.severeSerialRecords, hasLength(1));

      await service.initialize();
      expect(calls, 1);
      expect(capture.severeSerialRecords, hasLength(1));
    },
  );

  test(
    'initial, explicit scan and quick-connect report the failure once',
    () async {
      var calls = 0;
      final service = _serialService(
        listPorts: () async {
          calls++;
          throw _FfiDiagnostic.symbolLookupFailure();
        },
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();
      await service.reconcileForTesting();
      final quickConnected = await service.tryQuickConnect(
        _rememberedSerialScale,
      );

      expect(quickConnected, isNull);
      expect(calls, 1);
      expect(capture.serialRecords, hasLength(1));
      expect(capture.reportedErrors, hasLength(1));
    },
  );

  test(
    'a periodic scan failure is contained, reported once and stops',
    () async {
      final time = FakeTime();
      var calls = 0;
      late SerialServiceDesktop service;

      await time.run(() async {
        service = _serialService(
          listPorts: () async {
            calls++;
            if (calls == 1) return <String>[];
            throw _FfiDiagnostic.loadFailure();
          },
        );
        await service.initialize();
        expect(calls, 1);

        await time.elapse(const Duration(seconds: 9));
        expect(calls, 2);

        await time.elapse(const Duration(seconds: 24));
      });
      addTearDown(service.dispose);

      expect(calls, 2);
      expect(capture.severeSerialRecords, hasLength(1));
      expect(capture.reportedErrors, hasLength(1));
    },
  );

  test(
    'transient enumeration failures keep retrying and never disable',
    () async {
      final time = FakeTime();
      var calls = 0;
      const failure = SerialPortError('Input/output error', 5);
      late SerialServiceDesktop service;

      await time.run(() async {
        service = _serialService(
          listPorts: () async {
            calls++;
            if (calls == 2 || calls == 3) throw failure;
            return <String>[];
          },
        );
        await service.initialize();
        await time.elapse(const Duration(seconds: 9));
        await time.elapse(const Duration(seconds: 9));
        await time.elapse(const Duration(seconds: 9));
      });
      addTearDown(service.dispose);

      expect(calls, 4);
      expect(capture.severeSerialRecords, hasLength(2));
      expect(
        capture.severeSerialRecords.map((record) => record.error),
        everyElement(same(failure)),
      );
      expect(capture.reportedErrors.single, same(failure));
      expect(capture.reportedFatalFlags.single, isFalse);
    },
  );

  test(
    'a transient failure at init keeps the existing startup contract',
    () async {
      var calls = 0;
      final service = _serialService(
        listPorts: () async {
          calls++;
          if (calls == 1) {
            throw const SerialPortError('Device not configured', 6);
          }
          return <String>[];
        },
      );
      addTearDown(service.dispose);

      await expectLater(service.initialize(), throwsA(isA<SerialPortError>()));
      await service.scanForDevices();

      expect(calls, 2);
      expect(capture.severeSerialRecords, isEmpty);
    },
  );

  group('only native serial FFI diagnostics are permanent', () {
    final permanent = <String, ArgumentError Function()>{
      'bundled framework load failure': _FfiDiagnostic.loadFailure,
      'libserialport symbol lookup failure': _FfiDiagnostic.symbolLookupFailure,
    };

    final transient = <String, Object Function()>{
      'load failure of an unrelated library': () => ArgumentError(
        'Failed to load dynamic library '
        "'/usr/local/lib/libexample.dylib': dlopen(/usr/local/lib/"
        'libexample.dylib, 0x0001): no such file',
      ),
      'argument error without an FFI diagnostic': () =>
          ArgumentError('Invalid serial port path'),
      'transient port error': () => const SerialPortError('Resource busy', 16),
      'FFI diagnostic that is not an ArgumentError': () =>
          StateError("Failed to load dynamic library 'libserialport.dylib'"),
    };

    permanent.forEach((description, failure) {
      test('$description disables serial discovery', () async {
        var calls = 0;
        final service = _serialService(
          listPorts: () async {
            calls++;
            throw failure();
          },
        );
        addTearDown(service.dispose);

        await service.initialize();
        expect(calls, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.reportedErrors, hasLength(1));
      });
    });

    transient.forEach((description, failure) {
      test('$description stays transient', () async {
        var calls = 0;
        final service = _serialService(
          listPorts: () async {
            calls++;
            throw failure();
          },
        );
        addTearDown(service.dispose);

        await expectLater(service.initialize(), throwsA(anything));
        await expectLater(service.scanForDevices(), throwsA(anything));

        expect(calls, 2);
        expect(capture.severeSerialRecords, isEmpty);
        expect(capture.reportedErrors, isEmpty);
      });
    });
  });

  test(
    'serial unavailability does not block other discovery backends',
    () async {
      final serial = _serialService(
        listPorts: () async => throw _FfiDiagnostic.loadFailure(),
      );
      addTearDown(serial.dispose);
      final wifi = MockDeviceDiscoveryService();
      addTearDown(wifi.dispose);
      final controller = DeviceController([
        serial,
        wifi,
      ], startupRelevance: app.isStartupRelevantDiscoveryService);
      addTearDown(controller.dispose);

      await controller.initialize();
      expect(controller.initializationFailures, isEmpty);
      expect(app.isStartupRelevantDiscoveryService(serial), isFalse);
      expect(controller.startupOutcome.blocking, isFalse);

      wifi.addDevice(TestSensor(deviceId: 'scale-wifi'));
      await pumpEventQueue();
      expect(
        controller.devices.map((device) => device.deviceId),
        contains('scale-wifi'),
      );

      final result = await controller.scanForDevices();
      expect(result.failedServices, isEmpty);
      expect(wifi.scanCallCount, 1);
      expect(capture.severeSerialRecords, hasLength(1));
    },
  );

  test('a disabled serial backend is not a ready service at startup', () async {
    final serial = _serialService(
      listPorts: () async => throw _FfiDiagnostic.loadFailure(),
    );
    addTearDown(serial.dispose);
    final broken = _FailingDiscoveryService();
    final controller = DeviceController([
      serial,
      broken,
    ], startupRelevance: app.isStartupRelevantDiscoveryService);
    addTearDown(controller.dispose);

    await controller.initialize();

    expect(controller.startupOutcome.blocking, isTrue);
    expect(app.isStartupRelevantDiscoveryService(serial), isFalse);
    expect(controller.startupOutcome.failures, hasLength(1));
  });

  test('the single report is forwarded as a nonfatal handled error', () async {
    final failure = _FfiDiagnostic.loadFailure();
    final service = _serialService(listPorts: () async => throw failure);
    addTearDown(service.dispose);

    await service.initialize();

    expect(capture.reportedErrors.single, same(failure));
    expect(capture.reportedFatalFlags.single, isFalse);
    expect(
      capture.reportedStacks.single.toString(),
      contains('serial_discovery_failure_test.dart'),
    );

    Logger('Unrelated').severe('Unrelated failure', ArgumentError('boom'));
    await pumpEventQueue();
    expect(capture.reportedErrors, hasLength(2));
    expect(capture.reportedFatalFlags.last, isFalse);
  });

  group('a confirmed native failure after a successful enumeration', () {
    test(
      'an explicit scan disables discovery when port construction fails',
      () async {
        var listed = 0;
        var created = 0;
        final service = SerialServiceDesktop(
          listPorts: () async {
            listed++;
            return const ['/dev/cu.usbmodem-confirmed'];
          },
          createPort: (path) {
            created++;
            throw _FfiDiagnostic.portLookupFailure();
          },
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        await service.scanForDevices();

        expect(service.discoveryAvailable, isFalse);
        expect(listed, 2);
        expect(created, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.reportedErrors, hasLength(1));
        expect(capture.reportedFatalFlags.single, isFalse);

        await service.scanForDevices();
        await service.reconcileForTesting();
        expect(await service.tryQuickConnect(_rememberedSerialScale), isNull);

        expect(listed, 2);
        expect(created, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.reportedErrors, hasLength(1));
      },
    );

    test(
      'quick connect disables discovery when port construction fails',
      () async {
        var listed = 0;
        var created = 0;
        final service = SerialServiceDesktop(
          listPorts: () async {
            listed++;
            return const ['/dev/cu.usbmodem-confirmed'];
          },
          createPort: (path) {
            created++;
            throw _FfiDiagnostic.portLookupFailure();
          },
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        final connected = await service.tryQuickConnect(_rememberedSerialScale);

        expect(connected, isNull);
        expect(service.discoveryAvailable, isFalse);
        expect(listed, 2);
        expect(created, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.reportedErrors, hasLength(1));
        expect(capture.reportedFatalFlags.single, isFalse);
      },
    );

    test('an explicit scan disposes the port and disables discovery when a '
        'metadata getter fails', () async {
      var listed = 0;
      var created = 0;
      final port = _ScriptedPort(
        '/dev/cu.usbmodem-transport',
        transportFailure: _FfiDiagnostic.transportLookupFailure(),
      );
      final service = SerialServiceDesktop(
        listPorts: () async {
          listed++;
          return const ['/dev/cu.usbmodem-transport'];
        },
        createPort: (path) {
          created++;
          return port;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();

      expect(port.disposeCount, 1);
      expect(service.discoveryAvailable, isFalse);
      expect(created, 1);
      expect(capture.severeSerialRecords, hasLength(1));
      expect(capture.reportedErrors, hasLength(1));
      expect(capture.reportedFatalFlags.single, isFalse);
      expect(
        capture.reportedStacks.single.toString(),
        contains('serial_discovery_failure_test.dart'),
      );

      await service.scanForDevices();
      expect(listed, 2);
      expect(created, 1);
      expect(capture.reportedErrors, hasLength(1));
    });

    test('a periodic scan disposes the port and disables discovery once when a '
        'metadata getter fails', () async {
      final time = FakeTime();
      var listed = 0;
      var created = 0;
      final port = _ScriptedPort(
        '/dev/cu.usbmodem-transport',
        transportFailure: _FfiDiagnostic.transportLookupFailure(),
      );
      late SerialServiceDesktop service;

      await time.run(() async {
        service = SerialServiceDesktop(
          listPorts: () async {
            listed++;
            return const ['/dev/cu.usbmodem-transport'];
          },
          createPort: (path) {
            created++;
            return port;
          },
          guardNativeSerialFailures: true,
        );
        await service.initialize();
        expect(listed, 1);

        await time.elapse(const Duration(seconds: 9));
        expect(listed, 2);

        await time.elapse(const Duration(seconds: 24));
      });
      addTearDown(service.dispose);

      expect(listed, 2);
      expect(created, 1);
      expect(port.disposeCount, 1);
      expect(service.discoveryAvailable, isFalse);
      expect(capture.severeSerialRecords, hasLength(1));
      expect(capture.reportedErrors, hasLength(1));
      expect(capture.reportedFatalFlags.single, isFalse);
    });

    test('a confirmed native failure during detection is not downgraded to a '
        'warning', () async {
      var created = 0;
      final port = _ScriptedPort('/dev/cu.usbmodem-detect');
      final service = SerialServiceDesktop(
        listPorts: () async => const ['/dev/cu.usbmodem-detect'],
        createPort: (path) {
          created++;
          if (created == 1) return port;
          throw _FfiDiagnostic.portLookupFailure();
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();

      expect(created, 2);
      expect(port.disposeCount, 1);
      expect(service.discoveryAvailable, isFalse);
      expect(capture.severeSerialRecords, hasLength(1));
      expect(
        capture.serialRecords.where((record) => record.level == Level.WARNING),
        isEmpty,
      );
      expect(capture.reportedErrors, hasLength(1));
      expect(capture.reportedFatalFlags.single, isFalse);
    });

    test(
      'quick connect does not downgrade a confirmed native detection failure',
      () async {
        var created = 0;
        final port = _ScriptedPort('/dev/cu.usbmodem-detect');
        final service = SerialServiceDesktop(
          listPorts: () async => const ['/dev/cu.usbmodem-detect'],
          createPort: (path) {
            created++;
            if (created == 1) return port;
            throw _FfiDiagnostic.portLookupFailure();
          },
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        final connected = await service.tryQuickConnect(_rememberedLegacyScale);

        expect(connected, isNull);
        expect(created, 2);
        expect(port.disposeCount, 1);
        expect(service.discoveryAvailable, isFalse);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(
          capture.serialRecords.where(
            (record) => record.level == Level.WARNING,
          ),
          isEmpty,
        );
        expect(capture.reportedErrors, hasLength(1));
      },
    );

    test('a transient metadata getter failure keeps the fallback', () async {
      var created = 0;
      final port = _ScriptedPort(
        '/dev/cu.plain-transient',
        productNameValue: 'Spectra',
        transportFailure: const SerialPortError('Input/output error', 5),
      );
      final service = SerialServiceDesktop(
        listPorts: () async => const ['/dev/cu.plain-transient'],
        createPort: (path) {
          created++;
          return port;
        },
        guardNativeSerialFailures: true,
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();
      await service.scanForDevices();

      expect(created, 2);
      expect(port.disposeCount, 2);
      expect(service.discoveryAvailable, isTrue);
      expect(
        capture.serialRecords.where((record) => record.level >= Level.WARNING),
        isEmpty,
      );
    });

    test(
      'a metadata-only native failure leaves other discovery backends working',
      () async {
        final port = _ScriptedPort(
          '/dev/cu.usbmodem-transport',
          transportFailure: _FfiDiagnostic.transportLookupFailure(),
        );
        final serial = SerialServiceDesktop(
          listPorts: () async => const ['/dev/cu.usbmodem-transport'],
          createPort: (path) => port,
          guardNativeSerialFailures: true,
        );
        addTearDown(serial.dispose);
        final wifi = MockDeviceDiscoveryService();
        addTearDown(wifi.dispose);
        final controller = DeviceController([
          serial,
          wifi,
        ], startupRelevance: app.isStartupRelevantDiscoveryService);
        addTearDown(controller.dispose);

        await controller.initialize();
        expect(controller.initializationFailures, isEmpty);
        expect(controller.startupOutcome.blocking, isFalse);

        wifi.addDevice(TestSensor(deviceId: 'scale-wifi'));
        await pumpEventQueue();
        expect(
          controller.devices.map((device) => device.deviceId),
          contains('scale-wifi'),
        );

        final result = await controller.scanForDevices();
        expect(result.failedServices, isEmpty);
        expect(wifi.scanCallCount, 1);
        expect(serial.discoveryAvailable, isFalse);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.reportedErrors, hasLength(1));
      },
    );
  });

  group('a confirmed native failure while connecting a port', () {
    test('an explicit scan disables discovery, leaves the port unblacklisted '
        'and stops later probes', () async {
      final time = FakeTime();
      final failure = _FfiDiagnostic.openLookupFailure();
      final ports = <_ScriptedPort>[];
      var closeCalls = 0;
      var listed = 0;
      late SerialServiceDesktop service;

      await time.run(() async {
        service = SerialServiceDesktop(
          listPorts: () async {
            listed++;
            return const ['/dev/cu.usbmodem-open'];
          },
          createPort: (path) {
            final port = _ScriptedPort(
              path,
              productNameValue: 'Spectra',
              openFailure: failure,
            );
            ports.add(port);
            return port;
          },
          closePort: (address) async {
            closeCalls++;
            return true;
          },
          guardNativeSerialFailures: true,
        );
        await service.initialize();
        await service.scanForDevices();
        expect(service.discoveryAvailable, isFalse);
        expect(time.pendingTimers, isEmpty);
        await time.elapse(const Duration(seconds: 33));
      });
      addTearDown(service.dispose);

      expect(listed, 2);
      expect(closeCalls, 0);
      expect(ports[1].openCount, 1);
      expect(ports[1].disposeCount, 1);
      expect(service.nonDecentPortForTesting('/dev/cu.usbmodem-open'), isFalse);
      expect(service.discoveryAvailable, isFalse);
      expect(capture.severeSerialRecords, hasLength(1));
      expect(capture.severeSerialRecords.single.error, same(failure));
      expect(
        capture.serialRecords.where((record) => record.level == Level.WARNING),
        isEmpty,
      );
      expect(capture.reportedErrors.single, same(failure));
      expect(capture.reportedFatalFlags.single, isFalse);
      expect(
        capture.reportedStacks.single.toString(),
        contains('serial_discovery_failure_test.dart'),
      );

      await service.scanForDevices();
      await service.reconcileForTesting();
      expect(await service.tryQuickConnect(_rememberedSerialScale), isNull);
      expect(listed, 2);
    });

    test(
      'quick connect stops after one confirmed failure on a known device',
      () async {
        final failure = _FfiDiagnostic.openLookupFailure();
        final ports = <_ScriptedPort>[];
        var listed = 0;
        final service = SerialServiceDesktop(
          listPorts: () async {
            listed++;
            return const ['/dev/cu.usbmodem-detect'];
          },
          createPort: (path) {
            final port = _ScriptedPort(
              path,
              productNameValue: 'Half Decent Scale',
              openFailure: failure,
            );
            ports.add(port);
            return port;
          },
          closePort: (address) async => true,
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        final connected = await service.tryQuickConnect(_rememberedLegacyScale);

        expect(connected, isNull);
        expect(service.discoveryAvailable, isFalse);
        expect(ports[1].openCount, 1);
        expect(ports[1].disposeCount, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.severeSerialRecords.single.error, same(failure));
        expect(
          capture.serialRecords.where(
            (record) => record.message.toString().contains('onConnect failed'),
          ),
          isEmpty,
        );
        expect(capture.reportedErrors.single, same(failure));
        expect(capture.reportedFatalFlags.single, isFalse);
        expect(
          capture.reportedStacks.single.toString(),
          contains('serial_discovery_failure_test.dart'),
        );

        expect(await service.tryQuickConnect(_rememberedLegacyScale), isNull);
        expect(listed, 2);
      },
    );

    test(
      'a failed cleanup keeps the original failure and its ownership',
      () async {
        final failure = _FfiDiagnostic.openLookupFailure();
        final ports = <_ScriptedPort>[];
        var closeAttempts = 0;
        final service = SerialServiceDesktop(
          listPorts: () async => const ['/dev/cu.usbmodem-open'],
          createPort: (path) {
            final port = _ScriptedPort(
              path,
              productNameValue: 'Spectra',
              openFailure: failure,
              leaveOpenOnOpenFailure: true,
            );
            ports.add(port);
            return port;
          },
          closePort: (address) async {
            closeAttempts++;
            return closeAttempts > 1;
          },
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        await service.scanForDevices();

        expect(closeAttempts, 2);
        expect(service.discoveryAvailable, isFalse);
        expect(service.transportForPath('/dev/cu.usbmodem-open'), isNull);
        expect(ports[1].disposeCount, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        expect(capture.severeSerialRecords.single.error, same(failure));
        expect(capture.reportedErrors.single, same(failure));
        expect(capture.reportedFatalFlags.single, isFalse);
        expect(
          capture.reportedStacks.single.toString(),
          contains('serial_discovery_failure_test.dart'),
        );
      },
    );

    test(
      'a transient open failure keeps the warning, blacklist and retries',
      () async {
        const failure = SerialPortError('Input/output error', 5);
        final ports = <_ScriptedPort>[];
        final service = SerialServiceDesktop(
          listPorts: () async => const ['/dev/cu.usbmodem-transient'],
          createPort: (path) {
            final port = _ScriptedPort(
              path,
              productNameValue: 'Spectra',
              openFailure: failure,
            );
            ports.add(port);
            return port;
          },
          closePort: (address) async => true,
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        await service.scanForDevices();
        await service.scanForDevices();

        expect(service.discoveryAvailable, isTrue);
        expect(
          service.nonDecentPortForTesting('/dev/cu.usbmodem-transient'),
          isTrue,
        );
        expect(
          capture.serialRecords.where(
            (record) =>
                record.message.toString().contains('probably not a device'),
          ),
          hasLength(1),
        );
        expect(capture.severeSerialRecords, isEmpty);
        expect(capture.reportedErrors, isEmpty);
        expect(ports, hasLength(3));
        expect(ports.where((port) => port.openCount == 1), hasLength(1));
      },
    );

    test('a port that refuses to open stays transient', () async {
      final ports = <_ScriptedPort>[];
      final service = SerialServiceDesktop(
        listPorts: () async => const ['/dev/cu.usbmodem-refused'],
        createPort: (path) {
          final port = _ScriptedPort(
            path,
            productNameValue: 'Spectra',
            refuseOpen: true,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async => true,
        guardNativeSerialFailures: true,
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();

      expect(service.discoveryAvailable, isTrue);
      expect(
        service.nonDecentPortForTesting('/dev/cu.usbmodem-refused'),
        isTrue,
      );
      expect(ports[1].openCount, 1);
      expect(
        capture.serialRecords
            .singleWhere(
              (record) =>
                  record.message.toString().contains('probably not a device'),
            )
            .error
            .toString(),
        contains('failed to open port'),
      );
      expect(capture.severeSerialRecords, isEmpty);
      expect(capture.reportedErrors, isEmpty);
    });

    test('an unguarded service keeps the pre-existing swallow', () async {
      final failure = _FfiDiagnostic.openLookupFailure();
      final ports = <_ScriptedPort>[];
      final service = SerialServiceDesktop(
        listPorts: () async => const ['/dev/cu.usbmodem-open'],
        createPort: (path) {
          final port = _ScriptedPort(
            path,
            productNameValue: 'Spectra',
            openFailure: failure,
          );
          ports.add(port);
          return port;
        },
        closePort: (address) async => true,
        guardNativeSerialFailures: false,
      );
      addTearDown(service.dispose);

      await service.initialize();
      await service.scanForDevices();

      expect(service.discoveryAvailable, isTrue);
      expect(service.nonDecentPortForTesting('/dev/cu.usbmodem-open'), isTrue);
      expect(
        capture.serialRecords.where(
          (record) =>
              record.message.toString().contains('probably not a device'),
        ),
        hasLength(1),
      );
      expect(capture.severeSerialRecords, isEmpty);
      expect(capture.reportedErrors, isEmpty);
    });

    for (final getter in ['description', 'manufacturer']) {
      test(
        'a confirmed $getter failure disables discovery before opening',
        () async {
          final failure = _FfiDiagnostic.descriptionLookupFailure();
          final ports = <_ScriptedPort>[];
          final service = SerialServiceDesktop(
            listPorts: () async => const ['/dev/cu.usbmodem-open'],
            createPort: (path) {
              final port = _ScriptedPort(
                path,
                productNameValue: 'Spectra',
                descriptionFailure: getter == 'description' ? failure : null,
                manufacturerFailure: getter == 'manufacturer' ? failure : null,
              );
              ports.add(port);
              return port;
            },
            closePort: (address) async => true,
            guardNativeSerialFailures: true,
          );
          addTearDown(service.dispose);

          await service.initialize();
          await service.scanForDevices();

          expect(service.discoveryAvailable, isFalse);
          expect(ports[1].openCount, 0);
          expect(ports[1].disposeCount, 1);
          expect(capture.severeSerialRecords.single.error, same(failure));
          expect(capture.reportedErrors.single, same(failure));
          expect(capture.reportedFatalFlags.single, isFalse);
        },
      );
    }

    test(
      'a failed port disposal does not replace a confirmed metadata failure',
      () async {
        final failure = _FfiDiagnostic.transportLookupFailure();
        final ports = <_ScriptedPort>[];
        final service = SerialServiceDesktop(
          listPorts: () async => const ['/dev/cu.usbmodem-transport'],
          createPort: (path) {
            final port = _ScriptedPort(
              path,
              transportFailure: failure,
              disposeFailure: StateError('native serial port free failed'),
            );
            ports.add(port);
            return port;
          },
          guardNativeSerialFailures: true,
        );
        addTearDown(service.dispose);

        await service.initialize();
        await service.scanForDevices();

        expect(service.discoveryAvailable, isFalse);
        expect(ports.single.disposeCount, 1);
        expect(capture.severeSerialRecords.single.error, same(failure));
        expect(capture.reportedErrors.single, same(failure));
        expect(capture.reportedFatalFlags.single, isFalse);
        expect(
          capture.reportedStacks.single.toString(),
          contains('serial_discovery_failure_test.dart'),
        );
      },
    );
  });

  group('platform scope', () {
    test('the guard is enabled by default only on macOS', () async {
      var calls = 0;
      final service = SerialServiceDesktop(
        listPorts: () async {
          calls++;
          throw _FfiDiagnostic.loadFailure();
        },
      );
      addTearDown(service.dispose);

      if (Platform.isMacOS) {
        await service.initialize();
        expect(calls, 1);
        expect(capture.severeSerialRecords, hasLength(1));
        return;
      }

      await expectLater(service.initialize(), throwsA(isA<ArgumentError>()));
      expect(calls, 1);
      expect(capture.serialRecords, isEmpty);
    });

    test('an unguarded service keeps today behavior on every path', () async {
      var calls = 0;
      final service = _serialService(
        guardNativeSerialFailures: false,
        listPorts: () async {
          calls++;
          throw _FfiDiagnostic.loadFailure();
        },
      );
      addTearDown(service.dispose);

      await expectLater(service.initialize(), throwsA(isA<ArgumentError>()));
      await expectLater(
        service.scanForDevices(),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        service.tryQuickConnect(_rememberedSerialScale),
        throwsA(isA<ArgumentError>()),
      );

      expect(calls, 3);
      expect(capture.serialRecords, isEmpty);
    });

    test(
      'an unguarded periodic failure keeps the pre-existing callback path',
      () async {
        final time = FakeTime();
        var calls = 0;
        final uncaught = <Object>[];
        late SerialServiceDesktop service;

        await runZonedGuarded(() async {
          await time.run(() async {
            service = _serialService(
              guardNativeSerialFailures: false,
              listPorts: () async {
                calls++;
                if (calls == 2) {
                  throw const SerialPortError('Input/output error', 5);
                }
                return <String>[];
              },
            );
            await service.initialize();
            await time.elapse(const Duration(seconds: 9));
          });
        }, (error, _) => uncaught.add(error));
        addTearDown(service.dispose);

        expect(calls, 2);
        expect(uncaught.single, isA<SerialPortError>());
        expect(
          capture.serialRecords.where(
            (record) => record.level >= Level.WARNING,
          ),
          isEmpty,
        );
      },
    );
  });
}
