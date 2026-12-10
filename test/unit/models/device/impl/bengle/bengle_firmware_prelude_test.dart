import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/machine.dart';

import '../../../../../helpers/fake_ble_transport.dart';
import '../../../../../helpers/profile_upload_transport.dart';

final class _FirmwareSerialTransport extends ProfileUploadSerialTransport {
  static final mapWrite = '<${Endpoint.fwMapRequest.representation}>';
  static final imageWrite = '<${Endpoint.writeToMMR.representation}>';

  @override
  Future<void> writeCommand(String command) async {
    await super.writeCommand(command);
    if (!command.startsWith(mapWrite)) return;
    final isErase =
        command.substring(mapWrite.length + 4, mapWrite.length + 6) == '01';
    final result = isErase ? '00000001000000' : '00000001fffffd';
    injectSerial('[${Endpoint.fwMapRequest.representation}]$result\n');
  }
}

void main() {
  test(
    'a Bengle firmware upload checks its guard and stages over serial',
    () async {
      final transport = _FirmwareSerialTransport();
      transport.mmrValues[MMRItem.v13Model.address] = 128;
      transport.mmrValues[MMRItem.serialN.address] = 42;
      transport.mmrValues[MMRItem.cpuFirmwareBuild.address] = 1300;
      final machine = Bengle(transport: transport);
      addTearDown(machine.dispose);
      await machine.onConnect();
      transport.writes.clear();
      final image = Uint8List.fromList(List.generate(32, (index) => index));
      final progress = <double>[];
      var approvals = 0;

      await machine.updateFirmwareManaged(
        image,
        onProgress: progress.add,
        guard: (boundary) {
          expect(boundary.durableMachineId, '42');
          expect(
            transport.writes.where(
              (write) => write.startsWith(_FirmwareSerialTransport.mapWrite),
            ),
            isEmpty,
          );
          approvals++;
        },
      );

      expect(approvals, 1);
      expect(
        transport.writes.where(
          (write) => write.startsWith(_FirmwareSerialTransport.mapWrite),
        ),
        hasLength(2),
      );
      expect(
        transport.writes.where(
          (write) => write.startsWith(_FirmwareSerialTransport.imageWrite),
        ),
        hasLength(2),
      );
      expect(progress.last, 1);
    },
  );

  group('Bengle.beforeFirmwareUpload', () {
    test('requests MachineState.fwUpgrade', () async {
      final transport = FakeBleTransport();
      addTearDown(transport.dispose);
      final bengle = Bengle(transport: transport);

      // ignore: invalid_use_of_protected_member
      await bengle.beforeFirmwareUpload();

      expect(transport.lastRequestedState, MachineState.fwUpgrade);
      final stateWrites = transport.writes
          .where((w) => w.characteristicUUID == Endpoint.requestedState.uuid)
          .toList();
      expect(stateWrites, hasLength(1));
      expect(stateWrites.single.data[0], 0x16);
    });

    test(
      'updateFirmware drives sleeping -> fwUpgrade write sequence on the wire',
      () async {
        final transport = FakeBleTransport();
        addTearDown(transport.dispose);
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();

        final bengle = Bengle(transport: transport);
        await bengle.onConnect();

        final preFwWrites = transport.writes.length;

        try {
          await bengle
              .updateFirmware(Uint8List(16), onProgress: (_) {})
              .timeout(const Duration(seconds: 1));
        } on TimeoutException catch (_) {}

        final fwWrites = transport.writes.sublist(preFwWrites);
        expect(
          fwWrites.length,
          greaterThanOrEqualTo(2),
          reason: 'expected at least the sleeping + fwUpgrade writes',
        );
        expect(fwWrites[0].characteristicUUID, Endpoint.requestedState.uuid);
        expect(
          fwWrites[0].data[0],
          De1StateEnum.fromMachineState(MachineState.sleeping).hexValue,
        );
        expect(fwWrites[1].characteristicUUID, Endpoint.requestedState.uuid);
        expect(
          fwWrites[1].data[0],
          0x16,
          reason: 'second prelude write must be fwUpgrade (0x16)',
        );
        expect(
          fwWrites[1].data[0],
          De1StateEnum.fromMachineState(MachineState.fwUpgrade).hexValue,
        );
      },
    );
  });
}
