import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/de1_rawmessage.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';

import '../../helpers/fake_ble_transport.dart';

void main() {
  group('raw write receipts', () {
    late FakeBleTransport transport;
    late UnifiedDe1 de1;

    setUp(() {
      transport = FakeBleTransport();
      de1 = UnifiedDe1(transport: transport);
      de1.initRawStream();
    });

    tearDown(() {
      transport.dispose();
    });

    De1RawMessage writeRequest(
      String payload, {
      String characteristicUUID = 'A010',
    }) => De1RawMessage(
      type: De1RawMessageType.request,
      operation: De1RawOperationType.write,
      characteristicUUID: characteristicUUID,
      payload: payload,
    );

    Future<De1RawMessage> writeAndAwaitReceipt(
      String payload, {
      String characteristicUUID = 'A010',
    }) {
      final receipt = de1.rawOutStream.first;
      de1.sendRawMessage(
        writeRequest(payload, characteristicUUID: characteristicUUID),
      );
      return receipt.timeout(const Duration(seconds: 5));
    }

    test('write response carries the written payload', () async {
      final receipt = await writeAndAwaitReceipt('00401EBAFF000400');

      expect(receipt.type, De1RawMessageType.response);
      expect(receipt.operation, De1RawOperationType.write);
      expect(receipt.characteristicUUID, 'A010');
      expect(receipt.payload, '00401EBAFF000400');
      expect(receipt.toJson()['payload'], '00401EBAFF000400');
    });

    test(
      'write responses for different payloads are distinguishable',
      () async {
        final first = await writeAndAwaitReceipt('00401EBAFF000400');
        final second = await writeAndAwaitReceipt('00401EBAFF000401');

        expect(first.payload, '00401EBAFF000400');
        expect(second.payload, '00401EBAFF000401');
        expect(first.payload, isNot(second.payload));
      },
    );

    test('write response normalises the payload to uppercase hex', () async {
      final receipt = await writeAndAwaitReceipt('00401ebaff00ff00');

      expect(receipt.payload, '00401EBAFF00FF00');
    });

    test('receipt matches the bytes handed to the transport', () async {
      final receipt = await writeAndAwaitReceipt('DEADBEEF');

      expect(receipt.payload, 'DEADBEEF');
      final frame = transport.writes.singleWhere(
        (w) => w.characteristicUUID == 'A010',
      );
      expect(frame.data, Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF]));
      expect(frame.withResponse, isTrue);
    });

    test('write response echoes on a characteristic other than A010', () async {
      final receipt = await writeAndAwaitReceipt(
        '0102030405',
        characteristicUUID: 'A00F',
      );

      expect(receipt.characteristicUUID, 'A00F');
      expect(receipt.operation, De1RawOperationType.write);
      expect(receipt.payload, '0102030405');
    });
  });

  group('raw ReadFromMMR reservation for managed PumpPurgeStatus', () {
    String mmrReadRequest(int start, int words) {
      final bytes = List<int>.filled(20, 0);
      bytes[0] = words - 1;
      bytes[1] = (start >> 16) & 0xFF;
      bytes[2] = (start >> 8) & 0xFF;
      bytes[3] = start & 0xFF;
      return bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join()
          .toUpperCase();
    }

    De1RawMessage rawMmrWrite(String payload) => De1RawMessage(
      type: De1RawMessageType.request,
      operation: De1RawOperationType.write,
      characteristicUUID: Endpoint.readFromMMR.uuid,
      payload: payload,
    );

    const statusAddress = 0x00803994;

    Future<({Bengle bengle, FakeBleTransport transport})> openBengle() async {
      final transport = FakeBleTransport();
      final bengle = Bengle(transport: transport);
      bengle.initRawStream();
      addTearDown(bengle.dispose);
      return (bengle: bengle, transport: transport);
    }

    Future<void> sendRaw(Bengle bengle, String payload) async {
      bengle.sendRawMessage(rawMmrWrite(payload));
      await pumpEventQueue();
    }

    test('BENGLE_RAW_STATUS_EXACT_REJECTED_ZERO_WIRE', () async {
      final h = await openBengle();
      await sendRaw(h.bengle, mmrReadRequest(statusAddress, 1));
      expect(
        h.transport.writes.where(
          (w) => w.characteristicUUID == Endpoint.readFromMMR.uuid,
        ),
        isEmpty,
      );
    });

    test('BENGLE_RAW_STATUS_FIVE_WORDS_AT_803984_REJECTED', () async {
      final h = await openBengle();
      await sendRaw(h.bengle, mmrReadRequest(0x00803984, 5));
      expect(
        h.transport.writes.where(
          (w) => w.characteristicUUID == Endpoint.readFromMMR.uuid,
        ),
        isEmpty,
      );
    });

    test('BENGLE_RAW_ADJACENT_CHUNK_ALIGNED_REQUESTS_ALLOWED', () async {
      for (final (start, words) in [
        (0x00803984, 4),
        (0x00803984, 1),
        (0x00803990, 2),
        (0x00803998, 1),
        (0x00803980, 1),
      ]) {
        final h = await openBengle();
        final receipt = h.bengle.rawOutStream.first;
        h.bengle.sendRawMessage(rawMmrWrite(mmrReadRequest(start, words)));
        final result = await receipt.timeout(const Duration(seconds: 2));
        expect(result.operation, De1RawOperationType.write);
        expect(
          h.transport.writes.where(
            (w) => w.characteristicUUID == Endpoint.readFromMMR.uuid,
          ),
          hasLength(1),
          reason: 'start=0x${start.toRadixString(16)} words=$words',
        );
      }
    });

    test('DE1_RAW_STATUS_COLLISION_PRESERVED', () async {
      final de1Transport = FakeBleTransport();
      final de1 = UnifiedDe1(transport: de1Transport);
      de1.initRawStream();
      final receipt = de1.rawOutStream.first;
      de1.sendRawMessage(rawMmrWrite(mmrReadRequest(statusAddress, 1)));
      final result = await receipt.timeout(const Duration(seconds: 2));
      expect(result.operation, De1RawOperationType.write);
      expect(
        de1Transport.writes.where(
          (w) => w.characteristicUUID == Endpoint.readFromMMR.uuid,
        ),
        hasLength(1),
      );
    });
  });
}
