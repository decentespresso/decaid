import 'dart:async';
import 'dart:typed_data';

import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/mmr_address.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:rxdart/rxdart.dart';

import 'fake_ble_transport.dart';

const bool profileLimiterBaselineEncoding = bool.fromEnvironment(
  'PROFILE_LIMITER_BASELINE',
);

const double uploadDefaultFlowLimit = 8.0;
const double uploadDefaultFlowRange = 1.0;

double profileScale(String machine) => machine == 'bengle' ? 10.0 : 16.0;

int encodeLimiterByte(double value, double scale) =>
    (0.5 + value * scale).toInt();

enum ProfilePayloadKind { header, frame }

class ProfilePayload {
  const ProfilePayload(this.kind, this.bytes);

  final ProfilePayloadKind kind;
  final List<int> bytes;

  @override
  String toString() =>
      '${kind.name}:${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}';
}

class ProfileUploadBleTransport extends FakeBleTransport {
  int? failProfileWriteAt;
  int profileWriteCount = 0;

  final _payloads = StreamController<ProfilePayload>.broadcast();

  Stream<ProfilePayload> get profilePayloads => _payloads.stream;

  final Set<int> _queuedMmrAddresses = {};

  @override
  Future<void> dispose() async {
    await _payloads.close();
    await super.dispose();
  }

  @override
  void queueMmrResponseInt(MmrAddress item, int value) {
    _queuedMmrAddresses.add(item.address);
    super.queueMmrResponseInt(item, value);
  }

  void queueDeviceInitResponses({int v13Model = 1}) {
    queueOnConnectResponses(v13Model: v13Model);
    for (final item in <MmrAddress>[
      BengleMmr.frontLedAwake,
      BengleMmr.frontLedSleep,
      BengleMmr.rearLedAwake,
      BengleMmr.rearLedSleep,
    ]) {
      queueMmrResponseInt(item, 0);
    }
  }

  static bool _isProfile(Endpoint endpoint) =>
      endpoint == Endpoint.headerWrite || endpoint == Endpoint.frameWrite;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    final endpoint = Endpoint.fromUuid(characteristicUUID);
    if (endpoint != null && _isProfile(endpoint)) {
      if (profileWriteCount == failProfileWriteAt) {
        profileWriteCount++;
        failProfileWriteAt = null;
        throw StateError('simulated profile write failure');
      }
      profileWriteCount++;
    }
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
    if (endpoint == Endpoint.headerWrite) {
      _payloads.add(ProfilePayload(ProfilePayloadKind.header, List.of(data)));
    } else if (endpoint == Endpoint.frameWrite) {
      _payloads.add(ProfilePayload(ProfilePayloadKind.frame, List.of(data)));
    }
    _answerUnqueuedMmrRead(endpoint, data);
  }

  void _answerUnqueuedMmrRead(Endpoint? endpoint, Uint8List data) {
    if (endpoint != Endpoint.readFromMMR || data.length < 4) return;
    final address = (data[1] << 16) | (data[2] << 8) | data[3];
    if (_queuedMmrAddresses.contains(address)) return;
    final response = Uint8List(20);
    response[0] = 0x04;
    response[1] = data[1];
    response[2] = data[2];
    response[3] = data[3];
    emitNotification(Endpoint.readFromMMR, response);
  }
}

class ProfileUploadSerialTransport extends SerialTransport {
  final _connState = BehaviorSubject<ConnectionState>.seeded(
    ConnectionState.connected,
  );
  final _readCtl = StreamController<String>.broadcast();
  final _payloads = StreamController<ProfilePayload>.broadcast();

  Stream<ProfilePayload> get profilePayloads => _payloads.stream;

  final List<String> writes = [];

  int? failProfileWriteAt;
  int profileWriteCount = 0;

  final Map<int, int> mmrValues = {};

  void emitConnectionState(ConnectionState state) => _connState.add(state);

  void injectSerial(String chunk) => _readCtl.add(chunk);

  static bool _isProfile(String command) =>
      command.startsWith('<${Endpoint.headerWrite.representation}>') ||
      command.startsWith('<${Endpoint.frameWrite.representation}>');

  @override
  String get id => 'profile-serial';

  @override
  String get name => 'ProfileSerial';

  @override
  Stream<ConnectionState> get connectionState => _connState.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Stream<String> get readStream => _readCtl.stream;

  @override
  Stream<Uint8List> get rawStream => const Stream.empty();

  @override
  Future<void> writeHexCommand(Uint8List command) async {}

  @override
  Future<void> writeCommand(String command) async {
    if (_isProfile(command)) {
      if (profileWriteCount == failProfileWriteAt) {
        profileWriteCount++;
        failProfileWriteAt = null;
        throw StateError('simulated profile write failure');
      }
      profileWriteCount++;
    }
    writes.add(command);
    final payload = _payloadOf(command);
    if (payload != null) _payloads.add(payload);
    _answerMmrRead(command);
  }

  static ProfilePayload? _payloadOf(String command) {
    final headerPrefix = '<${Endpoint.headerWrite.representation}>';
    final framePrefix = '<${Endpoint.frameWrite.representation}>';
    final String hex;
    final ProfilePayloadKind kind;
    if (command.startsWith(headerPrefix)) {
      hex = command.substring(headerPrefix.length);
      kind = ProfilePayloadKind.header;
    } else if (command.startsWith(framePrefix)) {
      hex = command.substring(framePrefix.length);
      kind = ProfilePayloadKind.frame;
    } else {
      return null;
    }
    return ProfilePayload(kind, [
      for (var i = 0; i + 1 < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }

  void _answerMmrRead(String command) {
    final prefix = '<${Endpoint.readFromMMR.representation}>';
    if (!command.startsWith(prefix)) return;
    final hex = command.substring(prefix.length);
    final bytes = [
      for (var i = 0; i + 1 < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    if (bytes.length < 4) return;
    final reply = List<int>.filled(20, 0);
    reply[0] = 0x04;
    reply[1] = bytes[1];
    reply[2] = bytes[2];
    reply[3] = bytes[3];
    final value = mmrValues[(bytes[1] << 16) | (bytes[2] << 8) | bytes[3]] ?? 0;
    reply[4] = value & 0xff;
    reply[5] = (value >> 8) & 0xff;
    reply[6] = (value >> 16) & 0xff;
    reply[7] = (value >> 24) & 0xff;
    injectSerial(
      '[${Endpoint.readFromMMR.representation}]'
      '${reply.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}\n',
    );
  }

  @override
  Future<void> dispose() async {
    await _payloads.close();
    await _connState.close();
    await _readCtl.close();
  }
}

List<ProfilePayload> bleProfilePayloads(FakeBleTransport transport) => transport
    .writes
    .where(
      (w) =>
          w.characteristicUUID == Endpoint.headerWrite.uuid ||
          w.characteristicUUID == Endpoint.frameWrite.uuid,
    )
    .map(
      (w) => ProfilePayload(
        w.characteristicUUID == Endpoint.headerWrite.uuid
            ? ProfilePayloadKind.header
            : ProfilePayloadKind.frame,
        List<int>.of(w.data),
      ),
    )
    .toList();

List<ProfilePayload> serialProfilePayloads(
  ProfileUploadSerialTransport transport,
) {
  final payloads = <ProfilePayload>[];
  for (final command in transport.writes) {
    final headerPrefix = '<${Endpoint.headerWrite.representation}>';
    final framePrefix = '<${Endpoint.frameWrite.representation}>';
    final String hex;
    final ProfilePayloadKind kind;
    if (command.startsWith(headerPrefix)) {
      hex = command.substring(headerPrefix.length);
      kind = ProfilePayloadKind.header;
    } else if (command.startsWith(framePrefix)) {
      hex = command.substring(framePrefix.length);
      kind = ProfilePayloadKind.frame;
    } else {
      continue;
    }
    payloads.add(
      ProfilePayload(kind, [
        for (var i = 0; i + 1 < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]),
    );
  }
  return payloads;
}

ProfilePayload? headerOf(List<ProfilePayload> payloads) {
  for (final payload in payloads) {
    if (payload.kind == ProfilePayloadKind.header) return payload;
  }
  return null;
}

Map<int, List<int>> stepFramesOf(List<ProfilePayload> payloads, int count) {
  final frames = <int, List<int>>{};
  for (final payload in payloads) {
    if (payload.kind != ProfilePayloadKind.frame) continue;
    final index = payload.bytes.first;
    if (index >= count) continue;
    frames[index] = payload.bytes;
  }
  return frames;
}

Map<int, List<int>> extensionFramesOf(List<ProfilePayload> payloads) {
  final frames = <int, List<int>>{};
  for (final payload in payloads) {
    if (payload.kind != ProfilePayloadKind.frame) continue;
    final index = payload.bytes.first;
    if (index < 32) continue;
    frames[index - 32] = payload.bytes.sublist(1);
  }
  return frames;
}

List<int> extensionIndicesOf(List<ProfilePayload> payloads) => [
  for (final payload in payloads)
    if (payload.kind == ProfilePayloadKind.frame && payload.bytes.first >= 32)
      payload.bytes.first,
];

int stepCountOf(List<ProfilePayload> payloads, int segmentOffset) {
  final frames = payloads
      .where((p) => p.kind == ProfilePayloadKind.frame)
      .skip(segmentOffset)
      .toList();
  return frames.isEmpty ? 0 : frames.last.bytes.first;
}

List<int> limiterFrame(int value, int range) => [value, range, 0, 0, 0, 0, 0];

Future<ProfilePayload> awaitProfileEnd(
  Stream<ProfilePayload> payloads,
  int stepCount,
) => payloads.firstWhere(
  (payload) =>
      payload.kind == ProfilePayloadKind.frame &&
      payload.bytes.first == stepCount,
);
