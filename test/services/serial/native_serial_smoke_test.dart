import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/serial/native_serial_smoke.dart';

const int _syntheticListAddress = 0x7f00;

void main() {
  group('confirmRawListStatus', () {
    test('frees the successful native list exactly once', () {
      final events = <String>[];
      final freedLists = <int>[];
      Pointer<Pointer<Pointer<Void>>>? allocated;
      final freedSlots = <int>[];

      final inventory = NativeSerialInventory(
        listPorts: (out) {
          expect(out, isNot(nullptr));
          events.add('list');
          out.value = Pointer<Pointer<Void>>.fromAddress(_syntheticListAddress);
          return 0;
        },
        freePortList: (ports) {
          events.add('free-list');
          freedLists.add(ports.address);
        },
        allocateOutSlot: () {
          events.add('allocate');
          final slot = NativeSerialInventory.allocateOutSlotDefault();
          allocated = slot;
          return slot;
        },
        freeOutSlot: (slot) {
          events.add('free-slot');
          freedSlots.add(slot.address);
          NativeSerialInventory.freeOutSlotDefault(slot);
        },
      );

      inventory.confirmRawListStatus();

      expect(events, ['allocate', 'list', 'free-list', 'free-slot']);
      expect(freedLists, [_syntheticListAddress]);
      expect(freedSlots, [allocated!.address]);
    });

    test('treats an empty successful inventory as a confirmed success', () {
      final freedLists = <int>[];

      final inventory = NativeSerialInventory(
        listPorts: (out) {
          out.value = Pointer<Pointer<Void>>.fromAddress(_syntheticListAddress);
          return 0;
        },
        freePortList: (ports) => freedLists.add(ports.address),
        allocateOutSlot: NativeSerialInventory.allocateOutSlotDefault,
        freeOutSlot: NativeSerialInventory.freeOutSlotDefault,
      );

      expect(inventory.confirmRawListStatus, returnsNormally);
      expect(freedLists, [_syntheticListAddress]);
    });

    test(
      'throws on a nonzero raw status without freeing the failed output',
      () {
        final freedLists = <int>[];
        final freedSlots = <int>[];

        final inventory = NativeSerialInventory(
          listPorts: (out) {
            out.value = nullptr;
            return -2;
          },
          freePortList: (ports) => freedLists.add(ports.address),
          allocateOutSlot: NativeSerialInventory.allocateOutSlotDefault,
          freeOutSlot: (slot) {
            freedSlots.add(slot.address);
            NativeSerialInventory.freeOutSlotDefault(slot);
          },
        );

        expect(
          inventory.confirmRawListStatus,
          throwsA(
            isA<NativeSerialEnumerationException>().having(
              (error) => error.status,
              'status',
              -2,
            ),
          ),
        );
        expect(freedLists, isEmpty);
        expect(freedSlots, hasLength(1));
      },
    );

    test('frees the out slot when the raw call throws', () {
      final freedLists = <int>[];
      final freedSlots = <int>[];

      final inventory = NativeSerialInventory(
        listPorts: (out) => throw StateError('sp_list_ports is unavailable'),
        freePortList: (ports) => freedLists.add(ports.address),
        allocateOutSlot: NativeSerialInventory.allocateOutSlotDefault,
        freeOutSlot: (slot) {
          freedSlots.add(slot.address);
          NativeSerialInventory.freeOutSlotDefault(slot);
        },
      );

      expect(
        inventory.confirmRawListStatus,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'sp_list_ports is unavailable',
          ),
        ),
      );
      expect(freedLists, isEmpty);
      expect(freedSlots, hasLength(1));
    });
  });
}
