import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';

import '../../../../../../helpers/barrier_ble_transport.dart';
import '../../../../../../helpers/fake_ble_transport.dart';

final class _AdmissionBarrierTransport extends BarrierBleTransport {
  Completer<void>? _admissionBarrier;
  Completer<void>? _admissionStarted;

  void pauseNextConnectionAdmission(Completer<void> barrier) {
    _admissionBarrier = barrier;
    _admissionStarted = Completer<void>();
  }

  Future<void> waitForConnectionAdmission() async {
    while (_admissionStarted == null) {
      await Future<void>.delayed(Duration.zero);
    }
    await _admissionStarted!.future;
  }

  @override
  Stream<device.ConnectionState> get connectionState async* {
    final barrier = _admissionBarrier;
    final started = _admissionStarted;
    if (barrier != null && started != null) {
      started.complete();
      await barrier.future;
      _admissionBarrier = null;
      _admissionStarted = null;
    }
    yield* super.connectionState;
  }
}

final class _AdmissionBarrierDe1 extends UnifiedDe1 {
  _AdmissionBarrierDe1({
    required _AdmissionBarrierTransport transport,
    required this.admissionBarrier,
  }) : _barrierTransport = transport,
       super(
         transport: transport,
         firmwareEraseTimeout: const Duration(milliseconds: 100),
         firmwareVerificationTimeout: const Duration(milliseconds: 100),
       );

  final _AdmissionBarrierTransport _barrierTransport;
  final Completer<void> admissionBarrier;

  @override
  Future<void> beforeFirmwareUpload() async {
    _barrierTransport.pauseNextConnectionAdmission(admissionBarrier);
  }
}

final class _PreflightBlockingDe1 extends UnifiedDe1 {
  _PreflightBlockingDe1({
    required super.transport,
    required this.preflightBarrier,
  }) : super(
         firmwareEraseTimeout: const Duration(milliseconds: 100),
         firmwareVerificationTimeout: const Duration(milliseconds: 100),
       );

  final Completer<void> preflightBarrier;

  @override
  Future<void> beforeFirmwareUpload() => preflightBarrier.future;
}

final class _ReportedSerialDe1 extends UnifiedDe1 {
  _ReportedSerialDe1({required super.transport, required this.reportedSerial})
    : super(
        firmwareEraseTimeout: const Duration(milliseconds: 100),
        firmwareVerificationTimeout: const Duration(milliseconds: 100),
      );

  final String reportedSerial;

  @override
  MachineInfo get rawMachineInfo => MachineInfo(
    version: '1300',
    model: '3',
    serialNumber: reportedSerial,
    groupHeadControllerPresent: false,
    extra: const {},
  );
}

List<FakeBleWrite> _mapWrites(FakeBleTransport transport, int firmwareToErase) {
  return transport.writes
      .where(
        (write) =>
            write.characteristicUUID == Endpoint.fwMapRequest.uuid &&
            write.data.length > 2 &&
            write.data[2] == firmwareToErase,
      )
      .toList();
}

List<FakeBleWrite> _eraseWrites(FakeBleTransport transport) =>
    _mapWrites(transport, 1);

List<FakeBleWrite> _verificationWrites(FakeBleTransport transport) =>
    _mapWrites(transport, 0);

List<FakeBleWrite> _imageWrites(FakeBleTransport transport) {
  return transport.writes
      .where((write) => write.characteristicUUID == Endpoint.writeToMMR.uuid)
      .toList();
}

void main() {
  group('UnifiedDe1 managed erase guard', () {
    late FakeBleTransport transport;
    late UnifiedDe1 de1;

    setUp(() async {
      transport = FakeBleTransport();
      addTearDown(transport.dispose);
      transport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
      de1 = UnifiedDe1(
        transport: transport,
        firmwareEraseTimeout: const Duration(milliseconds: 100),
        firmwareVerificationTimeout: const Duration(milliseconds: 100),
      );
      await de1.onConnect();
      transport.writes.clear();
    });

    test('runs once immediately before the initial erase write', () async {
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0xff, 0xff, 0xfd]);
      var guardCalls = 0;
      var eraseWritesAtGuard = -1;
      var imageWritesAtGuard = -1;
      final boundaries = <FirmwareManagedEraseBoundary>[];

      await de1.updateFirmwareManaged(
        Uint8List(16),
        onProgress: (_) {},
        guard: (boundary) {
          guardCalls++;
          boundaries.add(boundary);
          eraseWritesAtGuard = _eraseWrites(transport).length;
          imageWritesAtGuard = _imageWrites(transport).length;
        },
      );

      expect(guardCalls, 1);
      expect(eraseWritesAtGuard, 0);
      expect(imageWritesAtGuard, 0);
      expect(_eraseWrites(transport), hasLength(1));
      expect(_eraseWrites(transport).single.data, [0, 0, 1, 1, 0, 0, 0]);
      expect(_verificationWrites(transport), hasLength(1));
      expect(_verificationWrites(transport).single.data, [
        0,
        0,
        0,
        1,
        0xff,
        0xff,
        0xff,
      ]);
      expect(_imageWrites(transport), hasLength(1));
      expect(boundaries, hasLength(1));
      expect(
        boundaries.single.sessionId,
        de1.managedFirmwareBoundary!.sessionId,
      );
      expect(
        boundaries.single.connectionGeneration,
        de1.managedFirmwareBoundary!.connectionGeneration,
      );
      expect(boundaries.single.durableMachineId, '12345');
      expect(de1.firmwareUpdateState, FirmwareUpdateState.idle);
    });

    test('refusal at the erase boundary dispatches nothing', () async {
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0xff, 0xff, 0xfd]);
      var guardCalls = 0;

      await expectLater(
        de1.updateFirmwareManaged(
          Uint8List(16),
          onProgress: (_) {},
          guard: (_) {
            guardCalls++;
            throw const FirmwareManagedPreEraseRejected(
              FirmwareManagedPreEraseRejection.sessionMismatch,
              'boundary identity changed',
            );
          },
        ),
        throwsA(isA<FirmwareManagedPreEraseRejected>()),
      );

      expect(guardCalls, 1);
      expect(_eraseWrites(transport), isEmpty);
      expect(_verificationWrites(transport), isEmpty);
      expect(_imageWrites(transport), isEmpty);
      expect(de1.firmwareUpdateState, FirmwareUpdateState.idle);
    });

    test(
      'refusal after transport admission dispatches no erase and no image',
      () async {
        final barrierTransport = _AdmissionBarrierTransport();
        addTearDown(barrierTransport.dispose);
        barrierTransport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
        final admissionBarrier = Completer<void>();
        final barriered = _AdmissionBarrierDe1(
          transport: barrierTransport,
          admissionBarrier: admissionBarrier,
        );
        await barriered.onConnect();
        barrierTransport.writes.clear();
        barrierTransport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
        var guardCalls = 0;

        final update = barriered.updateFirmwareManaged(
          Uint8List(16),
          onProgress: (_) {},
          guard: (_) {
            guardCalls++;
            throw const FirmwareManagedPreEraseRejected(
              FirmwareManagedPreEraseRejection.sessionMismatch,
              'boundary identity changed',
            );
          },
        );
        final failure = expectLater(
          update,
          throwsA(isA<FirmwareManagedPreEraseRejected>()),
        );

        await barrierTransport.waitForConnectionAdmission();
        expect(
          guardCalls,
          0,
          reason: 'the guard must not run before transport admission settles',
        );
        admissionBarrier.complete();
        await failure;

        expect(guardCalls, 1);
        expect(_eraseWrites(barrierTransport), isEmpty);
        expect(_imageWrites(barrierTransport), isEmpty);
      },
    );

    test('cancellation before the erase boundary dispatches nothing', () async {
      final cancelTransport = FakeBleTransport();
      addTearDown(cancelTransport.dispose);
      cancelTransport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
      final preflight = Completer<void>();
      final blocked = _PreflightBlockingDe1(
        transport: cancelTransport,
        preflightBarrier: preflight,
      );
      await blocked.onConnect();
      cancelTransport.writes.clear();
      var guardCalls = 0;

      final update = blocked.updateFirmwareManaged(
        Uint8List(16),
        onProgress: (_) {},
        guard: (_) => guardCalls++,
      );
      final failure = expectLater(
        update,
        throwsA(isA<FirmwareUpdateCancelledException>()),
      );
      await Future<void>.delayed(Duration.zero);
      await blocked.cancelFirmwareUpload();
      preflight.complete();
      await failure;

      expect(guardCalls, 0);
      expect(_eraseWrites(cancelTransport), isEmpty);
      expect(_imageWrites(cancelTransport), isEmpty);
    });

    test('refuses a managed upload without an active session', () async {
      await de1.onDisconnect();

      expect(
        () => de1.updateFirmwareManaged(
          Uint8List(16),
          onProgress: (_) {},
          guard: (_) {},
        ),
        throwsA(isA<StateError>()),
      );
      expect(de1.managedFirmwareBoundary, isNull);
      expect(_eraseWrites(transport), isEmpty);
      expect(_imageWrites(transport), isEmpty);
    });

    test('a reconnect changes the session the guard observes', () async {
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0xff, 0xff, 0xfd]);
      final sessions = <String>[];
      await de1.updateFirmwareManaged(
        Uint8List(16),
        onProgress: (_) {},
        guard: (boundary) => sessions.add(boundary.sessionId),
      );

      await de1.onDisconnect();
      transport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
      await de1.onConnect();
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0xff, 0xff, 0xfd]);
      await de1.updateFirmwareManaged(
        Uint8List(16),
        onProgress: (_) {},
        guard: (boundary) => sessions.add(boundary.sessionId),
      );

      expect(sessions, hasLength(2));
      expect(sessions.first, isNot(sessions.last));
      expect(sessions.last, de1.managedFirmwareBoundary!.sessionId);
    });

    test('two devices on the same transport id and generation never share a '
        'session', () async {
      final otherTransport = FakeBleTransport();
      addTearDown(otherTransport.dispose);
      otherTransport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
      final other = UnifiedDe1(
        transport: otherTransport,
        firmwareEraseTimeout: const Duration(milliseconds: 100),
        firmwareVerificationTimeout: const Duration(milliseconds: 100),
      );
      addTearDown(other.onDisconnect);
      await other.onConnect();
      otherTransport.writes.clear();

      final first = de1.managedFirmwareBoundary!;
      final second = other.managedFirmwareBoundary!;
      expect(otherTransport.id, transport.id);
      expect(second.connectionGeneration, first.connectionGeneration);
      expect(second.durableMachineId, first.durableMachineId);
      expect(second.sessionId, isNot(first.sessionId));
      expect(first.sessionId, isNot(contains(transport.id)));

      var approvals = 0;
      otherTransport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      await expectLater(
        other.updateFirmwareManaged(
          Uint8List(16),
          onProgress: (_) {},
          guard: (boundary) {
            if (boundary.sessionId != first.sessionId ||
                boundary.connectionGeneration != first.connectionGeneration ||
                boundary.durableMachineId != first.durableMachineId) {
              throw const FirmwareManagedPreEraseRejected(
                FirmwareManagedPreEraseRejection.sessionMismatch,
                'only the session this guard was armed for may erase',
              );
            }
            approvals++;
          },
        ),
        throwsA(
          isA<FirmwareManagedPreEraseRejected>().having(
            (error) => error.reason,
            'reason',
            FirmwareManagedPreEraseRejection.sessionMismatch,
          ),
        ),
      );

      expect(approvals, 0);
      expect(_eraseWrites(otherTransport), isEmpty);
      expect(_imageWrites(otherTransport), isEmpty);
      expect(_eraseWrites(transport), isEmpty);
    });

    test('reports the machine-read durable identity verbatim', () async {
      final cases = <String, String?>{
        '12345': '12345',
        ' 12345 ': ' 12345 ',
        '0': null,
        '': null,
        ' 0': ' 0',
      };
      for (final entry in cases.entries) {
        final reportedTransport = FakeBleTransport();
        addTearDown(reportedTransport.dispose);
        reportedTransport.queueOnConnectResponses(v13Model: 3, calFlowEst: 0);
        final reported = _ReportedSerialDe1(
          transport: reportedTransport,
          reportedSerial: entry.key,
        );
        addTearDown(reported.onDisconnect);
        await reported.onConnect();

        expect(
          reported.managedFirmwareBoundary!.durableMachineId,
          entry.value,
          reason: 'reported serial "${entry.key}"',
        );
        expect(reported.managedFirmwareBoundary!.sessionId, isNotEmpty);
      }
    });

    test('an unguarded legacy upload still completes', () async {
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0, 0, 0]);
      transport.queueFirmwareMapResponse([0, 0, 0, 1, 0xff, 0xff, 0xfd]);

      await de1.updateFirmware(Uint8List(16), onProgress: (_) {});

      expect(_eraseWrites(transport), hasLength(1));
      expect(_imageWrites(transport), hasLength(1));
      expect(de1.firmwareUpdateState, FirmwareUpdateState.idle);
    });
  });
}
