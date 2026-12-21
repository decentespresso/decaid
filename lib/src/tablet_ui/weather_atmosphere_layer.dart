import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:reaprime/src/services/weather/weather_models.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

const double weatherAtmosphereWidth = dialCanvasWidth;
const double weatherAtmosphereHeight = 385;
const int weatherAtmosphereSpriteBudget = 150;

const double _maxFrameSeconds = 0.1;
const Duration _slowMoodRest = Duration(milliseconds: 25);
const double _invertibleHiddenScale = 1 / 64;
const Rect _atmosphereBounds = Rect.fromLTWH(
  0,
  0,
  weatherAtmosphereWidth,
  weatherAtmosphereHeight,
);

const int _white = 0xFFFFFF;
const int _gold = 0xFFDD82;
const int _goldCore = 0xFFF0BA;
const int _sunbeam = 0xFFE99D;
const int _silver = 0xF0F7FF;
const int _mist = 0xF8FBFF;
const int _ice = 0xCDDEFF;
const int _moonlight = 0xFFEEC4;
const int _dayGlint = 0xFFFFDB;
const int _moonGlint = 0xFFE7CE;
const int _starlight = 0xEAF2FF;
const int _firefly = 0xFFE59A;
const int _rainLight = 0xE2F4FF;

enum WeatherAtmosphereMood {
  sunny,
  partlyCloudy,
  rain,
  heavyRain,
  storm,
  clearNight;

  bool get movesSlowly => switch (this) {
    sunny || partlyCloudy || clearNight => true,
    rain || heavyRain || storm => false,
  };

  static WeatherAtmosphereMood fromSnapshot(WeatherSnapshot snapshot) {
    return switch (snapshot.condition.icon) {
      WeatherIcon.storm => storm,
      WeatherIcon.rain => _isHeavyRain(snapshot.weatherCode) ? heavyRain : rain,
      WeatherIcon.snow => rain,
      WeatherIcon.sun ||
      WeatherIcon.moon => snapshot.isDay ? sunny : clearNight,
      WeatherIcon.partlyCloudy ||
      WeatherIcon.cloud ||
      WeatherIcon.fog => snapshot.isDay ? partlyCloudy : clearNight,
    };
  }

  static bool _isHeavyRain(int code) => switch (code) {
    65 || 66 || 67 || 81 || 82 => true,
    _ => false,
  };
}

class WeatherAtmosphereResources {
  final ui.Image atlas = _bakeAtlas();
  double clockSeconds = 0;

  void dispose() => atlas.dispose();
}

class WeatherAtmosphereLayer extends StatefulWidget {
  final WeatherAtmosphereMood mood;
  final WeatherAtmosphereResources? resources;

  const WeatherAtmosphereLayer({super.key, required this.mood, this.resources});

  @override
  State<WeatherAtmosphereLayer> createState() => _WeatherAtmosphereLayerState();
}

class _WeatherAtmosphereLayerState extends State<WeatherAtmosphereLayer>
    with SingleTickerProviderStateMixin {
  WeatherAtmosphereResources? _ownedResources;
  late WeatherAtmosphereResources _resources;
  late WeatherAtmosphereScene _scene;
  late final Ticker _ticker;
  Timer? _restTimer;
  Duration? _lastFrame;

  @override
  void initState() {
    super.initState();
    _resources = _resolveResources();
    _scene = WeatherAtmosphereScene(
      widget.mood,
      startSeconds: _resources.clockSeconds,
    );
    _ticker = createTicker(_onTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _stopTicking();
      _scene.seek(0);
    } else if (!_ticker.isActive && _restTimer == null) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(WeatherAtmosphereLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resources != widget.resources) {
      final previouslyOwned = _ownedResources;
      _ownedResources = null;
      _resources = _resolveResources();
      previouslyOwned?.dispose();
    }
    if (oldWidget.mood != widget.mood) {
      final previous = _scene;
      _scene = WeatherAtmosphereScene(
        widget.mood,
        startSeconds: previous.seconds,
      );
      previous.dispose();
    }
  }

  @override
  void dispose() {
    _restTimer?.cancel();
    _ticker.dispose();
    _resources.clockSeconds = _scene.seconds;
    _scene.dispose();
    _ownedResources?.dispose();
    super.dispose();
  }

  WeatherAtmosphereResources _resolveResources() =>
      widget.resources ?? (_ownedResources = WeatherAtmosphereResources());

  void _stopTicking() {
    _restTimer?.cancel();
    _restTimer = null;
    _ticker.stop();
    _lastFrame = null;
  }

  void _onTick(Duration sinceTickerStart) {
    final frame = SchedulerBinding.instance.currentFrameTimeStamp;
    final previous = _lastFrame ?? frame - sinceTickerStart;
    final delta = (frame - previous).inMicroseconds * 1e-6;
    _lastFrame = frame;
    _scene.advance(math.min(_maxFrameSeconds, delta));
    if (widget.mood.movesSlowly) _restBeforeNextFrame();
  }

  void _restBeforeNextFrame() {
    _ticker.stop();
    _restTimer = Timer(_slowMoodRest, () {
      _restTimer = null;
      _ticker.start();
    });
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: _atmosphereBounds.size,
    willChange: true,
    painter: WeatherAtmospherePainter(scene: _scene, atlas: _resources.atlas),
  );
}

class WeatherAtmospherePainter extends CustomPainter {
  final WeatherAtmosphereScene scene;
  final ui.Image atlas;
  final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  WeatherAtmospherePainter({required this.scene, required this.atlas})
    : super(repaint: scene);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(_atmosphereBounds);
    canvas.drawRawAtlas(
      atlas,
      scene.transforms,
      scene.spriteRects,
      scene.colors,
      BlendMode.modulate,
      null,
      _paint,
    );
  }

  @override
  bool shouldRepaint(WeatherAtmospherePainter oldDelegate) =>
      oldDelegate.scene != scene || oldDelegate.atlas != atlas;
}

class WeatherAtmosphereScene extends ChangeNotifier {
  final WeatherAtmosphereMood mood;
  final List<_Emitter> _emitters;
  late final _SpriteBatch _batch;
  double _seconds;

  WeatherAtmosphereScene(this.mood, {double startSeconds = 0})
    : _seconds = startSeconds,
      _emitters = _emittersFor(mood) {
    var spriteCount = 0;
    for (final emitter in _emitters) {
      emitter.first = spriteCount;
      spriteCount += emitter.count;
    }
    _batch = _SpriteBatch(spriteCount);
    for (final emitter in _emitters) {
      emitter.assignSprites(_batch);
    }
    _update();
  }

  double get seconds => _seconds;
  int get spriteCount => _batch.colors.length;
  Float32List get transforms => _batch.transforms;
  Float32List get spriteRects => _batch.rects;
  Int32List get colors => _batch.colors;

  void advance(double deltaSeconds) => seek(_seconds + deltaSeconds);

  void seek(double seconds) {
    _seconds = seconds;
    _update();
    notifyListeners();
  }

  void _update() {
    for (var i = 0; i < _emitters.length; i++) {
      _emitters[i].update(_batch, _seconds);
    }
  }

  static List<_Emitter> _emittersFor(WeatherAtmosphereMood mood) =>
      switch (mood) {
        WeatherAtmosphereMood.sunny => [
          _Halo(x: 719, y: 233, radius: 185, rgb: _gold, alpha: 0.2),
          _LightShafts(rgb: _sunbeam, alpha: 0.2),
          _WaterGlints.sunPath(gain: 1),
          _SunMotes(26),
        ],
        WeatherAtmosphereMood.partlyCloudy => [
          _Halo(x: 719, y: 233, radius: 185, rgb: _mist, alpha: 0.17),
          _LightShafts(rgb: _silver, alpha: 0.17),
          _CloudWisps(13),
          _WaterGlints.sunPath(gain: 0.55),
        ],
        WeatherAtmosphereMood.rain => [
          _MistBanks(3),
          _RainStreaks(count: 92, slope: 0.29, speed: 1, length: 1.15),
          _LedgeSplashes(8),
          _GlassDrops(sliders: 3, clinging: 11, radius: 1.05, alpha: 0.78),
        ],
        WeatherAtmosphereMood.heavyRain => [
          _MistBanks(2),
          _RainSheets(count: 3, slope: 0.36, speed: 38),
          _RainStreaks(count: 74, slope: 0.36, speed: 1.2, length: 1.4),
          _LedgeSplashes(8),
          _GlassDrops(sliders: 6, clinging: 32, radius: 1.45, alpha: 0.96),
        ],
        WeatherAtmosphereMood.storm => [
          _Lightning(),
          _RainSheets(count: 5, slope: 0.58, speed: 72),
          _RainStreaks(count: 90, slope: 0.58, speed: 1.34, length: 1.5),
          _LedgeSplashes(7),
          _GlassDrops(sliders: 3, clinging: 12, radius: 1.1, alpha: 0.78),
        ],
        WeatherAtmosphereMood.clearNight => [
          _Halo(x: 652, y: 185, radius: 90, rgb: _moonlight, alpha: 0.1),
          _Stars(48),
          _WaterGlints.moonPath(),
          _Fireflies(8),
        ],
      };
}

class _SpriteBatch {
  final Float32List transforms;
  final Float32List rects;
  final Int32List colors;

  _SpriteBatch(int count)
    : transforms = Float32List(count * 4),
      rects = Float32List(count * 4),
      colors = Int32List(count);

  void assign(int index, _Sprite sprite) {
    final offset = index * 4;
    rects[offset] = sprite.left;
    rects[offset + 1] = sprite.top;
    rects[offset + 2] = sprite.left + sprite.width;
    rects[offset + 3] = sprite.top + sprite.height;
  }

  void place(
    int index,
    double x,
    double y,
    double scale,
    int rgb,
    double alpha, {
    double cos = 1,
    double sin = 0,
  }) {
    final offset = index * 4;
    final visible = alpha > 0.003;
    final drawnScale = visible ? scale : _invertibleHiddenScale;
    final scaledCos = drawnScale * cos;
    final scaledSin = drawnScale * sin;
    final anchorX = (rects[offset + 2] - rects[offset]) / 2;
    final anchorY = (rects[offset + 3] - rects[offset + 1]) / 2;
    transforms[offset] = scaledCos;
    transforms[offset + 1] = scaledSin;
    transforms[offset + 2] = x - scaledCos * anchorX + scaledSin * anchorY;
    transforms[offset + 3] = y - scaledSin * anchorX - scaledCos * anchorY;
    final opacity = !visible ? 0 : (alpha >= 1 ? 255 : (alpha * 255).round());
    colors[index] = (opacity << 24) | rgb;
  }
}

abstract class _Emitter {
  final int count;
  int first = 0;

  _Emitter(this.count);

  void assignSprites(_SpriteBatch batch);

  void update(_SpriteBatch batch, double t);

  void assignRange(_SpriteBatch batch, int start, int length, _Sprite sprite) {
    for (var i = 0; i < length; i++) {
      batch.assign(first + start + i, sprite);
    }
  }
}

Float32List _noise(int count, int seed) {
  final random = math.Random(seed);
  return Float32List.fromList([
    for (var i = 0; i < count; i++) random.nextDouble(),
  ]);
}

double _pulse(double phase) => 0.5 + 0.5 * math.sin(phase);

double _headerCalm(double x) {
  if (x <= 380) return 0.5;
  if (x >= 560) return 1;
  return 0.5 + 0.5 * (x - 380) / 180;
}

const List<Rect> _headerTextZones = [
  Rect.fromLTRB(28, 14, 352, 184),
  Rect.fromLTRB(28, 196, 490, 304),
  Rect.fromLTRB(28, 318, 940, 366),
  Rect.fromLTRB(664, 26, 940, 154),
];

bool _isClearOfHeaderText(Offset point) {
  for (final zone in _headerTextZones) {
    if (zone.contains(point)) return false;
  }
  return true;
}

Offset _clearOfHeaderText(Offset Function() candidate) {
  var point = candidate();
  while (!_isClearOfHeaderText(point)) {
    point = candidate();
  }
  return point;
}

class _Halo extends _Emitter {
  final double x;
  final double y;
  final double radius;
  final int rgb;
  final double alpha;

  _Halo({
    required this.x,
    required this.y,
    required this.radius,
    required this.rgb,
    required this.alpha,
  }) : super(1);

  @override
  void assignSprites(_SpriteBatch batch) =>
      batch.assign(first, _Sprite.glowLarge);

  @override
  void update(_SpriteBatch batch, double t) => batch.place(
    first,
    x,
    y,
    radius / _glowLargeRadius,
    rgb,
    alpha * (1 + 0.34 * math.sin(t * 0.86)),
  );
}

class _LightShafts extends _Emitter {
  static const int _shaftCount = 6;

  final int rgb;
  final double alpha;
  final Float32List _origin = _noise(_shaftCount, 11);
  final Float32List _lean = _noise(_shaftCount, 12);
  final Float32List _tempo = _noise(_shaftCount, 13);

  _LightShafts({required this.rgb, required this.alpha}) : super(_shaftCount);

  @override
  void assignSprites(_SpriteBatch batch) =>
      assignRange(batch, 0, count, _Sprite.shaft);

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < count; i++) {
      final angle = 0.46 + 0.4 * _lean[i] + 0.035 * math.sin(i + 0.24 * t);
      final top = 640 + (i + _origin[i]) * 52 + 20 * math.sin(t * 0.14 + i);
      final breath = math.sin(t * (0.34 + _tempo[i] * 0.23) + i * 3);
      batch.place(
        first + i,
        top - 178 * math.tan(angle),
        155,
        1.7 + 0.7 * _tempo[i],
        rgb,
        alpha * (1 + 0.6 * breath),
        cos: math.cos(angle),
        sin: math.sin(angle),
      );
    }
  }
}

class _WaterGlints extends _Emitter {
  static const int _glintCount = 32;
  static const int _haloCount = 10;
  static const Rect _moonlitBoat = Rect.fromLTRB(664, 320, 736, 354);

  final double top;
  final double depth;
  final int rgb;
  final int haloRgb;
  final double gain;
  final Float32List _x = Float32List(_glintCount);
  final Float32List _depth = _noise(_glintCount, 23);
  final Float32List _drift = _noise(_glintCount, 24);
  final Float32List _tempo = _noise(_glintCount, 25);

  _WaterGlints.sunPath({required this.gain})
    : top = 363,
      depth = 20,
      rgb = _dayGlint,
      haloRgb = _gold,
      super(_glintCount + _haloCount) {
    final spread = _noise(_glintCount, 22);
    for (var i = 0; i < _glintCount; i++) {
      _x[i] = i % 3 == 0
          ? 339 + spread[i] * 312
          : 719 + (spread[i] - 0.5) * 180;
    }
  }

  _WaterGlints.moonPath()
    : top = 334,
      depth = 48,
      rgb = _moonGlint,
      haloRgb = _moonlight,
      gain = 1,
      super(_glintCount + _haloCount) {
    final spread = _noise(_glintCount, 22);
    for (var i = 0; i < _glintCount; i++) {
      final x = 640 + (spread[i] - 0.5) * (45 + 150 * _depth[i]);
      final hidden = _moonlitBoat.contains(Offset(x, top + depth * _depth[i]));
      _x[i] = hidden ? x - _moonlitBoat.width : x;
    }
  }

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, _haloCount, _Sprite.glowSmall);
    assignRange(batch, _haloCount, _glintCount, _Sprite.glint);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < _glintCount; i++) {
      final wave = _pulse(t * (1.8 + _tempo[i] * 2.3) + i * 2.7);
      final sparkle = wave * wave * wave;
      final x = _x[i] + 4.5 * math.sin(t * (0.5 + _drift[i]) + i);
      final y = top + depth * _depth[i] + 1.3 * math.sin(t + i);
      batch.place(
        first + _haloCount + i,
        x,
        y,
        (0.12 + 0.42 * sparkle) * (1 + 0.8 * _depth[i]),
        rgb,
        (0.08 + sparkle * 0.86) * gain,
      );
      if (i < _haloCount) {
        batch.place(
          first + i,
          x,
          y,
          0.4 + 0.5 * sparkle,
          haloRgb,
          sparkle > 0.5 ? (sparkle - 0.5) * gain : 0,
        );
      }
    }
  }
}

class _SunMotes extends _Emitter {
  final int motes;
  final Float32List _x;
  final Float32List _y;
  final Float32List _size;
  final Float32List _tempo;

  _SunMotes(this.motes)
    : _x = _noise(motes, 31),
      _y = _noise(motes, 32),
      _size = _noise(motes, 33),
      _tempo = _noise(motes, 34),
      super(motes * 2);

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, motes, _Sprite.glowSmall);
    assignRange(batch, motes, motes, _Sprite.dot);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < motes; i++) {
      final size = _size[i];
      final x = (962 * _x[i] + t * (3.8 + 7.5 * size)) % 992 - 15;
      final y =
          115 +
          _y[i] * 246 +
          13 * math.sin(0.45 * t + i) +
          6 * math.cos(0.92 * t + _tempo[i] * 9);
      final glow = _pulse(t * 0.86 + _tempo[i] * 42) * _headerCalm(x);
      final haloScale = (1.9 + size * 3.8) / _glowSmallRadius;
      final coreScale = (0.6 + size * 1.1) / _dotRadius;
      batch.place(first + i, x, y, haloScale, _gold, 0.42 * glow);
      batch.place(first + motes + i, x, y, coreScale, _goldCore, 0.93 * glow);
    }
  }
}

class _CloudWisps extends _Emitter {
  static const double _travel = 1690;

  final Float32List _x;
  final Float32List _y;
  final Float32List _speed;
  final Float32List _size;

  _CloudWisps(super.count)
    : _x = _noise(count, 41),
      _y = _noise(count, 42),
      _speed = _noise(count, 43),
      _size = _noise(count, 44);

  @override
  void assignSprites(_SpriteBatch batch) {
    for (var i = 0; i < count; i++) {
      batch.assign(first + i, i.isEven ? _Sprite.wispLong : _Sprite.wispFull);
    }
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < count; i++) {
      final lane = (i + _x[i]) / count * _travel;
      final x = (lane + t * (4.5 + 7.5 * _speed[i])) % _travel - 364;
      final y = 78 + _y[i] * 236 + 4.5 * math.sin(t * 0.19 + i);
      final scale = 0.95 + 1.15 * _size[i];
      batch.place(
        first + i,
        x,
        y,
        scale,
        _white,
        0.62 * _headerCalm(x - 60 * scale),
      );
    }
  }
}

class _MistBanks extends _Emitter {
  final Float32List _x;
  final Float32List _y;

  _MistBanks(super.count) : _x = _noise(count, 51), _y = _noise(count, 52);

  @override
  void assignSprites(_SpriteBatch batch) =>
      assignRange(batch, 0, count, _Sprite.mist);

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < count; i++) {
      final lane = (i + _x[i]) / count * 1560;
      final x = 1260 - (t * 23 + lane) % 1560;
      batch.place(
        first + i,
        x,
        320 + _y[i] * 53,
        2.1,
        _mist,
        0.17 * _headerCalm(x),
      );
    }
  }
}

class _RainSheets extends _Emitter {
  final double speed;
  final double _cos;
  final double _sin;
  final Float32List _x;

  _RainSheets({required int count, required double slope, required this.speed})
    : _cos = math.cos(math.pi / 2 + math.atan(slope)),
      _sin = math.sin(math.pi / 2 + math.atan(slope)),
      _x = _noise(count, 53),
      super(count);

  @override
  void assignSprites(_SpriteBatch batch) =>
      assignRange(batch, 0, count, _Sprite.mist);

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < count; i++) {
      final lane = (i + _x[i]) / count * 1640;
      final x = 1300 - (t * speed + lane) % 1640;
      batch.place(
        first + i,
        x,
        200,
        3.1,
        _mist,
        0.11 * _headerCalm(x),
        cos: _cos,
        sin: _sin,
      );
    }
  }
}

class _RainStreaks extends _Emitter {
  static const double _fallHeight = 440;
  static const double _span = 1010;

  final Float32List _x;
  final Float32List _phase;
  final Float32List _speed;
  final Float32List _slope;
  final Float32List _cos;
  final Float32List _sin;
  final Float32List _scale;
  final Float32List _alpha;

  _RainStreaks({
    required int count,
    required double slope,
    required double speed,
    required double length,
  }) : _x = _noise(count, 61),
       _phase = _noise(count, 62),
       _speed = _noise(count, 63),
       _slope = _noise(count, 64),
       _cos = Float32List(count),
       _sin = Float32List(count),
       _scale = _noise(count, 65),
       _alpha = Float32List(count),
       super(count) {
    for (var i = 0; i < count; i++) {
      final depth = i % 3;
      final variation = _slope[i];
      final streakLength = (6.8 + depth * 7.5 + _scale[i] * 9) * length;
      final angle = math.atan(slope + 0.06 * variation);
      _speed[i] = (169 + depth * 134 + _speed[i] * 93) * speed;
      _slope[i] = slope + 0.06 * variation;
      _cos[i] = math.cos(angle);
      _sin[i] = math.sin(angle);
      _scale[i] =
          streakLength / (depth == 0 ? _rainFarLength : _rainNearLength);
      _alpha[i] = 0.17 + depth * 0.12 + 0.1 * variation;
    }
  }

  @override
  void assignSprites(_SpriteBatch batch) {
    for (var i = 0; i < count; i++) {
      batch.assign(first + i, i % 3 == 0 ? _Sprite.rainFar : _Sprite.rainNear);
    }
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < count; i++) {
      final fall = _phase[i] * _fallHeight + t * _speed[i];
      final cycle = (fall / _fallHeight).floorToDouble();
      final y = fall - cycle * _fallHeight - 30;
      final x = (_x[i] * _span + cycle * 328 - _slope[i] * y) % _span - 24;
      batch.place(
        first + i,
        x,
        y,
        _scale[i],
        _rainLight,
        _alpha[i] * _headerCalm(x),
        cos: _cos[i],
        sin: _sin[i],
      );
    }
  }
}

class _LedgeSplashes extends _Emitter {
  static const double _visibleShare = 0.58;

  final int splashes;
  final Float32List _x;
  final Float32List _tempo;
  final Float32List _height;

  _LedgeSplashes(this.splashes)
    : _x = _noise(splashes, 71),
      _tempo = _noise(splashes, 72),
      _height = _noise(splashes, 73),
      super(splashes * 3);

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, splashes, _Sprite.splashRing);
    assignRange(batch, splashes, splashes * 2, _Sprite.dot);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < splashes; i++) {
      final beat = t * (1.24 + _tempo[i] * 0.94) + _x[i] * 4;
      final cycle = beat.floorToDouble();
      final progress = (beat - cycle) / _visibleShare;
      final fade = progress < 1 ? 1 - progress : 0.0;
      final x = (962 * _x[i] + cycle * 201) % 962;
      final height =
          (5 + 10 * _height[i]) * 4 * progress * (progress < 1 ? fade : 0);
      final reach = 2.4 + progress * (4 + 5 * _tempo[i]);
      final left = first + splashes + i * 2;
      batch.place(
        first + i,
        x,
        383.5,
        0.1 + 0.7 * progress,
        _rainLight,
        0.87 * fade,
      );
      batch.place(
        left,
        x - reach,
        383 - height,
        1.1 / _dotRadius,
        _rainLight,
        0.9 * fade,
      );
      batch.place(
        left + 1,
        x + reach * 0.74,
        383 - height * 0.61,
        0.85 / _dotRadius,
        _rainLight,
        0.93 * fade,
      );
    }
  }
}

class _GlassDrops extends _Emitter {
  static const double _runLength = 432;
  static const double _spriteSwapRadius = 3.2;
  static const int _unattached = -1;

  final int sliders;
  final int clinging;
  final double alpha;
  final Float32List _columnX;
  final Float32List _columnTempo;
  final Float32List _columnPhase;
  final Float32List _columnWander;
  final Float32List _columnRadius;
  final Float32List _columnY;
  final Int32List _beadColumn;
  final Float32List _beadX;
  final Float32List _beadY;
  final Float32List _beadRadius;

  _GlassDrops({
    required this.sliders,
    required this.clinging,
    required double radius,
    required this.alpha,
  }) : _columnX = _noise(sliders, 81),
       _columnTempo = _noise(sliders, 82),
       _columnPhase = _noise(sliders, 83),
       _columnWander = _noise(sliders, 84),
       _columnRadius = _noise(sliders, 85),
       _columnY = Float32List(sliders),
       _beadColumn = Int32List(clinging),
       _beadX = Float32List(clinging),
       _beadY = Float32List(clinging),
       _beadRadius = _noise(clinging, 88),
       super(sliders * 2 + clinging) {
    for (var i = 0; i < sliders; i++) {
      _columnX[i] = 962 * (i + 0.2 + 0.6 * _columnX[i]) / sliders;
      _columnRadius[i] = (3.4 + 1.8 * _columnRadius[i]) * radius;
    }
    final random = math.Random(86);
    for (var i = 0; i < clinging; i++) {
      final size = _beadRadius[i];
      _beadRadius[i] = (1.35 + 4 * size * size) * radius;
      final point = _clearOfHeaderText(() => _beadCandidate(random, i));
      _beadX[i] = point.dx;
      _beadY[i] = point.dy;
    }
  }

  Offset _beadCandidate(math.Random random, int bead) {
    final y = 16 + 344 * random.nextDouble();
    if (bead.isOdd) {
      _beadColumn[bead] = _unattached;
      return Offset(14 + 934 * random.nextDouble(), y);
    }
    final column = random.nextInt(sliders);
    _beadColumn[bead] = column;
    return Offset(_trackX(column, y) + (random.nextDouble() - 0.5) * 3, y);
  }

  double _trackX(int column, double y) {
    final wander = _columnWander[column] * 21;
    return _columnX[column] +
        3 * math.sin(y * 0.031 + wander) +
        1.3 * math.cos(y * 0.089);
  }

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, sliders, _Sprite.trail);
    for (var i = 0; i < clinging; i++) {
      batch.assign(
        first + sliders + i,
        _beadRadius[i] < _spriteSwapRadius ? _Sprite.bead : _Sprite.drop,
      );
    }
    assignRange(batch, sliders + clinging, sliders, _Sprite.drop);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < sliders; i++) {
      _updateSlider(batch, t, i);
    }
    for (var i = 0; i < clinging; i++) {
      _updateBead(batch, t, i);
    }
  }

  void _updateSlider(_SpriteBatch batch, double t, int i) {
    final cycle = (t * (0.02 + 0.035 * _columnTempo[i]) + _columnPhase[i]) % 1;
    final hesitation = 0.88 * math.sin(6 * math.pi * cycle) / (6 * math.pi);
    final y = (cycle - hesitation) * _runLength - 20;
    final x = _trackX(i, y);
    final radius = _columnRadius[i] * (0.85 + 0.3 * cycle);
    final strength = alpha * _headerCalm(x);
    final trailScale = radius / 7;
    _columnY[i] = y;
    batch.place(
      first + i,
      x,
      y - trailScale * _trailHeight / 2,
      trailScale,
      _white,
      strength * 0.8,
    );
    batch.place(
      first + sliders + clinging + i,
      x,
      y,
      radius / _dropRadius,
      _white,
      strength,
    );
  }

  void _updateBead(_SpriteBatch batch, double t, int i) {
    final column = _beadColumn[i];
    final regrowth = column == _unattached
        ? 1.0
        : _regrowth(_columnY[column], _beadY[i]);
    final radius = _beadRadius[i];
    final spriteRadius = radius < _spriteSwapRadius ? _beadPixels : _dropRadius;
    batch.place(
      first + sliders + i,
      _beadX[i],
      _beadY[i] + 0.8 * math.sin(t * 0.42 + i * 1.9),
      radius * regrowth / spriteRadius,
      _white,
      alpha * regrowth * _headerCalm(_beadX[i]),
    );
  }

  double _regrowth(double sliderY, double beadY) {
    if (sliderY < beadY) return 1;
    final progress = (sliderY - beadY) / (_runLength - 20 - beadY);
    return progress >= 1 ? 1 : progress * progress * (3 - 2 * progress);
  }
}

class _Lightning extends _Emitter {
  static const double _schedulePeriod = 112;
  static const List<double> _strikeTimes = [3.2, 17, 31, 47.5, 60, 78, 95];
  static const List<_Sprite> _bolts = [
    _Sprite.boltA,
    _Sprite.boltB,
    _Sprite.boltC,
  ];

  _Lightning() : super(3 + _bolts.length);

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, 3, _Sprite.glowLarge);
    for (var i = 0; i < _bolts.length; i++) {
      batch.assign(first + 3 + i, _bolts[i]);
    }
  }

  @override
  void update(_SpriteBatch batch, double t) {
    final now = t % _schedulePeriod;
    var strike = 0;
    var light = 0.0;
    for (var i = 0; i < _strikeTimes.length; i++) {
      if (now >= _strikeTimes[i]) {
        strike = i;
        light = _flicker(now - _strikeTimes[i]);
      }
    }
    final x = 640 + 34 * math.sin(strike * 2.4);
    batch.place(first, x, 150, 420 / _glowLargeRadius, _ice, 0.4 * light);
    batch.place(first + 1, x, 195, 150 / _glowLargeRadius, _mist, 0.46 * light);
    batch.place(first + 2, x, 350, 66 / _glowLargeRadius, _ice, 0.5 * light);
    for (var i = 0; i < _bolts.length; i++) {
      batch.place(
        first + 3 + i,
        x,
        246,
        0.75,
        _white,
        i == strike % _bolts.length ? light : 0,
      );
    }
  }

  double _flicker(double age) {
    if (age > 1.2) return 0;
    final flash = math.exp(-age * 18);
    if (age < 0.165) return flash;
    return math.max(flash, 0.87 * math.exp(-(age - 0.165) * 9));
  }
}

class _Stars extends _Emitter {
  static const int _haloCount = 12;

  final int stars;
  final Float32List _x;
  final Float32List _y;
  final Float32List _size;
  final Float32List _tempo;

  _Stars(this.stars)
    : _x = Float32List(stars),
      _y = Float32List(stars),
      _size = _noise(stars, 93),
      _tempo = _noise(stars, 94),
      super(stars + _haloCount) {
    final random = math.Random(91);
    for (var i = 0; i < stars; i++) {
      final point = _clearOfHeaderText(
        () => Offset(
          10 + random.nextDouble() * 942,
          6 + random.nextDouble() * 180,
        ),
      );
      _x[i] = point.dx;
      _y[i] = point.dy;
    }
  }

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, _haloCount, _Sprite.glowSmall);
    assignRange(batch, _haloCount, stars, _Sprite.dot);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < stars; i++) {
      final wave = _pulse(t * (0.66 + _tempo[i] * 1.6) + i * 7);
      final twinkle = wave * wave;
      final x = _x[i];
      final y = _y[i];
      batch.place(
        first + _haloCount + i,
        x,
        y,
        (0.45 + _size[i] * 0.7 + twinkle * 0.4) / _dotRadius,
        _starlight,
        0.08 + 0.78 * twinkle,
      );
      if (i < _haloCount) {
        batch.place(
          first + i,
          x,
          y,
          (3.8 + twinkle * 2.3) / _glowSmallRadius,
          _ice,
          twinkle > 0.5 ? twinkle - 0.5 : 0,
        );
      }
    }
  }
}

class _Fireflies extends _Emitter {
  final int flies;
  final Float32List _x;
  final Float32List _y;
  final Float32List _tempo;

  _Fireflies(this.flies)
    : _x = _noise(flies, 101),
      _y = _noise(flies, 102),
      _tempo = _noise(flies, 103),
      super(flies * 2);

  @override
  void assignSprites(_SpriteBatch batch) {
    assignRange(batch, 0, flies, _Sprite.glowSmall);
    assignRange(batch, flies, flies, _Sprite.dot);
  }

  @override
  void update(_SpriteBatch batch, double t) {
    for (var i = 0; i < flies; i++) {
      final home = i.isEven ? 27 + _x[i] * 185 : 812 + _x[i] * 117;
      final x =
          home + 27 * math.sin(0.25 * t + i) + 7.5 * math.sin(0.96 * t + i);
      final y =
          214 +
          _y[i] * 142 +
          22 * math.cos(t * 0.34 + i) +
          4.5 * math.sin(t * 1.4 + i);
      final wave = _pulse(t * (1.2 + _tempo[i]) + _x[i] * 13);
      final glow = wave * wave;
      batch.place(
        first + i,
        x,
        y,
        (8.3 + 4.5 * glow) / _glowSmallRadius,
        _gold,
        0.65 * glow,
      );
      batch.place(
        first + flies + i,
        x,
        y,
        (1.1 + 0.75 * glow) / _dotRadius,
        _firefly,
        glow,
      );
    }
  }
}

const double _glowLargeRadius = 64;
const double _glowSmallRadius = 15;
const double _dotRadius = 6;
const double _rainNearLength = 44;
const double _rainFarLength = 14;
const double _dropRadius = 14;
const double _beadPixels = 6;
const double _trailHeight = 64;
const int _atlasWidth = 944;
const int _atlasHeight = 436;

enum _Sprite {
  glowLarge(0, 0, 128, 128),
  glowSmall(130, 0, 32, 32),
  dot(164, 0, 16, 16),
  glint(182, 0, 44, 12),
  splashRing(228, 0, 36, 8),
  rainNear(266, 0, 6, 50),
  rainFar(274, 0, 4, 18),
  drop(280, 0, 36, 36),
  bead(318, 0, 16, 16),
  trail(336, 0, 12, _trailHeight),
  mist(350, 0, 256, 40),
  wispLong(608, 0, 260, 80),
  wispFull(608, 82, 260, 80),
  shaft(870, 0, 56, 330),
  boltA(0, 166, 214, 268),
  boltB(216, 166, 214, 268),
  boltC(432, 166, 214, 268);

  final double left;
  final double top;
  final double width;
  final double height;

  const _Sprite(this.left, this.top, this.width, this.height);
}

ui.Image _bakeAtlas() {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  _bakeSprite(canvas, _Sprite.glowLarge, _paintGlow);
  _bakeSprite(canvas, _Sprite.glowSmall, _paintGlow);
  _bakeSprite(canvas, _Sprite.dot, _paintDot);
  _bakeSprite(canvas, _Sprite.glint, _paintGlint);
  _bakeSprite(canvas, _Sprite.splashRing, _paintSplashRing);
  _bakeSprite(canvas, _Sprite.rainNear, _paintRainNear);
  _bakeSprite(canvas, _Sprite.rainFar, _paintRainFar);
  _bakeSprite(canvas, _Sprite.drop, _paintDrop);
  _bakeSprite(canvas, _Sprite.bead, _paintBead);
  _bakeSprite(canvas, _Sprite.trail, _paintTrail);
  _bakeSprite(canvas, _Sprite.mist, _paintGlow);
  _bakeSprite(canvas, _Sprite.wispLong, _paintLongWisp);
  _bakeSprite(canvas, _Sprite.wispFull, _paintFullWisp);
  _bakeSprite(canvas, _Sprite.shaft, _paintGlow);
  _bakeSprite(canvas, _Sprite.boltA, (canvas, size) => _paintBolt(canvas, 5));
  _bakeSprite(canvas, _Sprite.boltB, (canvas, size) => _paintBolt(canvas, 18));
  _bakeSprite(canvas, _Sprite.boltC, (canvas, size) => _paintBolt(canvas, 42));
  final picture = recorder.endRecording();
  final image = picture.toImageSync(_atlasWidth, _atlasHeight);
  picture.dispose();
  return image;
}

void _bakeSprite(
  Canvas canvas,
  _Sprite sprite,
  void Function(Canvas canvas, Size size) paint,
) {
  final size = Size(sprite.width, sprite.height);
  canvas
    ..save()
    ..translate(sprite.left, sprite.top)
    ..clipRect(Offset.zero & size);
  paint(canvas, size);
  canvas.restore();
}

void _paintSoftOval(
  Canvas canvas,
  Offset center,
  double radiusX,
  double radiusY,
  Color color,
) {
  canvas
    ..save()
    ..translate(center.dx, center.dy)
    ..scale(radiusX, radiusY)
    ..drawCircle(
      Offset.zero,
      1,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          1,
          [
            color,
            color.withValues(alpha: color.a * 0.55),
            color.withValues(alpha: color.a * 0.14),
            color.withValues(alpha: 0),
          ],
          const [0, 0.34, 0.72, 1],
        ),
    )
    ..restore();
}

void _paintGlow(Canvas canvas, Size size) => _paintSoftOval(
  canvas,
  size.center(Offset.zero),
  size.width / 2 - 1,
  size.height / 2 - 1,
  Colors.white,
);

void _paintDot(Canvas canvas, Size size) => canvas.drawCircle(
  size.center(Offset.zero),
  _dotRadius,
  Paint()..color = Colors.white,
);

void _paintGlint(Canvas canvas, Size size) {
  final glint = Path()
    ..moveTo(0.5, 6)
    ..quadraticBezierTo(17, 3, 43.5, 5.6)
    ..quadraticBezierTo(26, 9, 0.5, 6)
    ..close();
  canvas.drawPath(glint, Paint()..color = Colors.white);
}

void _paintSplashRing(Canvas canvas, Size size) => canvas.drawOval(
  (Offset.zero & size).deflate(1.5),
  Paint()
    ..color = Colors.white
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5,
);

void _paintRainNear(Canvas canvas, Size size) =>
    _paintRainStreak(canvas, size, _rainNearLength, 2.4);

void _paintRainFar(Canvas canvas, Size size) =>
    _paintRainStreak(canvas, size, _rainFarLength, 1.5);

void _paintRainStreak(Canvas canvas, Size size, double length, double width) {
  final x = size.width / 2;
  final top = Offset(x, (size.height - length) / 2);
  final bottom = Offset(x, (size.height + length) / 2);
  canvas.drawLine(
    top,
    bottom,
    Paint()
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..shader = ui.Gradient.linear(
        top,
        bottom,
        const [Color(0x26FFFFFF), Color(0xD9FFFFFF), Color(0xFFFFFFFF)],
        const [0, 0.72, 1],
      ),
  );
}

void _paintDrop(Canvas canvas, Size size) =>
    _paintWaterDrop(canvas, size.center(Offset.zero), _dropRadius);

void _paintBead(Canvas canvas, Size size) =>
    _paintWaterDrop(canvas, size.center(Offset.zero), _beadPixels);

void _paintWaterDrop(Canvas canvas, Offset center, double radius) {
  final body = Path()
    ..moveTo(-0.91, -0.3)
    ..cubicTo(-0.83, -0.84, -0.44, -1.03, 0.03, -1)
    ..cubicTo(0.58, -0.96, 0.85, -0.58, 0.96, -0.06)
    ..cubicTo(1.16, 0.67, 0.51, 1.04, -0.19, 0.98)
    ..cubicTo(-0.88, 0.92, -1.14, 0.4, -0.91, -0.3)
    ..close();
  final topGloss = Path()
    ..moveTo(-0.72, -0.37)
    ..quadraticBezierTo(-0.49, -0.92, 0.14, -0.86);
  final bottomRim = Path()
    ..moveTo(-0.27, 0.8)
    ..quadraticBezierTo(0.39, 0.99, 0.77, 0.33);
  final highlight = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.17
    ..strokeCap = StrokeCap.round;
  canvas
    ..save()
    ..translate(center.dx, center.dy)
    ..scale(radius)
    ..drawPath(
      body,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(-0.15, -1),
          const Offset(0.2, 1),
          const [
            Color(0xBFEDFAFF),
            Color(0xB0132536),
            Color(0x6108192C),
            Color(0x24A7C3DB),
            Color(0xBAEBF8FF),
            Color(0x8A203247),
          ],
          const [0, 0.11, 0.38, 0.65, 0.91, 1],
        ),
    )
    ..drawPath(topGloss, highlight..color = const Color(0xF2FFFFFF))
    ..drawPath(bottomRim, highlight..color = const Color(0xF0F0FAFF))
    ..drawOval(
      Rect.fromCenter(
        center: const Offset(-0.43, -0.56),
        width: 0.4,
        height: 0.28,
      ),
      Paint()..color = Colors.white,
    )
    ..restore();
}

void _paintTrail(Canvas canvas, Size size) {
  final trail = Path()
    ..moveTo(5.2, 0)
    ..quadraticBezierTo(6.8, 17, 4.6, 34)
    ..quadraticBezierTo(4, 49, 2.2, 64)
    ..lineTo(9.8, 64)
    ..quadraticBezierTo(8.4, 47, 7.9, 34)
    ..quadraticBezierTo(8.6, 16, 6.8, 0)
    ..close();
  canvas.drawPath(
    trail,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, size.height),
        const [Color(0x00C7E4FF), Color(0x59D8EEFF), Color(0x33D8EEFF)],
        const [0, 0.85, 1],
      ),
  );
}

const Color _cloudShade = Color(0x6B364E6F);
const Color _cloudBody = Color(0x94F8FBFF);
const Color _cloudCrest = Color(0x80FFFFFF);

void _paintLongWisp(Canvas canvas, Size size) {
  _paintSoftOval(canvas, const Offset(136, 50), 122, 22, _cloudShade);
  _paintSoftOval(canvas, const Offset(112, 40), 110, 17, _cloudBody);
  _paintSoftOval(canvas, const Offset(174, 34), 82, 14, _cloudBody);
  _paintSoftOval(canvas, const Offset(146, 28), 54, 12, _cloudCrest);
}

void _paintFullWisp(Canvas canvas, Size size) {
  _paintSoftOval(canvas, const Offset(130, 54), 124, 24, _cloudShade);
  _paintSoftOval(canvas, const Offset(94, 44), 90, 21, _cloudBody);
  _paintSoftOval(canvas, const Offset(166, 40), 88, 23, _cloudBody);
  _paintSoftOval(canvas, const Offset(118, 30), 52, 18, _cloudCrest);
  _paintSoftOval(canvas, const Offset(186, 28), 40, 14, _cloudCrest);
}

void _paintBolt(Canvas canvas, int seed) {
  final trunk = Path();
  final branches = Path();
  _growBolt(
    math.Random(seed),
    trunk: trunk,
    branches: branches,
    start: const Offset(122, 4),
    endY: 262,
    bias: -0.17,
    depth: 0,
  );
  final bounds = trunk.getBounds().expandToInclude(branches.getBounds());
  final fit = math.min(1.0, 198 / bounds.width);
  final halo = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  canvas
    ..translate(107 - bounds.center.dx * fit, 0)
    ..scale(fit, 1)
    ..drawPath(
      trunk,
      halo
        ..color = const Color(0x26CED4FF)
        ..strokeWidth = 11,
    )
    ..drawPath(
      trunk,
      halo
        ..color = const Color(0x4DCED4FF)
        ..strokeWidth = 6,
    )
    ..drawPath(
      branches,
      halo
        ..color = const Color(0xB8E8EAFF)
        ..strokeWidth = 1.3,
    )
    ..drawPath(
      trunk,
      halo
        ..color = const Color(0xFFFAFAFF)
        ..strokeWidth = 2.3,
    );
}

void _growBolt(
  math.Random random, {
  required Path trunk,
  required Path branches,
  required Offset start,
  required double endY,
  required double bias,
  required int depth,
}) {
  final path = depth == 0 ? trunk : branches;
  final span = endY - start.dy;
  var x = start.dx;
  var y = start.dy;
  var turn = 0.0;
  var nextFork = 0.22 + random.nextDouble() * 0.12;
  path.moveTo(x, y);
  while (y < endY) {
    turn = turn * 0.62 + (random.nextDouble() - 0.5) * 1.25;
    final step = math.min(endY - y, 2 + random.nextDouble() * 7);
    x += step * (turn + bias) + (random.nextDouble() - 0.5) * 6;
    y += step;
    path.lineTo(x, y);
    if (depth < 2 && (y - start.dy) / span > nextFork) {
      final side = random.nextBool() ? 1 : -1;
      _growBolt(
        random,
        trunk: trunk,
        branches: branches,
        start: Offset(x, y),
        endY: y + (endY - y) * (0.27 + 0.5 * random.nextDouble()),
        bias: bias + side * (0.46 + 0.86 * random.nextDouble()),
        depth: depth + 1,
      );
      path.moveTo(x, y);
      nextFork += depth == 0 ? 0.29 : 0.9;
    }
  }
}
