import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_hash.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';

import '../../helpers/profile_upload_transport.dart';

const _de1LimiterBattery = Profile(
  version: '2',
  title: 'limiter battery',
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'p-unset',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
    ProfileStepPressure(
      name: 'p-zero',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0),
    ),
    ProfileStepPressure(
      name: 'p-zero-range-two',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 2.0),
    ),
    ProfileStepPressure(
      name: 'p-zero-range-authored',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0.6),
    ),
    ProfileStepPressure(
      name: 'p-explicit',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 4.0, range: 0.5),
    ),
    ProfileStepPressure(
      name: 'p-explicit-zero-range',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 9.0, range: 0),
    ),
    ProfileStepFlow(
      name: 'f-unset',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
    ProfileStepFlow(
      name: 'f-explicit',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 3.0, range: 0.5),
    ),
    ProfileStepFlow(
      name: 'f-zero',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0),
    ),
    ProfileStepPressure(
      name: 'p-tiny-range',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0.01),
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

const _bengleLimiterBattery = Profile(
  version: '2',
  title: 'limiter battery',
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'p-unset',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
    ProfileStepPressure(
      name: 'p-zero',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0),
    ),
    ProfileStepPressure(
      name: 'p-zero-range-two',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 2.0),
    ),
    ProfileStepPressure(
      name: 'p-zero-range-authored',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0.6),
    ),
    ProfileStepPressure(
      name: 'p-explicit',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 4.0, range: 0.5),
    ),
    ProfileStepPressure(
      name: 'p-explicit-zero-range',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 9.0, range: 0),
    ),
    ProfileStepFlow(
      name: 'f-unset',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
    ProfileStepFlow(
      name: 'f-explicit',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 3.0, range: 0.5),
    ),
    ProfileStepFlow(
      name: 'f-zero',
      flow: 6,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 0, range: 0),
    ),
    ProfileStepPressure(
      name: 'p-explicit-twenty',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: StepLimiter(value: 20.0, range: 1.0),
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

const _onestepColdEquivalent = Profile(
  version: '1.0',
  title: 'onestep_cold',
  notes: 'cold maintenance workaround (reaprime)',
  author: 'reaprime',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'onestep_cold',
      transition: TransitionType.fast,
      volume: 0.0,
      seconds: 1.0,
      temperature: 1.0,
      sensor: TemperatureSensor.coffee,
      pressure: 0.0,
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 0,
);

Future<Profile> _bundledProfile(String filename) async {
  final json = jsonDecode(
    await rootBundle.loadString('assets/defaultProfiles/$filename'),
  ) as Map<String, dynamic>;
  return Profile.fromJson(json);
}

const _de1RangeAtProtocolMax = 15.9375;
const _de1RangeAboveProtocolMax = 16.0;
const _bengleRangeAtProtocolMax = 25.5;
const _bengleRangeAboveProtocolMax = 25.55;

Profile _rangeProbe(String title, double? range, {double value = 0}) => Profile(
  version: '2',
  title: title,
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'probe',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
      limiter: range == null ? null : StepLimiter(value: value, range: range),
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

ProfileStepPressure _holdPressure(String name, StepLimiter? limiter) =>
    ProfileStepPressure(
      name: name,
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.hold,
      volume: 0,
      limiter: limiter,
    );

const _plainPressureUnset = ProfileStepPressure(
  name: 'plain-unset',
  pressure: 8.6,
  seconds: 3,
  temperature: 92,
  sensor: TemperatureSensor.coffee,
  transition: TransitionType.fast,
  volume: 0,
);

final _bengleHoldPressureBattery = Profile(
  version: '2',
  title: 'hold pressure limiter battery',
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: [
    _plainPressureUnset,
    _holdPressure('hold-unset', null),
    _holdPressure('hold-zero', const StepLimiter(value: 0, range: 0)),
    _holdPressure(
      'hold-zero-range-two',
      const StepLimiter(value: 0, range: 2.0),
    ),
    _holdPressure(
      'hold-zero-range-authored',
      const StepLimiter(value: 0, range: 0.6),
    ),
    _holdPressure(
      'hold-zero-tiny-range',
      const StepLimiter(value: 0, range: 0.01),
    ),
    _holdPressure('hold-explicit', const StepLimiter(value: 6.0, range: 0.6)),
    _holdPressure(
      'hold-explicit-zero-range',
      const StepLimiter(value: 9.0, range: 0),
    ),
    _holdPressure(
      'hold-explicit-top',
      const StepLimiter(value: 25.5, range: 25.5),
    ),
    _holdPressure(
      'hold-explicit-above-top',
      const StepLimiter(value: 25.6, range: 30),
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

List<int> _holdPressureFrame(int value, int range) => [
  value,
  range,
  3,
  0,
  0,
  0,
  0,
];

UnifiedDe1 _de1(ProfileUploadBleTransport transport) =>
    UnifiedDe1(transport: transport);

UnifiedDe1 _bengle(ProfileUploadBleTransport transport) =>
    Bengle(transport: transport);

Profile _beverageProbe(String title, BeverageType type) => Profile(
  version: '2',
  title: title,
  notes: '',
  author: 'test',
  beverageType: type,
  steps: const [
    ProfileStepPressure(
      name: 'unlimited',
      pressure: 8.6,
      seconds: 3,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      transition: TransitionType.fast,
      volume: 0,
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

void _expectFrameIntegrity(
  List<ProfilePayload> payloads, {
  required int stepCount,
  required int headerVersion,
  required int headerMaxFlow,
  required List<int> firstStepFrame,
  required List<int> seventhStepFrame,
}) {
  final header = headerOf(payloads);
  expect(header, isNotNull, reason: 'header write present');
  expect(header!.bytes, [
    headerVersion,
    stepCount,
    0,
    0,
    headerMaxFlow,
  ], reason: 'header bytes unchanged by limiter defaulting');

  final steps = stepFramesOf(payloads, stepCount);
  expect(steps.keys.toList()..sort(), [
    for (var i = 0; i < stepCount; i++) i,
  ], reason: 'one step frame per step, in authored order');
  for (var i = 0; i < stepCount; i++) {
    final frame = steps[i]!;
    expect(frame, hasLength(8), reason: 'step $i frame length');
    expect(frame[0], i, reason: 'step $i frame index');
    expect(frame[3], 184, reason: 'step $i temperature byte 92 x 2');
    expect(frame[6], 4, reason: 'step $i volume high byte');
    expect(frame[7], 0, reason: 'step $i volume low byte');
  }
  expect(steps[0], firstStepFrame);
  expect(steps[6], seventhStepFrame);

  final tails = payloads
      .where(
        (p) => p.kind == ProfilePayloadKind.frame && p.bytes.first == stepCount,
      )
      .toList();
  expect(tails, hasLength(1), reason: 'exactly one tail frame');
  expect(tails.single.bytes.sublist(1), everyElement(0));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DE1 extension frames', () {
    late ProfileUploadBleTransport transport;
    late UnifiedDe1 de1;

    setUp(() {
      transport = ProfileUploadBleTransport();
      de1 = UnifiedDe1(transport: transport);
    });

    tearDown(() => transport.dispose());

    test('defaults unlimited pressure steps to 8.0 / 1.0 and leaves every '
        'other encoding untouched', () async {
      final limitersBefore = [
        for (final step in _de1LimiterBattery.steps) step.limiter,
      ];
      final jsonBefore = _de1LimiterBattery.toJson();
      final hashBefore = ProfileHash.calculateProfileHash(_de1LimiterBattery);

      await de1.setProfile(_de1LimiterBattery);

      final payloads = bleProfilePayloads(transport);
      final extensions = extensionFramesOf(payloads);
      final defaulted = profileLimiterBaselineEncoding
          ? null
          : limiterFrame(128, 16);
      final expected = <int, List<int>?>{
        0: defaulted,
        1: defaulted,
        2: profileLimiterBaselineEncoding ? null : limiterFrame(128, 32),
        3: profileLimiterBaselineEncoding ? null : limiterFrame(128, 10),
        4: limiterFrame(64, 8),
        5: limiterFrame(144, 0),
        6: null,
        7: limiterFrame(48, 8),
        8: null,
        9: defaulted,
      };
      final reasons = <int, String>{
        0: 'pressure step, no limiter',
        1: 'pressure step, limiter 0 / 0',
        2: 'authored positive range 2.0 is preserved',
        3: 'authored positive range 0.6 is preserved',
        4: 'explicit 4.0 / 0.5 unchanged',
        5: 'explicit 9.0 with range 0 unchanged',
        6: 'flow step with no limiter',
        7: 'flow step with explicit limiter unchanged',
        8: 'flow step with limiter zero is not defaulted',
        9: 'unrepresentable range 0.01 falls back to 1.0',
      };
      for (final entry in expected.entries) {
        expect(extensions[entry.key], entry.value, reason: reasons[entry.key]);
      }
      expect(extensionIndicesOf(payloads), [
        for (final entry in expected.entries)
          if (entry.value != null) 32 + entry.key,
      ], reason: 'extension frame indices are 32 + step index');

      _expectFrameIntegrity(
        payloads,
        stepCount: 10,
        headerVersion: 1,
        headerMaxFlow: 192,
        firstStepFrame: [0, 64, 138, 184, 30, 0, 4, 0],
        seventhStepFrame: [6, 65, 96, 184, 100, 0, 4, 0],
      );

      expect(_de1LimiterBattery.toJson(), jsonBefore);
      expect(
        ProfileHash.calculateProfileHash(_de1LimiterBattery),
        hashBefore,
        reason: 'defaulting must not change the profile content hash',
      );
      expect([
        for (final step in _de1LimiterBattery.steps) step.limiter,
      ], limitersBefore);
      expect(
        identical(_de1LimiterBattery.steps[2].limiter, limitersBefore[2]),
        isTrue,
        reason: 'authored limiter objects are not replaced',
      );
      expect(identical(_de1LimiterBattery.steps[0].limiter, null), isTrue);
    });

    test('serial transport emits the same frames as BLE', () async {
      final serial = ProfileUploadSerialTransport();
      addTearDown(serial.dispose);
      final serialDe1 = UnifiedDe1(transport: serial);

      await de1.setProfile(_de1LimiterBattery);
      await serialDe1.setProfile(_de1LimiterBattery);

      final ble = bleProfilePayloads(transport);
      final wired = serialProfilePayloads(serial);
      expect(
        [
          for (final payload in wired)
            '${payload.kind.name}:${payload.bytes.join(",")}',
        ],
        [
          for (final payload in ble)
            '${payload.kind.name}:${payload.bytes.join(",")}',
        ],
        reason: 'the default is applied in the shared encoder, not the wire',
      );
    });

    test('Default and Adaptive v2 bundled profiles', () async {
      final defaults = await _bundledProfile('Default1.json');
      final adaptive = await _bundledProfile('best_practice.json');

      await de1.setProfile(defaults);
      final defaultExtensions = extensionFramesOf(
        bleProfilePayloads(transport),
      );
      expect(defaultExtensions, {
        if (!profileLimiterBaselineEncoding) 2: limiterFrame(128, 16),
        if (!profileLimiterBaselineEncoding) 3: limiterFrame(128, 16),
        if (!profileLimiterBaselineEncoding) 4: limiterFrame(128, 16),
        if (!profileLimiterBaselineEncoding) 5: limiterFrame(128, 16),
      }, reason: 'Default pressure steps 2..5 are unlimited');

      transport.writes.clear();
      await de1.setProfile(adaptive);
      final adaptiveExtensions = extensionFramesOf(
        bleProfilePayloads(transport),
      );
      expect(adaptiveExtensions, {
        if (!profileLimiterBaselineEncoding) 2: limiterFrame(128, 10),
        if (!profileLimiterBaselineEncoding) 3: limiterFrame(128, 10),
        4: limiterFrame(56, 10),
        5: limiterFrame(152, 10),
        6: limiterFrame(152, 10),
      }, reason: 'Adaptive keeps its authored 0.6 range and explicit pairs');
    });
  });

  group('defaulted limiter range representability', () {
    Future<Map<int, List<int>>> upload(
      UnifiedDe1 Function(ProfileUploadBleTransport) build,
      Profile profile,
    ) async {
      final transport = ProfileUploadBleTransport();
      addTearDown(transport.dispose);
      final end = awaitProfileEnd(
        transport.profilePayloads,
        profile.steps.length,
      );
      final upload = build(transport).setProfile(profile);
      await Future.any<void>([
        end,
        upload.then<void>(
          (_) {},
          onError: (Object error) => fail('upload failed: $error'),
        ),
      ]);
      return extensionFramesOf(bleProfilePayloads(transport));
    }

    final cases =
        <
          ({
            String name,
            double? de1Range,
            int de1Byte,
            double? bengleRange,
            int bengleByte,
          })
        >[
          (
            name: 'no limiter',
            de1Range: null,
            de1Byte: 16,
            bengleRange: null,
            bengleByte: 10,
          ),
          (
            name: 'range zero',
            de1Range: 0,
            de1Byte: 16,
            bengleRange: 0,
            bengleByte: 10,
          ),
          (
            name: 'negative range',
            de1Range: -2.0,
            de1Byte: 16,
            bengleRange: -2.0,
            bengleByte: 10,
          ),
          (
            name: 'NaN range',
            de1Range: double.nan,
            de1Byte: 16,
            bengleRange: double.nan,
            bengleByte: 10,
          ),
          (
            name: 'infinite range',
            de1Range: double.infinity,
            de1Byte: 16,
            bengleRange: double.infinity,
            bengleByte: 10,
          ),
          (
            name: 'negative infinite range',
            de1Range: double.negativeInfinity,
            de1Byte: 16,
            bengleRange: double.negativeInfinity,
            bengleByte: 10,
          ),
          (
            name: 'maxFinite range',
            de1Range: double.maxFinite,
            de1Byte: 16,
            bengleRange: double.maxFinite,
            bengleByte: 10,
          ),
          (
            name: 'tiny positive range',
            de1Range: 1e-9,
            de1Byte: 16,
            bengleRange: 1e-9,
            bengleByte: 10,
          ),
          (
            name: 'authored positive range',
            de1Range: 0.6,
            de1Byte: 10,
            bengleRange: 0.6,
            bengleByte: 6,
          ),
          (
            name: 'protocol upper boundary',
            de1Range: _de1RangeAtProtocolMax,
            de1Byte: 255,
            bengleRange: _bengleRangeAtProtocolMax,
            bengleByte: 255,
          ),
          (
            name: 'protocol overflow',
            de1Range: _de1RangeAboveProtocolMax,
            de1Byte: 16,
            bengleRange: _bengleRangeAboveProtocolMax,
            bengleByte: 10,
          ),
        ];

    test(
      'an unrepresentable authored range falls back to 1.0 on both '
      'models',
      skip: profileLimiterBaselineEncoding,
      () async {
        for (final probe in cases) {
          final de1Frames = await upload(
            _de1,
            _rangeProbe('probe', probe.de1Range),
          );
          expect(
            de1Frames[0],
            limiterFrame(128, probe.de1Byte),
            reason: 'DE1, ${probe.name}',
          );

          final bengleFrames = await upload(
            _bengle,
            _rangeProbe('probe', probe.bengleRange),
          );
          expect(
            bengleFrames[0],
            limiterFrame(80, probe.bengleByte),
            reason: 'Bengle, ${probe.name}',
          );
        }
      },
    );

    test('an explicit nonzero limiter is never defaulted, including a '
        'malformed range', () async {
      expect(
        await upload(_bengle, _rangeProbe('explicit 20.0', 1.0, value: 20.0)),
        {0: limiterFrame(200, 10)},
        reason: 'an explicit 20 mL/s Bengle override is not replaced',
      );

      const malformed = ProfileStepPressure(
        name: 'malformed',
        pressure: 8.6,
        seconds: 3,
        temperature: 92,
        sensor: TemperatureSensor.coffee,
        transition: TransitionType.fast,
        volume: 0,
        limiter: StepLimiter(value: 4.0, range: double.maxFinite),
      );
      const profile = Profile(
        version: '2',
        title: 'malformed',
        notes: '',
        author: 'test',
        beverageType: BeverageType.espresso,
        steps: [malformed],
        targetVolumeCountStart: 0,
        tankTemperature: 93,
      );
      for (final build in <UnifiedDe1 Function(ProfileUploadBleTransport)>[
        _de1,
        _bengle,
      ]) {
        final transport = ProfileUploadBleTransport();
        addTearDown(transport.dispose);
        await expectLater(
          build(transport).setProfile(profile),
          throwsA(isA<UnsupportedError>()),
          reason:
              'the pre-existing encoding error is not turned into a '
              'default',
        );
        expect(
          extensionFramesOf(bleProfilePayloads(transport)),
          isEmpty,
          reason: 'no 8.0 / 1.0 default replaces the malformed explicit pair',
        );
      }
    });

    test(
      'beverage type and a user profile titled onestep_cold keep the '
      'default',
      skip: profileLimiterBaselineEncoding,
      () async {
        for (final type in BeverageType.values) {
          expect(
            await upload(_de1, _beverageProbe('${type.name} probe', type)),
            {0: limiterFrame(128, 16)},
            reason: 'beverage type ${type.name}',
          );
        }
        expect(
          await upload(
            _de1,
            _beverageProbe('onestep_cold', BeverageType.espresso),
          ),
          {0: limiterFrame(128, 16)},
          reason: 'only the internal maintenance path is exempt, not a title',
        );
      },
    );
  });

  group('Bengle extension frames', () {
    late ProfileUploadBleTransport transport;
    late Bengle bengle;

    setUp(() {
      transport = ProfileUploadBleTransport();
      bengle = Bengle(transport: transport);
    });

    tearDown(() => transport.dispose());

    test('defaults unlimited pressure steps to 8.0 / 1.0 at 1/10 scale and '
        'keeps an explicit 20 mL/s override', () async {
      await bengle.setProfile(_bengleLimiterBattery);

      final payloads = bleProfilePayloads(transport);
      final extensions = extensionFramesOf(payloads);
      final defaulted = profileLimiterBaselineEncoding
          ? null
          : limiterFrame(80, 10);
      final expected = <int, List<int>?>{
        0: defaulted,
        1: defaulted,
        2: profileLimiterBaselineEncoding ? null : limiterFrame(80, 20),
        3: profileLimiterBaselineEncoding ? null : limiterFrame(80, 6),
        4: limiterFrame(40, 5),
        5: limiterFrame(90, 0),
        6: null,
        7: limiterFrame(30, 5),
        8: null,
        9: limiterFrame(200, 10),
      };
      final reasons = <int, String>{
        0: 'pressure step, no limiter',
        1: 'pressure step, limiter 0 / 0',
        2: 'authored positive range 2.0 is preserved',
        3: 'authored positive range 0.6 is preserved',
        4: 'explicit unchanged',
        5: 'explicit value with range 0 unchanged',
        6: 'flow step with no limiter',
        7: 'flow limiter intact',
        8: 'flow limiter zero not defaulted',
        9: 'explicit 20 mL/s on Bengle is not replaced by the default',
      };
      for (final entry in expected.entries) {
        expect(extensions[entry.key], entry.value, reason: reasons[entry.key]);
      }
      expect(extensionIndicesOf(payloads), [
        for (final entry in expected.entries)
          if (entry.value != null) 32 + entry.key,
      ], reason: 'extension frame indices are 32 + step index');

      _expectFrameIntegrity(
        payloads,
        stepCount: 10,
        headerVersion: 2,
        headerMaxFlow: 120,
        firstStepFrame: [0, 64, 86, 184, 30, 0, 4, 0],
        seventhStepFrame: [6, 65, 60, 184, 100, 0, 4, 0],
      );
    });

    test('Default and Adaptive v2 bundled profiles', () async {
      final defaults = await _bundledProfile('Default1.json');
      final adaptive = await _bundledProfile('best_practice.json');

      await bengle.setProfile(defaults);
      expect(extensionFramesOf(bleProfilePayloads(transport)), {
        if (!profileLimiterBaselineEncoding) 2: limiterFrame(80, 10),
        if (!profileLimiterBaselineEncoding) 3: limiterFrame(80, 10),
        if (!profileLimiterBaselineEncoding) 4: limiterFrame(80, 10),
        if (!profileLimiterBaselineEncoding) 5: limiterFrame(80, 10),
      });

      transport.writes.clear();
      await bengle.setProfile(adaptive);
      expect(extensionFramesOf(bleProfilePayloads(transport)), {
        if (!profileLimiterBaselineEncoding) 2: limiterFrame(80, 6),
        if (!profileLimiterBaselineEncoding) 3: limiterFrame(80, 6),
        4: limiterFrame(35, 6),
        5: limiterFrame(95, 6),
        6: limiterFrame(95, 6),
      });
    });
  });

  group('Bengle HOLD pressure extension frames', () {
    late ProfileUploadBleTransport transport;
    late Bengle bengle;

    setUp(() async {
      transport = ProfileUploadBleTransport()
        ..queueMmrResponseInt(MMRItem.calFlowEst, 100)
        ..queueOnConnectResponses(v13Model: 128, profileModeCaps: 0x7);
      bengle = Bengle(transport: transport);
      await bengle.onConnect();
      transport.writes.clear();
    });

    tearDown(() => transport.dispose());

    test('defaults an unlimited HOLD pressure step to 8.0 / 1.0 like a plain '
        'pressure step and sends explicit limiters as given', () async {
      await bengle.setProfile(_bengleHoldPressureBattery);

      final payloads = bleProfilePayloads(transport);
      final extensions = extensionFramesOf(payloads);
      List<int> defaulted(int range) => profileLimiterBaselineEncoding
          ? _holdPressureFrame(0, 0)
          : _holdPressureFrame(80, range);
      final expected = <int, (List<int>, String)>{
        1: (defaulted(10), 'HOLD pressure, no limiter'),
        2: (defaulted(10), 'HOLD pressure, limiter 0 / 0'),
        3: (defaulted(20), 'authored positive range 2.0 is preserved'),
        4: (defaulted(6), 'authored positive range 0.6 is preserved'),
        5: (defaulted(10), 'unrepresentable range 0.01 takes the default'),
        6: (_holdPressureFrame(60, 6), 'explicit 6.0 / 0.6 unchanged'),
        7: (_holdPressureFrame(90, 0), 'explicit value with range 0 unchanged'),
        8: (_holdPressureFrame(255, 255), 'explicit 25.5 / 25.5 at the top'),
        9: (_holdPressureFrame(255, 255), 'above 25.5 saturates at 255'),
      };
      for (final entry in expected.entries) {
        expect(extensions[entry.key], entry.value.$1, reason: entry.value.$2);
      }
      if (!profileLimiterBaselineEncoding) {
        expect(
          extensions[1]!.sublist(0, 2),
          extensions[0]!.sublist(0, 2),
          reason: 'HOLD and plain pressure steps share the limiter bytes',
        );
      }

      final steps = stepFramesOf(payloads, 10);
      expect(
        extensions[0],
        profileLimiterBaselineEncoding ? null : limiterFrame(80, 10),
        reason: 'plain pressure step, no limiter',
      );
      for (var i = 1; i < 10; i++) {
        expect(
          steps[i]![1] & 0x01,
          0,
          reason:
              'step $i: CtrlF stays clear, so the firmware reads a flow '
              'limit',
        );
        expect(steps[i]![2], 0, reason: 'step $i: HOLD SetVal pinned to 0');
      }
    });

    test(
      'serial transport emits the same HOLD pressure frames as BLE',
      () async {
        await bengle.setProfile(_bengleHoldPressureBattery);
        final bleExtensions = extensionFramesOf(bleProfilePayloads(transport));

        final serial = ProfileUploadSerialTransport();
        addTearDown(serial.dispose);
        serial.mmrValues[MMRItem.v13Model.address] = 128;
        serial.mmrValues[MMRItem.profileModeCaps.address] = 0x7;
        final serialBengle = Bengle(transport: serial);
        await serialBengle.onConnect();
        serial.writes.clear();
        await serialBengle.setProfile(_bengleHoldPressureBattery);

        expect(extensionFramesOf(serialProfilePayloads(serial)), bleExtensions);
      },
    );
  });

  group('internal maintenance uploads', () {
    late ProfileUploadBleTransport transport;
    late UnifiedDe1 de1;

    setUp(() {
      transport = ProfileUploadBleTransport()
        ..queueOnConnectResponses(ghcInfo: 0x04, cpuFirmwareBuild: 1300);
      de1 = UnifiedDe1(transport: transport);
    });

    tearDown(() => transport.dispose());

    Future<void> settleColdSnapshot() async {
      final subscription = de1.currentSnapshot.listen((_) {});
      addTearDown(subscription.cancel);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01, 0]);
      transport.emitNotification(Endpoint.shotSample, List<int>.filled(20, 0));
      await pumpEventQueue();
    }

    test('onestep_cold keeps the pre-#1288 wire frames', () async {
      await de1.onConnect();
      await settleColdSnapshot();
      transport.writes.clear();

      await de1.requestState(MachineState.cleaning);

      final payloads = bleProfilePayloads(transport);
      expect(
        extensionFramesOf(payloads),
        isEmpty,
        reason: 'the maintenance profile is exempt from the flow default',
      );
      final header = headerOf(payloads);
      expect(header, isNotNull, reason: 'maintenance profile was uploaded');
      expect(header!.bytes, [1, 1, 0, 0, 192]);
      expect(stepFramesOf(payloads, 1)[0], [0, 64, 0, 2, 10, 0, 4, 0]);
      expect(
        transport.lastRequestedState,
        MachineState.cleaning,
        reason: 'maintenance state request still reaches the machine',
      );
    });

    Future<void> requestCleaning(
      UnifiedDe1 device,
      Stream<ProfilePayload> payloads,
    ) async {
      final uploaded = awaitProfileEnd(payloads, 1);
      unawaited(device.requestState(MachineState.cleaning));
      await uploaded;
    }

    test('a standard upload of the same content is not served from the '
        'maintenance cache entry', () async {
      await de1.onConnect();
      await settleColdSnapshot();
      await requestCleaning(de1, transport.profilePayloads);
      transport.writes.clear();

      await de1.setProfile(_onestepColdEquivalent);

      expect(
        extensionFramesOf(bleProfilePayloads(transport)),
        profileLimiterBaselineEncoding ? isEmpty : {0: limiterFrame(128, 16)},
        reason: 'cache identity includes the upload policy',
      );
    });

    test('Bengle over BLE also keeps the maintenance frame exempt', () async {
      final bengleTransport = ProfileUploadBleTransport()
        ..queueOnConnectResponses(
          v13Model: 129,
          ghcInfo: 0x04,
          cpuFirmwareBuild: 1300,
        );
      addTearDown(bengleTransport.dispose);
      final bengle = Bengle(transport: bengleTransport);
      final subscription = bengle.currentSnapshot.listen((_) {});
      addTearDown(subscription.cancel);

      await bengle.onConnect();
      bengleTransport.emitNotification(Endpoint.stateInfo, [0x02, 0x01, 0]);
      bengleTransport.emitNotification(
        Endpoint.bengleShotSample,
        List<int>.filled(bengleShotSampleLength, 0),
      );
      await pumpEventQueue();
      bengleTransport.writes.clear();

      await requestCleaning(bengle, bengleTransport.profilePayloads);

      final payloads = bleProfilePayloads(bengleTransport);
      expect(
        extensionFramesOf(payloads),
        isEmpty,
        reason: 'the maintenance profile is exempt on Bengle too',
      );
      expect(headerOf(payloads)!.bytes, [
        2,
        1,
        0,
        0,
        120,
      ], reason: 'the unchanged Bengle v2 header');
      expect(stepFramesOf(payloads, 1)[0], [0, 64, 0, 2, 10, 0, 4, 0]);
    });

    for (final machine in ['de1', 'bengle']) {
      test('$machine over serial keeps the maintenance frame exempt', () async {
        final serial = ProfileUploadSerialTransport();
        addTearDown(serial.dispose);
        serial.mmrValues[MMRItem.ghcInfo.address] = 0x04;
        serial.mmrValues[MMRItem.cpuFirmwareBuild.address] = 1300;
        if (machine == 'bengle') {
          serial.mmrValues[MMRItem.v13Model.address] = 129;
        }
        final device = machine == 'bengle'
            ? Bengle(transport: serial)
            : UnifiedDe1(transport: serial);
        final subscription = device.currentSnapshot.listen((_) {});
        addTearDown(subscription.cancel);

        await device.onConnect();
        serial.injectSerial('[N]020100\n');
        serial.injectSerial(
          machine == 'bengle'
              ? '[S]${List.generate(bengleShotSampleLength, (_) => '00').join()}\n'
              : '[M]${List.generate(20, (_) => '00').join()}\n',
        );
        await pumpEventQueue();
        serial.writes.clear();

        await requestCleaning(device, serial.profilePayloads);

        final payloads = serialProfilePayloads(serial);
        expect(
          extensionFramesOf(payloads),
          isEmpty,
          reason: 'the maintenance profile is exempt on serial too',
        );
        expect(
          headerOf(payloads)!.bytes,
          machine == 'bengle' ? [2, 1, 0, 0, 120] : [1, 1, 0, 0, 192],
          reason: 'the unchanged $machine header',
        );
        expect(stepFramesOf(payloads, 1)[0], [0, 64, 0, 2, 10, 0, 4, 0]);
      });
    }
  });
}
