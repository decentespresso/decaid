import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/mmr_address.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:rxdart/rxdart.dart';

typedef FakeBleWrite = ({
  String characteristicUUID,
  Uint8List data,
  bool withResponse,
});

class FakeBleTransport extends BLETransport {
  FakeBleTransport({this.traceEnabled = false, this.maxTraceEntries = 256})
    : assert(maxTraceEntries >= 0);

  final bool traceEnabled;
  final int maxTraceEntries;

  final _connState = BehaviorSubject<ConnectionState>.seeded(
    ConnectionState.connected,
  );

  final Map<String, void Function(Uint8List)> subscribers = {};

  final Map<int, int> _intResponses = {};

  final Map<int, Queue<int>> _intResponseQueues = {};

  final Map<int, List<int>> _rawResponses = {};

  final Map<int, Queue<List<int>>> _rawResponseQueues = {};

  /// Each entry is either a [Uint8List] payload to return or an error to throw.
  final Map<String, Queue<Object>> _readQueue = {};
  final Queue<Uint8List> _firmwareMapResponses = Queue<Uint8List>();

  final Set<int> failMmrReadsForAddresses = {};

  final Set<int> failMmrWritesForAddresses = {};

  Duration? requestedStateSleepWriteTimeout;
  bool firmwareMapReadUnavailable = false;
  bool firmwareMapReadNotReadable = false;
  int firmwareMapReadCalls = 0;

  final Map<int, int> failMmrWriteOrdinalForAddresses = {};

  final Map<int, int> _mmrWriteCounts = {};

  int connectCalls = 0;
  int disconnectCalls = 0;
  int connectionGeneration = 0;
  final Stopwatch traceClock = Stopwatch()..start();
  final List<String> trace = [];

  final List<FakeBleWrite> writes = [];

  void recordTrace(String event) {
    if (!traceEnabled || trace.length >= maxTraceEntries) return;
    trace.add(
      '${traceClock.elapsedMicroseconds}us '
      'generation=$connectionGeneration $event',
    );
  }

  String _endpointName(String characteristicUUID) {
    for (final endpoint in Endpoint.values) {
      if (endpoint.uuid == characteristicUUID) return endpoint.name;
    }
    return characteristicUUID;
  }

  int dropNextMmrResponses = 0;

  final Map<int, List<int>> _wordResponses = {};

  int _mmrResponseHeaderByte(int wordCount) => switch (wordCount) {
    1 => 0x04,
    2 => 0x08,
    3 => 0x0C,
    _ => 0x0A,
  };

  void queueMmrResponseInt(MmrAddress item, int value) {
    _intResponses[item.address] = value;
  }

  void queuePaletteHydrationResponses() {
    for (final addr in [0x00803898, 0x0080389C, 0x008038A0, 0x008038A4]) {
      _intResponses[addr] = 0;
    }
  }

  void queueMmrResponseIntSequence(MmrAddress item, List<int> values) {
    _intResponseQueues.putIfAbsent(item.address, Queue.new).addAll(values);
  }

  void queueMmrResponseWords(MmrAddress startItem, List<int> values) {
    assert(values.length <= 4, 'MMR frame holds at most 4 words');
    _wordResponses[startItem.address] = List<int>.of(values);
  }

  void queueMmrResponseRaw(MmrAddress item, List<int> payload) {
    _rawResponses[item.address] = payload;
  }

  void queueMmrResponseRawSequence(MmrAddress item, List<List<int>> payloads) {
    _rawResponseQueues.putIfAbsent(item.address, Queue.new).addAll(payloads);
  }

  void queueRead(String characteristicUUID, Uint8List bytes) {
    _readQueue.putIfAbsent(characteristicUUID, Queue<Object>.new).add(bytes);
  }

  /// Throws [error] from the next `read()` on [characteristicUUID], in order
  /// with any [queueRead] payloads.
  void queueReadError(String characteristicUUID, Object error) {
    _readQueue.putIfAbsent(characteristicUUID, Queue<Object>.new).add(error);
  }

  void queueFirmwareMapResponse(List<int> bytes) {
    _firmwareMapResponses.add(Uint8List.fromList(bytes));
  }

  void emitFirmwareMapResponse(List<int> bytes) {
    subscribers[Endpoint.fwMapRequest.uuid]?.call(Uint8List.fromList(bytes));
  }

  void emitNotification(Endpoint endpoint, List<int> bytes) {
    subscribers[endpoint.uuid]?.call(Uint8List.fromList(bytes));
  }

  MachineState? get lastRequestedState {
    for (final w in writes.reversed) {
      if (w.characteristicUUID != Endpoint.requestedState.uuid) continue;
      if (w.data.isEmpty) continue;
      final stateEnum = De1StateEnum.fromHexValue(w.data[0]);
      for (final ms in MachineState.values) {
        if (De1StateEnum.fromMachineState(ms) == stateEnum) return ms;
      }
      return null;
    }
    return null;
  }

  @override
  String get id => 'fake-ble';

  @override
  String get name => 'FakeBle';

  @override
  Stream<ConnectionState> get connectionState => _connState.stream;

  void emitConnectionState(ConnectionState state) => _connState.add(state);

  @override
  Future<ConnectionState> getConnectionState() async {
    recordTrace('stale-link-probe state=${_connState.value.name}');
    return _connState.value;
  }

  @override
  Future<void> connect() async {
    connectCalls++;
    connectionGeneration++;
    recordTrace('connect');
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    recordTrace('disconnect');
  }

  @override
  Future<List<String>> discoverServices() async => [de1ServiceUUID];

  @override
  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  }) async {
    recordTrace('read endpoint=${_endpointName(characteristicUUID)}');
    if (characteristicUUID == Endpoint.fwMapRequest.uuid) {
      firmwareMapReadCalls++;
    }
    if (characteristicUUID == Endpoint.fwMapRequest.uuid &&
        (firmwareMapReadUnavailable || firmwareMapReadNotReadable)) {
      throw const GattAttributeUnavailableException(
        operation: 'read',
        path: 'fwMapRequest',
      );
    }
    final q = _readQueue[characteristicUUID];
    if (q != null && q.isNotEmpty) {
      final next = q.removeFirst();
      if (next is Uint8List) return next;
      throw next;
    }
    return Uint8List(20);
  }

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    beforeDispatch();
    await write(serviceUUID, characteristicUUID, data, timeout: timeout);
  }

  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {
    recordTrace('subscribe endpoint=${_endpointName(characteristicUUID)}');
    subscribers[characteristicUUID] = callback;
  }

  @override
  Future<void> setTransportPriority(bool prioritized) async {}

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    recordTrace(
      'write endpoint=${_endpointName(characteristicUUID)} '
      'withResponse=$withResponse',
    );
    writes.add((
      characteristicUUID: characteristicUUID,
      data: data,
      withResponse: withResponse,
    ));

    if (characteristicUUID == Endpoint.requestedState.uuid &&
        data.length == 1 &&
        data[0] ==
            De1StateEnum.fromMachineState(MachineState.sleeping).hexValue &&
        requestedStateSleepWriteTimeout != null) {
      await Completer<void>().future.timeout(requestedStateSleepWriteTimeout!);
    }

    if (characteristicUUID == Endpoint.fwMapRequest.uuid &&
        _firmwareMapResponses.isNotEmpty) {
      final response = _firmwareMapResponses.removeFirst();
      final callback = subscribers[Endpoint.fwMapRequest.uuid];
      if (callback != null) scheduleMicrotask(() => callback(response));
    }

    if (characteristicUUID != Endpoint.readFromMMR.uuid) {
      if (characteristicUUID == Endpoint.writeToMMR.uuid && data.length >= 4) {
        for (final addr in failMmrWritesForAddresses) {
          final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
          if (bytes.getUint8(1) == data[1] &&
              bytes.getUint8(2) == data[2] &&
              bytes.getUint8(3) == data[3]) {
            throw StateError(
              'simulated MMR write failure for 0x'
              '${addr.toRadixString(16)}',
            );
          }
        }
        for (final entry in failMmrWriteOrdinalForAddresses.entries) {
          final addr = entry.key;
          final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
          if (bytes.getUint8(1) == data[1] &&
              bytes.getUint8(2) == data[2] &&
              bytes.getUint8(3) == data[3]) {
            final count = (_mmrWriteCounts[addr] ?? 0) + 1;
            _mmrWriteCounts[addr] = count;
            if (count == entry.value) {
              throw StateError(
                'simulated MMR write $count failure for 0x'
                '${addr.toRadixString(16)}',
              );
            }
          }
        }
      }
      return;
    }
    if (data.length < 4) return;
    for (final addr in failMmrReadsForAddresses) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == data[1] &&
          bytes.getUint8(2) == data[2] &&
          bytes.getUint8(3) == data[3]) {
        throw StateError(
          'simulated MMR read failure for 0x'
          '${addr.toRadixString(16)}',
        );
      }
    }
    if (dropNextMmrResponses > 0) {
      dropNextMmrResponses--;
      return;
    }
    final addrMid1 = data[1];
    final addrMid2 = data[2];
    final addrLow = data[3];

    int? matchedRawQueueAddr;
    for (final addr in _rawResponseQueues.keys) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == addrMid1 &&
          bytes.getUint8(2) == addrMid2 &&
          bytes.getUint8(3) == addrLow) {
        matchedRawQueueAddr = addr;
        break;
      }
    }
    if (matchedRawQueueAddr != null) {
      final queue = _rawResponseQueues[matchedRawQueueAddr]!;
      if (queue.isNotEmpty) {
        final payload = queue.removeFirst();
        if (queue.isEmpty) _rawResponseQueues.remove(matchedRawQueueAddr);
        final resp = Uint8List(20);
        resp[0] = data[0];
        resp[1] = addrMid1;
        resp[2] = addrMid2;
        resp[3] = addrLow;
        for (var i = 0; i < payload.length && i + 4 < 20; i++) {
          resp[i + 4] = payload[i];
        }
        final cb = subscribers[Endpoint.readFromMMR.uuid];
        if (cb != null) {
          scheduleMicrotask(() => cb(resp));
        }
        return;
      }
      _rawResponseQueues.remove(matchedRawQueueAddr);
    }

    int? matchedRawAddr;
    for (final addr in _rawResponses.keys) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == addrMid1 &&
          bytes.getUint8(2) == addrMid2 &&
          bytes.getUint8(3) == addrLow) {
        matchedRawAddr = addr;
        break;
      }
    }
    if (matchedRawAddr != null) {
      final payload = _rawResponses.remove(matchedRawAddr)!;
      final resp = Uint8List(20);
      resp[0] = data[0];
      resp[1] = addrMid1;
      resp[2] = addrMid2;
      resp[3] = addrLow;
      for (var i = 0; i < payload.length && i + 4 < 20; i++) {
        resp[i + 4] = payload[i];
      }
      final cb = subscribers[Endpoint.readFromMMR.uuid];
      if (cb != null) {
        scheduleMicrotask(() => cb(resp));
      }
      return;
    }

    int? matchedWordsAddr;
    for (final addr in _wordResponses.keys) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == addrMid1 &&
          bytes.getUint8(2) == addrMid2 &&
          bytes.getUint8(3) == addrLow) {
        matchedWordsAddr = addr;
        break;
      }
    }
    if (matchedWordsAddr != null) {
      final values = _wordResponses.remove(matchedWordsAddr)!;
      final resp = Uint8List(20);
      final view = ByteData.sublistView(resp);
      view.setUint8(0, _mmrResponseHeaderByte(values.length));
      view.setUint8(1, addrMid1);
      view.setUint8(2, addrMid2);
      view.setUint8(3, addrLow);
      for (var i = 0; i < values.length; i++) {
        view.setInt32(4 + 4 * i, values[i], Endian.little);
      }
      final cb = subscribers[Endpoint.readFromMMR.uuid];
      if (cb != null) {
        scheduleMicrotask(() => cb(resp));
      }
      return;
    }

    for (final addr in _intResponseQueues.keys) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == addrMid1 &&
          bytes.getUint8(2) == addrMid2 &&
          bytes.getUint8(3) == addrLow) {
        final queue = _intResponseQueues[addr]!;
        if (queue.isNotEmpty) {
          final value = queue.removeFirst();
          if (queue.isEmpty) _intResponseQueues.remove(addr);
          final resp = Uint8List(20);
          final view = ByteData.sublistView(resp);
          view.setUint8(0, _mmrResponseHeaderByte(1));
          view.setUint8(1, addrMid1);
          view.setUint8(2, addrMid2);
          view.setUint8(3, addrLow);
          view.setInt32(4, value, Endian.little);
          final cb = subscribers[Endpoint.readFromMMR.uuid];
          if (cb != null) {
            scheduleMicrotask(() => cb(resp));
          }
          return;
        }
      }
    }

    int? matchedAddr;
    for (final addr in _intResponses.keys) {
      final bytes = ByteData(4)..setInt32(0, addr, Endian.big);
      if (bytes.getUint8(1) == addrMid1 &&
          bytes.getUint8(2) == addrMid2 &&
          bytes.getUint8(3) == addrLow) {
        matchedAddr = addr;
        break;
      }
    }
    if (matchedAddr == null) {
      final featureCaps = ByteData(4)
        ..setInt32(0, BengleMmr.featureCaps.address, Endian.big);
      if (featureCaps.getUint8(1) == addrMid1 &&
          featureCaps.getUint8(2) == addrMid2 &&
          featureCaps.getUint8(3) == addrLow) {
        final cb = subscribers[Endpoint.readFromMMR.uuid];
        if (cb != null) {
          scheduleMicrotask(() {
            final resp = Uint8List(20);
            final view = ByteData.sublistView(resp);
            view.setUint8(0, _mmrResponseHeaderByte(1));
            view.setUint8(1, addrMid1);
            view.setUint8(2, addrMid2);
            view.setUint8(3, addrLow);
            cb(resp);
          });
        }
      }
      return;
    }
    final value = _intResponses.remove(matchedAddr)!;
    final resp = Uint8List(20);
    final view = ByteData.sublistView(resp);
    view.setUint8(0, _mmrResponseHeaderByte(1));
    view.setUint8(1, addrMid1);
    view.setUint8(2, addrMid2);
    view.setUint8(3, addrLow);
    view.setInt32(4, value, Endian.little);
    final cb = subscribers[Endpoint.readFromMMR.uuid];
    if (cb != null) {
      scheduleMicrotask(() => cb(resp));
    }
  }

  void queueOnConnectResponses({
    int v13Model = 1,
    int ghcInfo = 0,
    int serialN = 12345,
    int cpuFirmwareBuild = 1300,
    int heaterV = 230,
    int refillKitPresent = 0,
    // calFlowEst has a read scale of 0.001, so raw 1000 is 1.0.
    int calFlowEst = 1000,
    // ProfileModeCaps, read on every Bengle connect. Default 0 (unsupported)
    // mirrors stock firmware / a stock DE1 so existing tests answer the read
    // instantly instead of eating the fail-closed read timeout; a test for the
    // new pump modes passes 0x3 (Power|Lever) or 0x7 (+HOLD).
    int profileModeCaps = 0,
  }) {
    queueMmrResponseInt(MMRItem.v13Model, v13Model);
    queueMmrResponseInt(MMRItem.ghcInfo, ghcInfo);
    queueMmrResponseInt(MMRItem.serialN, serialN);
    queueMmrResponseInt(MMRItem.cpuFirmwareBuild, cpuFirmwareBuild);
    queueMmrResponseInt(MMRItem.heaterV, heaterV);
    queueMmrResponseInt(MMRItem.refillKitPresent, refillKitPresent);
    queueMmrResponseInt(MMRItem.calFlowEst, calFlowEst);
    queueMmrResponseInt(MMRItem.profileModeCaps, profileModeCaps);
  }

  @override
  Future<void> dispose() async => _connState.close();
}
