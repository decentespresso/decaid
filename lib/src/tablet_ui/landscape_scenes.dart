import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

enum LandscapeScene {
  lakeSunrise('First light'),
  northernNight('Northern lights'),
  coastalAfternoon('Coastal afternoon');

  final String title;
  const LandscapeScene(this.title);
}

const double _w = 962;
const double _h = 601;

class LandscapeSceneView extends StatelessWidget {
  final LandscapeScene scene;

  const LandscapeSceneView(this.scene, {super.key});

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(painter: LandscapeScenePainter(scene), isComplex: true),
  );
}

class LandscapeScenePainter extends CustomPainter {
  final LandscapeScene scene;

  const LandscapeScenePainter(this.scene);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.max(size.width / _w, size.height / _h);
    canvas.save();
    canvas.translate(
      (size.width - _w * scale) / 2,
      (size.height - _h * scale) / 2,
    );
    canvas.scale(scale);
    canvas.clipRect(const Rect.fromLTWH(0, 0, _w, _h));
    final painter = _ScenePainter(canvas, math.Random(7732 + scene.index));
    switch (scene) {
      case LandscapeScene.lakeSunrise:
        painter.lakeSunrise();
      case LandscapeScene.northernNight:
        painter.northernNight();
      case LandscapeScene.coastalAfternoon:
        painter.coastalAfternoon();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(LandscapeScenePainter oldDelegate) =>
      oldDelegate.scene != scene;
}

class _ScenePainter {
  final Canvas canvas;
  final math.Random random;
  final Paint paint = Paint()..isAntiAlias = true;

  _ScenePainter(this.canvas, this.random);

  void verticalGradient(double top, double bottom, List<Color> colors) {
    paint.shader = ui.Gradient.linear(
      Offset(0, top),
      Offset(0, bottom),
      colors,
      [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)],
    );
    canvas.drawRect(Rect.fromLTWH(0, top, _w, bottom - top), paint);
    paint.shader = null;
  }

  void glow(Offset center, double radius, Color color) {
    paint.shader = ui.Gradient.radial(center, radius, [
      color,
      color.withValues(alpha: 0),
    ]);
    canvas.drawCircle(center, radius, paint);
    paint.shader = null;
  }

  void disc(Offset center, double radius, Color color) {
    paint.color = color;
    canvas.drawCircle(center, radius, paint);
  }

  double rough(double x, int seed) =>
      18 * math.sin(x / 61 + seed) +
      9 * math.sin(x / 23 + seed * 1.7) +
      4 * math.sin(x / 9 + seed * 2.3) +
      1.6 * math.sin(x / 3.1 + seed * 3.1);

  void ridge(
    double Function(double x) height,
    Color color, {
    int seed = 1,
    double roughness = 1,
    double pines = 0,
    Color? pineColor,
  }) {
    final path = Path()..moveTo(0, _h);
    for (double x = 0; x <= _w; x += 3) {
      path.lineTo(x, height(x) + roughness * rough(x, seed));
    }
    path
      ..lineTo(_w, _h)
      ..close();
    paint.color = color;
    canvas.drawPath(path, paint);
    if (pines <= 0) return;
    for (double x = 0; x <= _w; x += 7 + random.nextDouble() * 6) {
      final base = height(x) + roughness * rough(x, seed) + 3;
      pine(
        x,
        base,
        pines * (0.4 + _pow(random.nextDouble(), 2)),
        pineColor ?? color,
      );
    }
  }

  void pine(double x, double base, double height, Color color) {
    final width = height * 0.32;
    final path = Path();
    for (var tier = 0; tier < 4; tier++) {
      final t = tier / 4;
      final tierBase = base - height * t * 0.78;
      final tierWidth = width * (1 - t * 0.7);
      path
        ..moveTo(x - tierWidth / 2, tierBase)
        ..lineTo(x, tierBase - height * 0.42)
        ..lineTo(x + tierWidth / 2, tierBase)
        ..close();
    }
    paint.color = color;
    canvas.drawPath(path, paint);
    canvas.drawRect(Rect.fromLTWH(x - 0.8, base - 2, 1.6, 4), paint);
  }

  void reflection(double top, List<Color> water, Color glitter, Offset source) {
    verticalGradient(top, _h, water);
    paint.color = glitter;
    for (var i = 0; i < 260; i++) {
      final depth = random.nextDouble();
      final y = top + depth * (_h - top);
      final spread = 18 + depth * 150;
      final x = source.dx + (random.nextDouble() - 0.5) * spread;
      paint.color = glitter.withValues(alpha: 0.25 + random.nextDouble() * 0.5);
      canvas.drawRect(
        Rect.fromLTWH(x, y, 4 + random.nextDouble() * 16, 0.9),
        paint,
      );
    }
    for (var i = 0; i < 900; i++) {
      final y = top + _pow(random.nextDouble(), 1.4) * (_h - top);
      paint.color = glitter.withValues(alpha: random.nextDouble() * 0.12);
      canvas.drawRect(
        Rect.fromLTWH(
          random.nextDouble() * _w,
          y,
          3 + random.nextDouble() * 22,
          0.6,
        ),
        paint,
      );
    }
  }

  void lakeSunrise() {
    verticalGradient(0, 380, const [
      Color(0xFF426C87),
      Color(0xFFAABDC1),
      Color(0xFFFFCC9A),
      Color(0xFFFFDFA1),
    ]);
    const sun = Offset(641, 195);
    glow(sun, 285, const Color(0xBDFFB064));
    glow(sun, 102, const Color(0xE6FFEFB4));
    disc(sun, 29, const Color(0xFFFFF8D1));
    ridge(
      (x) => 252 + 27 * math.sin(x / 77) + 22 * math.cos(x / 49),
      const Color(0xFFCA9079),
      seed: 1,
      roughness: 1.1,
    );
    paint.shader = ui.Gradient.linear(
      const Offset(0, 110),
      const Offset(0, 330),
      const [
        Color(0xFF785657),
        Color(0xFF756068),
        Color(0xFFAC8172),
        Color(0xFFEDAC7A),
      ],
      const [0, 0.35, 0.7, 1],
    );
    final peaks = Path()..moveTo(0, 400);
    const points = [
      [0.0, 225.0],
      [103.0, 162.0],
      [169.0, 213.0],
      [227.0, 151.0],
      [303.0, 194.0],
      [420.0, 284.0],
      [539.0, 217.0],
      [595.0, 265.0],
      [647.0, 228.0],
      [709.0, 154.0],
      [731.0, 170.0],
      [787.0, 95.0],
      [821.0, 141.0],
      [844.0, 134.0],
      [962.0, 242.0],
    ];
    for (final point in points) {
      peaks.lineTo(point[0], point[1]);
    }
    peaks
      ..lineTo(_w, 400)
      ..close();
    canvas.drawPath(peaks, paint);
    paint.shader = null;
    paint.color = const Color(0x69FFAC6B);
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      if (b[1] >= a[1]) continue;
      canvas.drawPath(
        Path()
          ..moveTo(a[0] + (b[0] - a[0]) * 0.55, a[1] + (b[1] - a[1]) * 0.55)
          ..lineTo(b[0], b[1])
          ..lineTo(b[0] + 14, b[1] + 70)
          ..close(),
        paint,
      );
    }
    ridge(
      (x) => 314 - 110 * _pow((x - 562).abs() / 550, 1.1),
      const Color(0xFF6B6266),
      seed: 18,
      roughness: 0.7,
      pines: 9,
    );
    ridge(
      (x) => 348 - 125 * _pow((x - 499).abs() / 510, 1.5),
      const Color(0xFF34474F),
      seed: 4,
      roughness: 0.65,
      pines: 18,
    );
    ridge(
      (x) => 365 - 122 * _pow((x - 468).abs() / 550, 2.5),
      const Color(0xFF233D41),
      seed: 15,
      roughness: 0.45,
      pines: 25,
    );
    glow(const Offset(550, 298), 242, const Color(0x77FFB361));
    for (var i = 0; i < 70; i++) {
      final x = 713 + random.nextDouble() * 270;
      pine(
        x,
        375,
        15 + _pow(random.nextDouble(), 2) * (x - 680) * 0.34,
        const Color(0xFF122E31),
      );
    }
    paint.color = const Color(0xFF223333);
    canvas.drawRect(const Rect.fromLTWH(0, 369, _w, 7), paint);
    reflection(
      376,
      const [Color(0xFF5C8079), Color(0xFF2F5A60), Color(0xFF123D47)],
      const Color(0xFFFFE2B0),
      sun,
    );
    for (var i = 0; i < 22; i++) {
      pine(
        random.nextDouble() * 188 - 18,
        470 + random.nextDouble() * 150,
        120 + random.nextDouble() * 290,
        const Color(0xFF0B2528),
      );
    }
    for (var i = 0; i < 24; i++) {
      pine(
        random.nextDouble() * 121 + 878,
        558 + random.nextDouble() * 150,
        100 + random.nextDouble() * 157,
        const Color(0xFF10292D),
      );
    }
  }

  void northernNight() {
    verticalGradient(0, 475, const [
      Color(0xFF060E25),
      Color(0xFF13234D),
      Color(0xFF365895),
      Color(0xFFC191AB),
    ]);
    glow(const Offset(530, 255), 340, const Color(0x903637AC));
    glow(const Offset(254, 345), 245, const Color(0x762EEAC0));
    for (var i = 0; i < 520; i++) {
      final r = _pow(random.nextDouble(), 5);
      disc(
        Offset(random.nextDouble() * _w, random.nextDouble() * 392),
        0.3 + r * 1.2,
        Color.fromARGB((90 + random.nextInt(165)), 243, 255, 255),
      );
    }
    for (var band = 0; band < 3; band++) {
      final topColor = band == 1
          ? const Color(0x998B7BDE)
          : const Color(0x5200DDC0);
      final midColor = band == 1
          ? const Color(0xFFA882FF)
          : const Color(0xFF57FFD5);
      for (double x = -8; x < 970; x += 2.2) {
        final base =
            148 +
            band * 50 +
            64 * math.sin((x + band * 90) / 185) +
            52 * math.cos(x / 98 + band * 0.5) +
            20 * math.sin(x / 54);
        final top =
            base -
            100 -
            80 * _pow(math.sin(x / 130), 2) -
            random.nextDouble() * 28;
        final alpha =
            0.28 * (0.28 + 0.72 * _pow(math.sin(1.7 + x / 166 + band), 2));
        paint.shader = ui.Gradient.linear(
          Offset(x, top),
          Offset(x, base + 25),
          [
            topColor.withValues(alpha: 0),
            topColor.withValues(alpha: topColor.a * alpha),
            midColor.withValues(alpha: alpha),
            midColor.withValues(alpha: 0),
          ],
          const [0, 0.35, 0.8, 1],
        );
        canvas.drawRect(Rect.fromLTRB(x, top, x + 2.4, base + 25), paint);
      }
    }
    paint.shader = null;
    glow(const Offset(761, 174), 82, const Color(0x47D2F5FF));
    disc(const Offset(761, 174), 15, const Color(0xFFEFFBFF));
    ridge(
      (x) => 358 + 42 * math.sin(x / 98) + 34 * math.cos(x / 52),
      const Color(0xFF55658B),
      seed: 2,
      roughness: 1.1,
    );
    ridge(
      (x) => 387 - 44 * math.sin(x / 129) - 17 * math.cos(x / 76),
      const Color(0xFF162B53),
      seed: 6,
      roughness: 0.78,
      pines: 7,
    );
    ridge(
      (x) => 428 - 85 * _pow((x - 388).abs() / 588, 1.7),
      const Color(0xFF071A32),
      seed: 3,
      roughness: 0.36,
      pines: 21,
    );
    for (var i = 0; i < 24; i++) {
      final x = 680 + random.nextDouble() * 132;
      glow(Offset(x, 418), 5, const Color(0x55FFA833));
      paint.color = const Color(0xFFFFCC8B);
      canvas.drawRect(Rect.fromLTWH(x, 416, 1.8, 1.5), paint);
    }
    reflection(
      430,
      const [Color(0xFF1C2D5C), Color(0xFF0E1838), Color(0xFF060F27)],
      const Color(0xFFB0BBFF),
      const Offset(761, 430),
    );
    for (var i = 0; i < 26; i++) {
      pine(
        760 + random.nextDouble() * 220,
        545 + random.nextDouble() * 125,
        65 + random.nextDouble() * (i / 26) * 300,
        const Color(0xFF050D1C),
      );
    }
  }

  void coastalAfternoon() {
    verticalGradient(0, 270, const [
      Color(0xFF3D96BD),
      Color(0xFF8CD3E1),
      Color(0xFFFFF0CB),
    ]);
    const sun = Offset(623, 127);
    glow(sun, 126, const Color(0x66FFFFBE));
    disc(sun, 49, const Color(0xFFFFF4B5));
    for (var i = 0; i < 14; i++) {
      final x = random.nextDouble() * 1100 - 60;
      final y = 30 + random.nextDouble() * 110;
      paint.color = const Color(0x22FFFCE3);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(x, y), width: 160, height: 10),
        paint,
      );
    }
    ridge(
      (x) => 271 + 46 * math.sin(x / 120) + 21 * math.sin(x / 63),
      const Color(0xFF80B4BB),
      seed: 7,
      roughness: 0.26,
    );
    reflection(
      267,
      const [Color(0xFF217FA0), Color(0xFF059BA8), Color(0xFF82D6BA)],
      const Color(0xFFFFFCCA),
      sun,
    );
    _boat(const Offset(583, 349), 1);
    _boat(const Offset(664, 295), 0.46);
    _boat(const Offset(478, 406), 0.66);
    ridge(
      (x) => 540 - (x - 562) * 0.97 + 20 * math.sin(x / 22),
      const Color(0xFF987962),
      seed: 12,
      roughness: 0.58,
    );
    ridge(
      (x) => 542 - (x - 597) * 0.97 + 22 * math.sin(x / 22),
      const Color(0xFF476449),
      seed: 15,
      roughness: 0.74,
    );
    const palette = [
      Color(0xFFFFE7B4),
      Color(0xFFFFC284),
      Color(0xFFF09A6D),
      Color(0xFFFFF2CD),
      Color(0xFFE88A62),
    ];
    for (var row = 0; row < 12; row++) {
      for (var col = 0; col < 6; col++) {
        final x = 860 - row * 26 + random.nextDouble() * 50 + col * 43;
        final y = 152 + row * 32 + random.nextDouble() * 35;
        _house(
          Offset(x, y),
          0.46 + row * 0.075,
          palette[random.nextInt(palette.length)],
        );
      }
    }
    for (var i = 0; i < 18; i++) {
      _house(
        Offset(
          400 + random.nextDouble() * 600,
          526 + random.nextDouble() * 112,
        ),
        1.5,
        palette[random.nextInt(palette.length)],
      );
    }
    _leaves(const Offset(919, 2), 195);
    _leaves(const Offset(968, 130), 100);
    _leaves(const Offset(334, 561), 138);
    _leaves(const Offset(517, 601), 99);
  }

  void _boat(Offset at, double scale) {
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.scale(scale);
    paint.color = const Color(0xFF183F4B);
    canvas.drawPath(
      Path()
        ..moveTo(-15, 0)
        ..lineTo(13, 0)
        ..lineTo(9, 4)
        ..lineTo(-11, 4)
        ..close(),
      paint,
    );
    paint.color = const Color(0xFFFFF4D9);
    canvas.drawPath(
      Path()
        ..moveTo(-11, -2)
        ..lineTo(1, -34)
        ..lineTo(1, -2)
        ..close(),
      paint,
    );
    paint.color = const Color(0xFFFFFBEE);
    canvas.drawPath(
      Path()
        ..moveTo(3, -29)
        ..lineTo(12, -2)
        ..lineTo(3, -2)
        ..close(),
      paint,
    );
    canvas.restore();
  }

  void _house(Offset at, double scale, Color wall) {
    final width = 27 + random.nextDouble() * 24;
    final height = 30 + random.nextDouble() * 42;
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.scale(scale);
    paint.color = wall;
    canvas.drawRect(Rect.fromLTWH(0, 0, width, height), paint);
    paint.color = const Color(0xFFA45642);
    canvas.drawPath(
      Path()
        ..moveTo(width, 0)
        ..lineTo(width + 14, -6)
        ..lineTo(width + 14, height - 5)
        ..lineTo(width, height)
        ..close(),
      paint,
    );
    paint.color = const Color(0xFFCF512E);
    canvas.drawPath(
      Path()
        ..moveTo(-2, 0)
        ..lineTo(12, -10)
        ..lineTo(width + 16, -10)
        ..lineTo(width + 2, 0)
        ..close(),
      paint,
    );
    paint.color = const Color(0xFF1F5050);
    for (double y = 9; y < height - 10; y += 17) {
      for (double x = 5; x < width - 6; x += 11) {
        canvas.drawRect(Rect.fromLTWH(x, y, 5, 9), paint);
      }
    }
    canvas.restore();
  }

  void _leaves(Offset at, double radius) {
    const greens = [
      Color(0xFF0F423A),
      Color(0xFF286041),
      Color(0xFF63803D),
      Color(0xFF174F39),
    ];
    for (var i = 0; i < 48; i++) {
      final angle = random.nextDouble() * math.pi * 2;
      final distance = random.nextDouble() * radius;
      final center =
          at + Offset(math.cos(angle), math.sin(angle) * 0.65) * distance;
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angle);
      paint.color = greens[i % greens.length];
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset.zero,
          width: 30 + random.nextDouble() * 54,
          height: 10 + random.nextDouble() * 16,
        ),
        paint,
      );
      canvas.restore();
    }
    for (var i = 0; i < 5; i++) {
      final lemon =
          at +
          Offset(
            (random.nextDouble() - 0.5) * radius * 1.9,
            random.nextDouble() * radius * 0.6,
          );
      disc(lemon, 13, const Color(0xFFF9AF13));
      disc(lemon - const Offset(3, 3), 9, const Color(0xFFFFDA36));
    }
  }
}

double _pow(num x, num exponent) => math.pow(x, exponent).toDouble();
