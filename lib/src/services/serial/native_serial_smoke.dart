import 'dart:ffi';

// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart' show calloc;
// ignore: depend_on_referenced_packages
import 'package:libserialport/libserialport.dart' show SerialPort;
// ignore: depend_on_referenced_packages, implementation_imports
import 'package:libserialport/src/bindings.dart' show sp_port, sp_return;
// ignore: depend_on_referenced_packages, implementation_imports
import 'package:libserialport/src/dylib.dart' show dylib;

typedef NativePortListCall = int Function(Pointer<Pointer<Pointer<Void>>> out);

typedef NativePortListFree = void Function(Pointer<Pointer<Void>> ports);

typedef NativeOutSlotAllocate = Pointer<Pointer<Pointer<Void>>> Function();

typedef NativeOutSlotFree = void Function(Pointer<Pointer<Pointer<Void>>> slot);

class NativeSerialEnumerationException implements Exception {
  const NativeSerialEnumerationException(this.status);

  final int status;

  @override
  String toString() =>
      'NativeSerialEnumerationException: sp_list_ports returned $status, so '
      'no native serial inventory is proven';
}

final class NativeSerialInventory {
  NativeSerialInventory({
    NativePortListCall? listPorts,
    NativePortListFree? freePortList,
    NativeOutSlotAllocate? allocateOutSlot,
    NativeOutSlotFree? freeOutSlot,
  }) : _listPorts = listPorts ?? _pinnedListPorts,
       _freePortList = freePortList ?? _pinnedFreePortList,
       _allocateOutSlot = allocateOutSlot ?? allocateOutSlotDefault,
       _freeOutSlot = freeOutSlot ?? freeOutSlotDefault;

  final NativePortListCall _listPorts;
  final NativePortListFree _freePortList;
  final NativeOutSlotAllocate _allocateOutSlot;
  final NativeOutSlotFree _freeOutSlot;

  Future<List<String>> availablePorts() => SerialPort.availablePorts;

  void confirmRawListStatus() {
    final out = _allocateOutSlot();
    try {
      final status = _listPorts(out);
      if (status != sp_return.SP_OK) {
        throw NativeSerialEnumerationException(status);
      }
      _freePortList(out.value);
    } finally {
      _freeOutSlot(out);
    }
  }

  static Pointer<Pointer<Pointer<Void>>> allocateOutSlotDefault() =>
      calloc<Pointer<Pointer<Void>>>();

  static void freeOutSlotDefault(Pointer<Pointer<Pointer<Void>>> out) =>
      calloc.free(out);
}

int _pinnedListPorts(Pointer<Pointer<Pointer<Void>>> out) =>
    dylib.sp_list_ports(out.cast<Pointer<Pointer<sp_port>>>());

void _pinnedFreePortList(Pointer<Pointer<Void>> ports) =>
    dylib.sp_free_port_list(ports.cast<Pointer<sp_port>>());
