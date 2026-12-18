part of 'unified_de1.dart';

const double _kDefaultPressureFlowLimit = 8.0;
const double _kDefaultPressureFlowRange = 1.0;
const int _kCurveShaperLatchedAddress = 0x00803974;
const int _kCurveShaperLatchedV2Mask = 0x02;
const Duration _kCurveShaperProbeTimeout = Duration(seconds: 1);

extension UnifiedDe1Profile on UnifiedDe1 {
  Future<void> _sendProfile(
    Profile profile,
    _ProfileUploadPolicy policy,
  ) async {
    final shaper = profile.pumpShaping;
    PumpShaping? verifiedShaper;
    if (shaper != null &&
        implementation == DeviceImplementation.bengle &&
        policy == _ProfileUploadPolicy.standard) {
      if (await _probeCurveShaperV2()) {
        final stepCount = profile.steps.length;
        if (stepCount < 1 || stepCount > 20) {
          throw StateError(
            'CurveShaper v2 upload requires 1..20 profile steps on Bengle '
            '(got $stepCount)',
          );
        }
        verifiedShaper = shaper;
      } else {
        _log.info(
          'Bengle does not advertise CurveShaper v2; uploading profile '
          'without curve shaper slots',
        );
      }
    }
    await _writeHeader(profile);
    await _writeSteps(profile, policy);
    if (verifiedShaper != null) {
      await _writeCurveShaper(verifiedShaper);
    }
    await _writeTail(profile);
    await _writeMMRInt(MMRItem.tankTemp, profile.tankTemperature.round());
  }

  Future<bool> _probeCurveShaperV2() async {
    final response = await _mmrReadRaw(
      _kCurveShaperLatchedAddress,
      length: 0,
      label: 'CurveShaperLatched',
      timeout: _kCurveShaperProbeTimeout,
      retries: 0,
    );
    if (response.length < 8 || response[0] != 4) {
      final declared = response.isEmpty ? 'no' : '${response[0]}';
      throw StateError(
        'Malformed CurveShaperLatched response: declared $declared payload '
        'bytes, expected 4 (${response.length} received): '
        '${response.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}',
      );
    }
    return (response[7] & _kCurveShaperLatchedV2Mask) != 0;
  }

  Future<void> _writeCurveShaper(PumpShaping shaper) async {
    final encoded = _encodeCurveShaper(shaper);
    for (var slot = 0; slot < 4; slot++) {
      final data = Uint8List(8);
      data[0] = 21 + slot;
      data.setRange(1, 8, encoded, slot * 7);
      await _transport.writeWithResponse(Endpoint.frameWrite, data);
    }
  }

  Uint8List _encodeCurveShaper(PumpShaping shaper) {
    final smoothing = shaper.smoothing;
    final points = shaper.pumpCurve.points;
    final data = Uint8List(28);
    data[0] = 2;
    data[1] =
        (_directionBits(smoothing.flowDirection) << 6) |
        (_directionBits(smoothing.pressureDirection) << 4) |
        points.length;
    data[2] = (smoothing.fastFlowTimeConstant * 50).round();
    data[3] = (smoothing.fastPressureTimeConstant * 50).round();
    data[4] = (smoothing.smoothPressureRamp * 50).round();
    for (var i = 0; i < points.length; i++) {
      data[5 + i * 2] = (points[i].pressure * 10).round();
      data[5 + i * 2 + 1] = (points[i].flow * 10).round();
    }
    data[21] = (smoothing.extraFastPressureFilter * 50).round();
    data[22] = (smoothing.smoothFlowRamp * 50).round();
    return data;
  }

  int _directionBits(SmoothingDirection direction) => switch (direction) {
    SmoothingDirection.both => 0,
    SmoothingDirection.rise => 1,
    SmoothingDirection.fall => 2,
  };

  Future<void> _writeHeader(Profile profile) async {
    final isBengle = implementation == DeviceImplementation.bengle;
    final scale = isBengle ? 10.0 : 16.0;

    Uint8List data = Uint8List(5);

    int index = 0;
    data[index] = isBengle ? 2 : 1;
    index++;
    data[index] = profile.steps.length;
    index++;
    data[index] = profile.targetVolumeCountStart;
    index++;
    data[index] = 0;
    index++;
    data[index] = (0.5 + 12.0 * scale).toInt();

    await _transport.writeWithResponse(Endpoint.headerWrite, data);
  }

  Future<void> _writeSteps(Profile profile, _ProfileUploadPolicy policy) async {
    final isBengle = implementation == DeviceImplementation.bengle;
    final scale = isBengle ? 10.0 : 16.0;

    for (var i = 0; i < profile.steps.length; i++) {
      var step = profile.steps[i];
      _log.fine("encoding step ${step.name}");
      _log.fine("limiter: ${step.limiter?.toJson()}");
      _log.fine("exit: ${step.exit?.toJson()}");
      Uint8List data = Uint8List(8);

      int index = 0;
      data[index] = i;
      index++;
      data[index] = Helper.convertProfileFlags(step);
      index++;
      data[index] = (0.5 + step.getTarget() * scale).toInt();
      index++;
      data[index] = (0.5 + step.temperature * 2.0).toInt();
      index++;
      data[index] = Helper.convert_float_to_F8_1_7(step.seconds);
      index++;
      data[index] = (0.5 + (step.exit?.value ?? 0) * scale).toInt();
      index++;
      Helper.convert_float_to_U10P0(step.volume, data, index);

      await _transport.writeWithResponse(Endpoint.frameWrite, data);
    }

    for (var i = 0; i < profile.steps.length; i++) {
      var step = profile.steps[i];
      final limiter = _uploadStepLimiter(step, policy, scale);
      if (limiter == null || limiter.value == 0) {
        continue;
      }
      int stepIndex = 32 + i;
      Uint8List data = Uint8List(8);

      data[0] = stepIndex;
      data[1] = (0.5 + limiter.value * scale).toInt();
      data[2] = (0.5 + limiter.range * scale).toInt();

      data[3] = 0;
      data[4] = 0;
      data[5] = 0;
      data[6] = 0;
      data[7] = 0;

      await _transport.writeWithResponse(Endpoint.frameWrite, data);
    }
  }

  StepLimiter? _uploadStepLimiter(
    ProfileStep step,
    _ProfileUploadPolicy policy,
    double scale,
  ) {
    final limiter = step.limiter;
    final unlimited = limiter == null || limiter.value == 0;
    if (!unlimited ||
        policy == _ProfileUploadPolicy.maintenance ||
        step is! ProfileStepPressure) {
      return limiter;
    }
    return StepLimiter(
      value: _kDefaultPressureFlowLimit,
      range: _representableLimiterRange(limiter?.range, scale),
    );
  }

  double _representableLimiterRange(double? range, double scale) {
    if (range == null || !range.isFinite || range <= 0) {
      return _kDefaultPressureFlowRange;
    }
    final scaled = range * scale;
    if (!scaled.isFinite) {
      return _kDefaultPressureFlowRange;
    }
    final encoded = (0.5 + scaled).toInt();
    if (encoded < 1 || encoded > 255) {
      return _kDefaultPressureFlowRange;
    }
    return range;
  }

  Future<void> _writeTail(Profile profile) async {
    Uint8List data = Uint8List(8);

    data[0] = profile.steps.length;

    data[3] = 0;
    data[4] = 0;
    data[5] = 0;
    data[6] = 0;
    data[7] = 0;
    await _transport.writeWithResponse(Endpoint.frameWrite, data);
  }
}

class Helper {
  // ignore: non_constant_identifier_names
  static double convert_F8_1_7_to_float(int x) {
    if ((x & 128) == 0) {
      return x / 10.0;
    } else {
      return (x & 127).toDouble();
    }
  }

  // ignore: non_constant_identifier_names
  static int convert_float_to_F8_1_7(double x) {
    if (x == 0) {
      return 0;
    }
    var ret = 0;
    if (x >= 12.75) {
      if (x > 127) {
        ret = (127 | 0x80);
      } else {
        ret = (0x80 | (0.5 + x).toInt());
      }
    } else {
      ret = (0.5 + x * 10).toInt();
    }
    return ret;
  }

  // ignore: non_constant_identifier_names
  static void convert_float_to_U10P0_for_tail(
    double maxTotalVolume,
    Uint8List data,
    int index,
  ) {
    if (maxTotalVolume == 0) {
      return;
    }
    int ix = maxTotalVolume.toInt();

    if (ix > 1023) {
      ix = 1023;
    }
    data[index] = ix >> 8;
    data[index + 1] = (ix & 0xff);
  }

  // ignore: non_constant_identifier_names
  static double convert_bottom_10_of_U10P0(int x) {
    return (x & 1023).toDouble();
  }

  // ignore: non_constant_identifier_names
  static void convert_float_to_U10P0(double x, Uint8List data, int index) {
    Uint8List d = Uint8List(2);

    int ix = x.toInt() | 1024;
    d.buffer.asByteData().setInt16(0, ix);

    data[index] = d.buffer.asByteData().getUint8(0);
    data[index + 1] = d.buffer.asByteData().getUint8(1);
  }

  static int ctrlF = 0x01;
  // ignore: constant_identifier_names
  static int doCompare = 0x02;
  // ignore: constant_identifier_names
  static int dcGT = 0x04;
  // ignore: constant_identifier_names
  static int dcCompF = 0x08;
  // ignore: constant_identifier_names
  static int tMixTemp = 0x10;
  // ignore: constant_identifier_names
  static int interpolate = 0x20;
  // ignore: constant_identifier_names
  static int ignoreLimit = 0x40;

  static int convertProfileFlags(ProfileStep step) {
    int flag = ignoreLimit;

    if (step is ProfileStepFlow) flag |= ctrlF;
    if (step.sensor == TemperatureSensor.water) flag |= tMixTemp;
    if (step.transition == TransitionType.smooth) flag |= interpolate;

    if (step.exit != null) {
      flag |= doCompare;

      if (step.exit!.type == ExitType.flow) flag |= dcCompF;
      if (step.exit!.condition == ExitCondition.over) flag |= dcGT;
    }

    return flag;
  }
}
