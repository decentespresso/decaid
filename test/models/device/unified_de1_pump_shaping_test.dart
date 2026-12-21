import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/pump_shaping.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/mmr_address.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/errors.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/profile_upload_transport.dart';

class _CurveShaperProbeAddress implements MmrAddress {
  const _CurveShaperProbeAddress();

  @override
  int get address => 0x00803974;

  @override
  int get length => 4;

  @override
  String get name => 'CurveShaperLatched';

  @override
  MmrValueKind get kind => MmrValueKind.int32;

  @override
  double get readScale => 1.0;

  @override
  double get writeScale => 1.0;

  @override
  int? get min => null;

  @override
  int? get max => null;
}

const _probe = _CurveShaperProbeAddress();

bool _isProbeRead(String characteristicUUID, Uint8List data) =>
    characteristicUUID == Endpoint.readFromMMR.uuid &&
    data.length >= 4 &&
    data[1] == 0x80 &&
    data[2] == 0x39 &&
    data[3] == 0x74;

class _ScriptedProbeResponseTransport extends ProfileUploadBleTransport {
  _ScriptedProbeResponseTransport(this.response);

  final List<int>? response;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (_isProbeRead(characteristicUUID, data)) {
      writes.add((
        characteristicUUID: characteristicUUID,
        data: data,
        withResponse: withResponse,
      ));
      final callback = subscribers[characteristicUUID];
      final response = this.response;
      if (response != null && callback != null) {
        scheduleMicrotask(() => callback(Uint8List.fromList(response)));
      }
      return;
    }
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
  }
}

const List<ProfileStep> _pressureSteps = [
  ProfileStepPressure(
    name: 'preinfuse',
    transition: TransitionType.fast,
    volume: 0,
    seconds: 10,
    temperature: 92,
    sensor: TemperatureSensor.coffee,
    pressure: 3,
    limiter: StepLimiter(value: 8, range: 2),
  ),
  ProfileStepPressure(
    name: 'pour',
    transition: TransitionType.smooth,
    volume: 36,
    seconds: 30,
    temperature: 92,
    sensor: TemperatureSensor.coffee,
    pressure: 9,
    limiter: StepLimiter(value: 8, range: 2),
  ),
];

Profile _profile({
  PumpShaping? pumpShaping,
  String title = 'PumpShaping upload test',
  List<ProfileStep> steps = _pressureSteps,
}) => Profile(
  version: '2',
  title: title,
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: steps,
  targetVolumeCountStart: 0,
  tankTemperature: 93,
  pumpShaping: pumpShaping,
);

PumpShaping _canaryShaper() => PumpShaping(
  pumpCurve: PumpCurve([
    PumpCurvePoint(pressure: 1, flow: 20),
    PumpCurvePoint(pressure: 3, flow: 12),
    PumpCurvePoint(pressure: 6, flow: 6),
    PumpCurvePoint(pressure: 9, flow: 5),
    PumpCurvePoint(pressure: 12, flow: 4),
  ]),
  smoothing: StepSmoothing(
    fastFlowTimeConstant: 0.5,
    fastPressureTimeConstant: 0.5,
    extraFastPressureFilter: 0,
    smoothPressureRamp: 0.5,
    smoothFlowRamp: 0.5,
  ),
);

int _probeWord(int flagsByte) {
  final unsigned = (flagsByte & 0xff) << 24;
  return unsigned >= 0x80000000 ? unsigned - 0x100000000 : unsigned;
}

void _queueProbeFlags(ProfileUploadBleTransport transport, int flagsByte) {
  transport.queueMmrResponseInt(_probe, _probeWord(flagsByte));
}

Future<Bengle> _connectBengle(ProfileUploadBleTransport transport) async {
  final bengle = Bengle(transport: transport);
  transport.queueDeviceInitResponses(v13Model: 128);
  await bengle.onConnect();
  transport.writes.clear();
  return bengle;
}

Future<UnifiedDe1> _connectDe1(ProfileUploadBleTransport transport) async {
  final de1 = UnifiedDe1(transport: transport);
  transport.queueDeviceInitResponses(v13Model: 1);
  await de1.onConnect();
  transport.writes.clear();
  return de1;
}

List<List<int>> _probeReads(FakeBleTransport transport) => [
  for (final write in transport.writes)
    if (write.characteristicUUID == Endpoint.readFromMMR.uuid)
      write.data.toList(),
];

List<List<int>> _slotPayloads(FakeBleTransport transport) => [
  for (final payload in bleProfilePayloads(transport))
    if (_isSlotPayload(payload)) payload.bytes,
];

bool _isSlotPayload(ProfilePayload payload) =>
    payload.kind == ProfilePayloadKind.frame &&
    payload.bytes.isNotEmpty &&
    payload.bytes.first >= 21 &&
    payload.bytes.first <= 24;

List<int> _frameIndices(FakeBleTransport transport) => [
  for (final payload in bleProfilePayloads(transport))
    if (payload.kind == ProfilePayloadKind.frame) payload.bytes.first,
];

List<int> _frameIndicesOf(List<ProfilePayload> payloads) => [
  for (final payload in payloads)
    if (payload.kind == ProfilePayloadKind.frame) payload.bytes.first,
];

int _mmrAddress(List<int> frame) =>
    (frame[1] << 16) | (frame[2] << 8) | frame[3];

void main() {
  group('Bengle CurveShaper v2 upload', () {
    test('canary G2 shape writes exact four slot packets after steps and before tail', () async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);
      _queueProbeFlags(transport, 0x02);

      await bengle.setProfile(_profile(pumpShaping: _canaryShaper()));

      final probeReads = _probeReads(transport);
      expect(probeReads, hasLength(1));
      expect(probeReads.single, hasLength(20));
      expect(
        probeReads.single[0],
        0,
        reason: 'length=0 reads the first 4-byte word only',
      );
      expect(probeReads.single.sublist(1, 4), [
        0x80,
        0x39,
        0x74,
      ], reason: 'MMR 66 lives at 0x00803974');
      expect(
        transport.writes.first.characteristicUUID,
        Endpoint.readFromMMR.uuid,
        reason: 'the support probe must run before the header write',
      );

      final payloads = bleProfilePayloads(transport);
      expect(payloads.first.kind, ProfilePayloadKind.header);
      expect(payloads.first.bytes, [2, 2, 0, 0, 120]);
      expect(_frameIndices(transport), [0, 1, 32, 33, 21, 22, 23, 24, 2]);
      expect(payloads.last.bytes, [
        2,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ], reason: 'tail remains the ordinary step count and padding');

      expect(_slotPayloads(transport), [
        [0x15, 0x02, 0x05, 0x19, 0x19, 0x19, 0x0a, 0xc8],
        [0x16, 0x1e, 0x78, 0x3c, 0x3c, 0x5a, 0x32, 0x78],
        [0x17, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        [0x18, 0x00, 0x19, 0x00, 0x00, 0x00, 0x00, 0x00],
      ]);

      final slotWrites = transport.writes.where(
        (w) =>
            w.characteristicUUID == Endpoint.frameWrite.uuid &&
            w.data.isNotEmpty &&
            w.data.first >= 21 &&
            w.data.first <= 24,
      );
      expect(slotWrites, hasLength(4));
      for (final write in slotWrites) {
        expect(write.withResponse, isTrue);
        expect(write.data, hasLength(8));
      }

      final mmrWrites = [
        for (final write in transport.writes)
          if (write.characteristicUUID == Endpoint.writeToMMR.uuid) write.data,
      ];
      expect(mmrWrites, hasLength(1));
      expect(_mmrAddress(mmrWrites.single), MMRItem.tankTemp.address);
    });

    test(
      'shaped upload keeps header, step, limiter and tail frames byte-for-byte',
      () async {
        final baselineTransport = ProfileUploadBleTransport();
        addTearDown(baselineTransport.dispose);
        final baselineBengle = await _connectBengle(baselineTransport);
        await baselineBengle.setProfile(_profile());
        final baseline = bleProfilePayloads(baselineTransport);

        final shapedTransport = ProfileUploadBleTransport();
        addTearDown(shapedTransport.dispose);
        final shapedBengle = await _connectBengle(shapedTransport);
        _queueProbeFlags(shapedTransport, 0x02);
        await shapedBengle.setProfile(_profile(pumpShaping: _canaryShaper()));
        final shaped = bleProfilePayloads(shapedTransport);

        final shapedWithoutSlots = [
          for (final payload in shaped)
            if (!_isSlotPayload(payload)) payload,
        ];
        expect(shapedWithoutSlots, hasLength(baseline.length));
        expect(
          shapedWithoutSlots.map((payload) => payload.kind).toList(),
          baseline.map((payload) => payload.kind).toList(),
        );
        expect(
          shapedWithoutSlots.map((payload) => payload.bytes).toList(),
          baseline.map((payload) => payload.bytes).toList(),
        );
        expect(_probeReads(baselineTransport), isEmpty);
        expect(_probeReads(shapedTransport), hasLength(1));
      },
    );

    test('support flag is payload byte 3 bit 1 only; other bits do not advertise support', () async {
      const cases = {0x00: false, 0x01: false, 0x03: true, 0xfd: false};
      for (final entry in cases.entries) {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, entry.key);

        await bengle.setProfile(_profile(pumpShaping: _canaryShaper()));

        final reason = 'flags byte 0x${entry.key.toRadixString(16)}';
        expect(_probeReads(transport), hasLength(1), reason: reason);
        if (entry.value) {
          expect(_slotPayloads(transport), hasLength(4), reason: reason);
          expect(_frameIndices(transport), [
            0,
            1,
            32,
            33,
            21,
            22,
            23,
            24,
            2,
          ], reason: reason);
        } else {
          expect(_slotPayloads(transport), isEmpty, reason: reason);
          expect(_frameIndices(transport), [0, 1, 32, 33, 2], reason: reason);
          expect(bleProfilePayloads(transport).first.bytes, [
            2,
            2,
            0,
            0,
            120,
          ], reason: reason);
          expect(bleProfilePayloads(transport).last.bytes, [
            2,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
          ], reason: reason);
        }
      }
    });

    test('DE1 shaped and Bengle unshaped uploads never probe or write pump shaping slots', () async {
      final de1Transport = ProfileUploadBleTransport();
      addTearDown(de1Transport.dispose);
      final de1 = await _connectDe1(de1Transport);
      await de1.setProfile(_profile(pumpShaping: _canaryShaper()));
      expect(_probeReads(de1Transport), isEmpty);
      expect(_slotPayloads(de1Transport), isEmpty);
      expect(bleProfilePayloads(de1Transport).first.bytes[0], 1);
      expect(_frameIndices(de1Transport), [0, 1, 32, 33, 2]);

      final bengleTransport = ProfileUploadBleTransport();
      addTearDown(bengleTransport.dispose);
      final bengle = await _connectBengle(bengleTransport);
      await bengle.setProfile(_profile());
      expect(_probeReads(bengleTransport), isEmpty);
      expect(_slotPayloads(bengleTransport), isEmpty);
      expect(bleProfilePayloads(bengleTransport).first.bytes[0], 2);
      expect(_frameIndices(bengleTransport), [0, 1, 32, 33, 2]);
    });

    test('probe transport failure sends no header and retry re-uploads complete shaped sequence', () async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);
      final shaped = _profile(pumpShaping: _canaryShaper());
      transport.failMmrReadsForAddresses.add(_probe.address);

      await expectLater(bengle.setProfile(shaped), throwsA(isA<StateError>()));

      expect(_probeReads(transport), hasLength(1));
      expect(bleProfilePayloads(transport), isEmpty);
      expect(_slotPayloads(transport), isEmpty);
      expect(transport.writes, hasLength(1));
      final writesAfterFailure = transport.writes.length;

      transport.failMmrReadsForAddresses.clear();
      _queueProbeFlags(transport, 0x02);
      await bengle.setProfile(shaped);

      expect(_probeReads(transport), hasLength(2));
      expect(_frameIndices(transport), [0, 1, 32, 33, 21, 22, 23, 24, 2]);
      expect(_slotPayloads(transport), hasLength(4));
      expect(transport.writes.length, greaterThan(writesAfterFailure));
    });

    test('probe timeout throws before header and does not retry the optional probe', () async {
      final transport = _ScriptedProbeResponseTransport(null);
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);

      await expectLater(
        bengle.setProfile(_profile(pumpShaping: _canaryShaper())),
        throwsA(isA<MmrTimeoutException>()),
      );

      final probeReads = _probeReads(transport);
      expect(probeReads, hasLength(1));
      expect(probeReads.single[0], 0);
      expect(probeReads.single.sublist(1, 4), [0x80, 0x39, 0x74]);
      expect(bleProfilePayloads(transport), isEmpty);
      expect(_slotPayloads(transport), isEmpty);
    });

    test(
      'malformed short probe response throws before header and sends no slots',
      () async {
        const shortResponse = [0x04, 0x80, 0x39, 0x74];
        final transport = _ScriptedProbeResponseTransport(shortResponse);
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);

        await expectLater(
          bengle.setProfile(_profile(pumpShaping: _canaryShaper())),
          throwsA(isA<StateError>()),
        );

        expect(_probeReads(transport), hasLength(1));
        expect(bleProfilePayloads(transport), isEmpty);
        expect(_slotPayloads(transport), isEmpty);
      },
    );

    test('malformed probe declared length rejects before header even with 0x02 at index 7', () async {
      for (final declared in [0, 8]) {
        final response = List<int>.filled(20, 0);
        response[0] = declared;
        response[1] = 0x80;
        response[2] = 0x39;
        response[3] = 0x74;
        response[7] = 0x02;
        final transport = _ScriptedProbeResponseTransport(response);
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);

        await expectLater(
          bengle.setProfile(_profile(pumpShaping: _canaryShaper())),
          throwsA(
            isA<StateError>().having(
              (error) => error.message.toString(),
              'message',
              allOf(contains('declared'), contains('$declared')),
            ),
          ),
          reason:
              'malformed-length: declared $declared payload bytes with '
              '0x02 at index 7 must be rejected before header',
        );

        expect(
          _probeReads(transport),
          hasLength(1),
          reason:
              'malformed-length: declared $declared response must issue '
              'exactly one gated probe read',
        );
        expect(
          bleProfilePayloads(transport),
          isEmpty,
          reason:
              'malformed-length: declared $declared must abort before '
              'the header frame',
        );
        expect(
          _slotPayloads(transport),
          isEmpty,
          reason:
              'malformed-length: declared $declared must not send pump '
              'shaping slots',
        );
      }
    });

    test(
      'valid declared length with support only in trailing padding falls back',
      () async {
        final response = List<int>.filled(20, 0);
        response[0] = 0x04;
        response[1] = 0x80;
        response[2] = 0x39;
        response[3] = 0x74;
        response[8] = 0x02;
        response[11] = 0x02;
        final transport = _ScriptedProbeResponseTransport(response);
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);

        await bengle.setProfile(_profile(pumpShaping: _canaryShaper()));

        expect(
          _probeReads(transport),
          hasLength(1),
          reason:
              'trailing-padding: valid one-word probe response must issue '
              'the gated read',
        );
        expect(
          _slotPayloads(transport),
          isEmpty,
          reason:
              'trailing-padding: 0x02 beyond the declared payload word '
              'must not enable pump shaping slots',
        );
        expect(
          _frameIndices(transport),
          [0, 1, 32, 33, 2],
          reason:
              'trailing-padding: fallback must upload the ordinary profile '
              'sequence',
        );
      },
    );

    test(
      'valid eight-byte one-word probe response reads flags from index 7',
      () async {
        const response = [0x04, 0x80, 0x39, 0x74, 0x00, 0x00, 0x00, 0x02];
        final transport = _ScriptedProbeResponseTransport(response);
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);

        await bengle.setProfile(_profile(pumpShaping: _canaryShaper()));

        expect(_slotPayloads(transport), [
          [0x15, 0x02, 0x05, 0x19, 0x19, 0x19, 0x0a, 0xc8],
          [0x16, 0x1e, 0x78, 0x3c, 0x3c, 0x5a, 0x32, 0x78],
          [0x17, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x18, 0x00, 0x19, 0x00, 0x00, 0x00, 0x00, 0x00],
        ]);
      },
    );

    test('shape change rewrites slots and clearing shape uploads ordinary frames without probe or slots', () async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);

      final first = _profile(
        title: 'Shape change',
        pumpShaping: _canaryShaper(),
      );
      _queueProbeFlags(transport, 0x02);
      await bengle.setProfile(first);
      expect(_slotPayloads(transport), hasLength(4));
      final payloadCountAfterFirst = bleProfilePayloads(transport).length;

      final secondShaper = PumpShaping(
        pumpCurve: PumpCurve([PumpCurvePoint(pressure: 2, flow: 15)]),
        smoothing: StepSmoothing(
          flowDirection: SmoothingDirection.rise,
          pressureDirection: SmoothingDirection.fall,
          fastFlowTimeConstant: 1.0,
          fastPressureTimeConstant: 0.5,
          extraFastPressureFilter: 0.24,
          smoothPressureRamp: 0.5,
          smoothFlowRamp: 1.5,
        ),
      );
      final second = _profile(title: 'Shape change', pumpShaping: secondShaper);
      _queueProbeFlags(transport, 0x02);
      await bengle.setProfile(second);

      final payloadsAfterSecond = bleProfilePayloads(transport);
      final secondPayloads = payloadsAfterSecond.sublist(
        payloadCountAfterFirst,
      );
      expect(_probeReads(transport), hasLength(2));
      expect(_frameIndicesOf(secondPayloads), [
        0,
        1,
        32,
        33,
        21,
        22,
        23,
        24,
        2,
      ]);
      expect(
        [
          for (final payload in secondPayloads)
            if (_isSlotPayload(payload)) payload.bytes,
        ],
        [
          [0x15, 0x02, 0x61, 0x32, 0x19, 0x19, 0x14, 0x96],
          [0x16, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x17, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x18, 0x0c, 0x4b, 0x00, 0x00, 0x00, 0x00, 0x00],
        ],
      );

      final payloadCountAfterSecond = payloadsAfterSecond.length;
      await bengle.setProfile(first.copyWith(clearPumpShaping: true));

      final clearPayloads = bleProfilePayloads(transport)
          .sublist(payloadCountAfterSecond);
      expect(
        _probeReads(transport),
        hasLength(2),
        reason: 'clearing a shape must not probe',
      );
      expect(
        clearPayloads.where(_isSlotPayload),
        isEmpty,
        reason: 'clearing uses the ordinary header upload, not a zero block',
      );
      expect(_frameIndicesOf(clearPayloads), [0, 1, 32, 33, 2]);
      expect(clearPayloads.first.bytes, [
        2,
        2,
        0,
        0,
        120,
      ], reason: 'ordinary v2 header upload clears machine slots');
    });

    test('shaped upload rejects step counts outside 1..20 before header once support is confirmed', () async {
      for (final stepCount in [0, 21]) {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, 0x02);
        final steps = List<ProfileStep>.filled(stepCount, _pressureSteps.first);

        await expectLater(
          bengle.setProfile(
            _profile(
              title: 'Slot bounds $stepCount',
              steps: steps,
              pumpShaping: _canaryShaper(),
            ),
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message.toString(),
              'message',
              allOf(contains('1..20'), contains('$stepCount')),
            ),
          ),
          reason:
              'slot-bounds: shaped upload with $stepCount steps must be '
              'rejected before the header frame',
        );

        expect(
          _probeReads(transport),
          hasLength(1),
          reason:
              'slot-bounds: $stepCount-step shaped upload must probe '
              'support before rejecting',
        );
        expect(
          bleProfilePayloads(transport),
          isEmpty,
          reason:
              'slot-bounds: $stepCount steps must abort before the header '
              'frame',
        );
        expect(
          _slotPayloads(transport),
          isEmpty,
          reason:
              'slot-bounds: $stepCount steps must not send pump shaping '
              'slots',
        );
        expect(
          transport.writes.where(
            (w) => w.characteristicUUID == Endpoint.writeToMMR.uuid,
          ),
          isEmpty,
          reason:
              'slot-bounds: $stepCount steps must not write tank '
              'temperature after the rejected upload',
        );
      }
    });

    test('unsupported shaped uploads keep arbitrary step counts without slots or bounds rejection', () async {
      for (final stepCount in [0, 21]) {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, 0x00);
        final steps = List<ProfileStep>.filled(stepCount, _pressureSteps.first);

        await bengle.setProfile(
          _profile(
            title: 'Unsupported $stepCount',
            steps: steps,
            pumpShaping: _canaryShaper(),
          ),
        );

        final payloads = bleProfilePayloads(transport);
        expect(
          _probeReads(transport),
          hasLength(1),
          reason:
              'unsupported-bounds: shaped $stepCount-step upload still '
              'probes once',
        );
        expect(
          _frameIndices(transport),
          [
            for (var i = 0; i < stepCount; i++) i,
            for (var i = 0; i < stepCount; i++) 32 + i,
            stepCount,
          ],
          reason:
              'unsupported-bounds: $stepCount steps without support must '
              'write no slots',
        );
        expect(
          payloads.first.bytes[1],
          stepCount,
          reason:
              'unsupported-bounds: old firmware keeps uploading '
              '$stepCount steps',
        );
        expect(
          payloads.last.bytes.first,
          stepCount,
          reason:
              'unsupported-bounds: tail keeps $stepCount as ordinary '
              'step count',
        );
      }
    });

    test(
      'twenty steps upload shaped slots then tail 20 before tank write',
      () async {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, 0x02);
        final steps = List<ProfileStep>.filled(20, _pressureSteps.first);

        await bengle.setProfile(
          _profile(
            title: 'Twenty steps',
            steps: steps,
            pumpShaping: _canaryShaper(),
          ),
        );

        expect(
          _slotPayloads(transport),
          hasLength(4),
          reason: 'boundary: 20 steps is inside the 1..20 shaped upload range',
        );
        expect(
          _frameIndices(transport),
          [
            for (var i = 0; i < 20; i++) i,
            for (var i = 0; i < 20; i++) 32 + i,
            21,
            22,
            23,
            24,
            20,
          ],
          reason:
              'boundary: shaped 20-step upload writes slots 21..24 after '
              'extensions and tail 20 after slots',
        );
        final payloads = bleProfilePayloads(transport);
        expect(payloads.first.bytes, [
          2,
          20,
          0,
          0,
          120,
        ], reason: 'boundary: header declares 20 steps');
        expect(payloads.last.bytes, [
          20,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ], reason: 'boundary: tail frame uses step count 20');
        final tailIndex = transport.writes.indexWhere(
          (w) =>
              w.characteristicUUID == Endpoint.frameWrite.uuid &&
              w.data.isNotEmpty &&
              w.data.first == 20 &&
              w.data.length == 8,
        );
        final tankIndex = transport.writes.indexWhere(
          (w) => w.characteristicUUID == Endpoint.writeToMMR.uuid,
        );
        expect(
          tankIndex,
          greaterThan(tailIndex),
          reason: 'boundary: tail 20 frame must precede the tank MMR write',
        );
      },
    );

    test(
      'direction bits encode flow in bits 6-7 and pressure in bits 4-5',
      () async {
        const cases = [
          (
            flow: SmoothingDirection.rise,
            pressure: SmoothingDirection.fall,
            points: 3,
            expected: 0x63,
          ),
          (
            flow: SmoothingDirection.fall,
            pressure: SmoothingDirection.rise,
            points: 1,
            expected: 0x91,
          ),
        ];
        for (final entry in cases) {
          final transport = ProfileUploadBleTransport();
          addTearDown(transport.dispose);
          final bengle = await _connectBengle(transport);
          _queueProbeFlags(transport, 0x02);
          final points = [
            for (var i = 0; i < entry.points; i++)
              PumpCurvePoint(pressure: 0.5 + i * 0.5, flow: 20.0 - i),
          ];
          final shaper = PumpShaping(
            pumpCurve: PumpCurve(points),
            smoothing: StepSmoothing(
              flowDirection: entry.flow,
              pressureDirection: entry.pressure,
            ),
          );
          await bengle.setProfile(
            _profile(
              title: 'Directions 0x${entry.expected.toRadixString(16)}',
              pumpShaping: shaper,
            ),
          );
          final slots = _slotPayloads(transport);
          expect(slots, hasLength(4));
          expect(
            slots.first.sublist(0, 3),
            [21, 0x02, entry.expected],
            reason:
                'flow ${entry.flow.name}, pressure '
                '${entry.pressure.name}, ${entry.points} points',
          );
        }
      },
    );

    test('all five smoothing times encode independently and smoothing-only shape writes slot 24', () async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);
      _queueProbeFlags(transport, 0x02);

      final shaper = PumpShaping(
        smoothing: StepSmoothing(
          flowDirection: SmoothingDirection.rise,
          pressureDirection: SmoothingDirection.fall,
          fastFlowTimeConstant: 0.5,
          fastPressureTimeConstant: 1.0,
          extraFastPressureFilter: 1.5,
          smoothPressureRamp: 2.0,
          smoothFlowRamp: 2.5,
        ),
      );
      await bengle.setProfile(_profile(pumpShaping: shaper));

      final slots = _slotPayloads(transport);
      expect(slots, hasLength(4));
      expect(slots[0], [21, 0x02, 0x60, 25, 50, 100, 0, 0]);
      expect(slots[1], [22, 0, 0, 0, 0, 0, 0, 0]);
      expect(slots[2], [23, 0, 0, 0, 0, 0, 0, 0]);
      expect(
        slots[3],
        [24, 75, 125, 0, 0, 0, 0, 0],
        reason: 'slot 24 carries filter at byte 21 and smooth flow ramp at 22',
      );
    });

    test(
      'eight pump curve points fill all sixteen ordered pair bytes',
      () async {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, 0x02);

        final shaper = PumpShaping(
          pumpCurve: PumpCurve([
            for (var i = 0; i < 8; i++)
              PumpCurvePoint(pressure: 5.0 + i * 0.5, flow: 20.0 - i),
          ]),
        );
        await bengle.setProfile(_profile(pumpShaping: shaper));

        final slots = _slotPayloads(transport);
        expect(slots, hasLength(4));
        final encoded = [for (final slot in slots) ...slot.sublist(1)];
        expect(encoded, hasLength(28));
        expect(encoded[0], 2);
        expect(encoded[1], 8, reason: 'both directions, eight points');
        expect(encoded.sublist(5, 22), [
          50,
          200,
          55,
          190,
          60,
          180,
          65,
          170,
          70,
          160,
          75,
          150,
          80,
          140,
          85,
          130,
          0,
        ]);
        expect(encoded.sublist(22), everyElement(0));
      },
    );

    test(
      'explicit all-default non-null shape still writes version 2 slots',
      () async {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectBengle(transport);
        _queueProbeFlags(transport, 0x02);

        await bengle.setProfile(_profile(pumpShaping: PumpShaping()));

        expect(_probeReads(transport), hasLength(1));
        expect(_slotPayloads(transport), [
          [0x15, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x16, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x17, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x18, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        ]);
      },
    );

    test('failed slot write aborts before tail and retry re-sends complete shaped sequence', () async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectBengle(transport);
      final shaped = _profile(pumpShaping: _canaryShaper());
      _queueProbeFlags(transport, 0x02);
      transport.failProfileWriteAt = 8;

      await expectLater(bengle.setProfile(shaped), throwsA(isA<StateError>()));

      expect(_probeReads(transport), hasLength(1));
      expect(_slotPayloads(transport), hasLength(3));
      expect(_frameIndices(transport), [0, 1, 32, 33, 21, 22, 23]);
      expect(
        transport.writes.where(
          (w) => w.characteristicUUID == Endpoint.writeToMMR.uuid,
        ),
        isEmpty,
        reason: 'failed slot write must not reach tail or tank write',
      );
      final payloadCountAfterFailure = bleProfilePayloads(transport).length;

      _queueProbeFlags(transport, 0x02);
      await bengle.setProfile(shaped);

      final retryPayloads = bleProfilePayloads(transport)
          .sublist(payloadCountAfterFailure);
      expect(_probeReads(transport), hasLength(2));
      expect(_frameIndicesOf(retryPayloads), [0, 1, 32, 33, 21, 22, 23, 24, 2]);
      expect(
        [
          for (final payload in retryPayloads)
            if (_isSlotPayload(payload)) payload.bytes,
        ],
        [
          [0x15, 0x02, 0x05, 0x19, 0x19, 0x19, 0x0a, 0xc8],
          [0x16, 0x1e, 0x78, 0x3c, 0x3c, 0x5a, 0x32, 0x78],
          [0x17, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
          [0x18, 0x00, 0x19, 0x00, 0x00, 0x00, 0x00, 0x00],
        ],
      );
    });
  });
}
