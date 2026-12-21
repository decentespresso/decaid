import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';

const double dialDesignSize = 506;
const double dialCenter = dialDesignSize / 2;
const double dialStartAngle = -130;
const double dialSweepAngle = 260;
const double dialArcRadius = 226;
const double dialArcWidth = 10;
const double dialTickOuterRadius = 215;
const double dialInnerDiscRadius = dialCenter - 61;

Offset dialPoint(double angleDegrees, double radius, [double scale = 1]) {
  final radians = angleDegrees * math.pi / 180;
  return Offset(
    (dialCenter + radius * math.sin(radians)) * scale,
    (dialCenter - radius * math.cos(radians)) * scale,
  );
}

double dialAngleFor(double fraction) =>
    dialStartAngle + dialSweepAngle * fraction.clamp(0.0, 1.0);

@immutable
class DialScale {
  final double min;
  final double max;
  final int tickCount;
  final int majorEvery;
  final int labelEvery;
  final String unitSuffix;
  final double labelOffset;

  const DialScale({
    required this.min,
    required this.max,
    required this.tickCount,
    required this.majorEvery,
    required this.labelEvery,
    this.unitSuffix = '',
    this.labelOffset = 0,
  });

  static const yield = DialScale(
    min: 15,
    max: 75,
    tickCount: 60,
    majorEvery: 5,
    labelEvery: 10,
  );

  static const percent = DialScale(
    min: 0,
    max: 100,
    tickCount: 100,
    majorEvery: 10,
    labelEvery: 20,
    unitSuffix: '%',
  );

  double fractionOf(double value) =>
      ((value - min) / (max - min)).clamp(0.0, 1.0);

  double valueAt(double fraction) => min + (max - min) * fraction;

  String labelAt(int tick) {
    final value = valueAt(tick / tickCount);
    return '${value.round()}$unitSuffix';
  }

  @override
  bool operator ==(Object other) =>
      other is DialScale &&
      other.min == min &&
      other.max == max &&
      other.tickCount == tickCount &&
      other.majorEvery == majorEvery &&
      other.labelEvery == labelEvery &&
      other.unitSuffix == unitSuffix;

  @override
  int get hashCode =>
      Object.hash(min, max, tickCount, majorEvery, labelEvery, unitSuffix);
}

class DialFacePainter extends CustomPainter {
  final DialTheme theme;
  final DialScale scale;
  final bool compactLabels;

  DialFacePainter({
    required this.theme,
    required this.scale,
    this.compactLabels = false,
  });

  final Paint _fill = Paint()..isAntiAlias = true;
  final Paint _stroke = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / dialDesignSize;
    canvas.save();
    canvas.scale(s);
    _paintOuterDisc(canvas);
    _paintInnerDisc(canvas);
    _paintTrack(canvas);
    _paintTicks(canvas);
    _paintLabels(canvas);
    canvas.restore();
  }

  void _paintOuterDisc(Canvas canvas) {
    const center = Offset(dialCenter, dialCenter);
    const rect = Rect.fromLTWH(0, 0, dialDesignSize, dialDesignSize);
    _fill.shader = ui.Gradient.radial(
      const Offset(dialCenter, dialCenter + 18),
      dialCenter + 30,
      [
        theme.darkEdge.withValues(alpha: theme.isDark ? 0.55 : 0.18),
        theme.darkEdge.withValues(alpha: 0),
      ],
      const [0.82, 1],
    );
    canvas.drawCircle(
      const Offset(dialCenter, dialCenter + 10),
      dialCenter + 8,
      _fill,
    );

    _fill.shader = ui.Gradient.linear(
      rect.topLeft,
      rect.bottomRight,
      theme.discOuter,
      _evenStops(theme.discOuter.length),
    );
    canvas.drawCircle(center, dialCenter, _fill);

    if (theme.specular.any((color) => color.a > 0)) {
      _fill.shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        theme.specular,
        theme.specularStops,
      );
      canvas.drawCircle(center, dialCenter, _fill);
    }
    _fill.shader = null;

    _stroke
      ..strokeWidth = 2
      ..shader = null
      ..color = theme.discRim;
    canvas.drawCircle(center, dialCenter - 8, _stroke);

    _stroke
      ..strokeWidth = 1.5
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        [
          theme.faint,
          theme.glint,
          theme.glint.withValues(alpha: 0),
          theme.darkEdge,
          theme.glint.withValues(alpha: 0.06),
          theme.glint,
          theme.faint,
        ],
        const [0, 0.12, 0.26, 0.43, 0.63, 0.86, 1],
      );
    canvas.drawCircle(center, dialCenter - 0.75, _stroke);
    _stroke.shader = null;
  }

  void _paintInnerDisc(Canvas canvas) {
    const center = Offset(dialCenter, dialCenter);
    final rect = Rect.fromCircle(center: center, radius: dialInnerDiscRadius);
    _fill.shader = ui.Gradient.linear(
      rect.topLeft,
      rect.bottomRight,
      theme.discInner,
      _evenStops(theme.discInner.length),
    );
    canvas.drawCircle(center, dialInnerDiscRadius, _fill);
    _fill.shader = ui.Gradient.radial(
      Offset(center.dx + 12, rect.top),
      dialInnerDiscRadius * 1.1,
      [
        theme.glint.withValues(alpha: theme.isDark ? 0.10 : 0.35),
        theme.glint.withValues(alpha: 0),
      ],
    );
    canvas.drawCircle(center, dialInnerDiscRadius, _fill);
    _fill.shader = null;
    _stroke
      ..strokeWidth = 1
      ..color = theme.faint;
    canvas.drawCircle(center, dialInnerDiscRadius, _stroke);
  }

  void _paintTrack(Canvas canvas) {
    _stroke
      ..strokeWidth = dialArcWidth
      ..strokeCap = StrokeCap.round
      ..color = theme.track;
    canvas.drawArc(
      Rect.fromCircle(
        center: const Offset(dialCenter, dialCenter),
        radius: dialArcRadius,
      ),
      _canvasRadians(dialStartAngle),
      dialSweepAngle * math.pi / 180,
      false,
      _stroke,
    );
    _stroke.strokeCap = StrokeCap.butt;
  }

  void _paintTicks(Canvas canvas) {
    _stroke.strokeCap = StrokeCap.round;
    for (var tick = 0; tick <= scale.tickCount; tick++) {
      final angle = dialAngleFor(tick / scale.tickCount);
      final major = tick % scale.majorEvery == 0;
      final inner = major ? 199.0 : (tick.isOdd ? 209.0 : 205.0);
      _stroke
        ..strokeWidth = major ? 2.7 : 1.4
        ..color = major
            ? theme.number
            : (tick.isOdd ? theme.tick : theme.minorTick);
      canvas.drawLine(
        dialPoint(angle, dialTickOuterRadius),
        dialPoint(angle, inner),
        _stroke,
      );
    }
    _stroke.strokeCap = StrokeCap.butt;
  }

  void _paintLabels(Canvas canvas) {
    final radius = compactLabels ? 176.0 : 181.0;
    for (var tick = 0; tick <= scale.tickCount; tick += scale.labelEvery) {
      final painter = _labelPainter(scale.labelAt(tick));
      final anchor = dialPoint(dialAngleFor(tick / scale.tickCount), radius);
      painter.paint(
        canvas,
        anchor - Offset(painter.width / 2, painter.height / 2),
      );
      painter.dispose();
    }
  }

  TextPainter _labelPainter(String label) => TextPainter(
    text: TextSpan(
      text: label,
      style: TextStyle(
        color: theme.number,
        fontSize: compactLabels ? 15 : 17,
        fontWeight: FontWeight.w500,
        fontFeatures: const [ui.FontFeature.tabularFigures()],
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  bool shouldRepaint(DialFacePainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish ||
      oldDelegate.scale != scale ||
      oldDelegate.compactLabels != compactLabels;
}

class DialArcPainter extends CustomPainter {
  final DialTheme theme;
  final ValueListenable<double> progress;
  final bool showThumb;

  DialArcPainter({
    required this.theme,
    required this.progress,
    this.showThumb = true,
  }) : super(repaint: progress);

  final Paint _arc = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = dialArcWidth;
  final Paint _glow = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = dialArcWidth + 9;
  final Paint _fill = Paint()..isAntiAlias = true;
  final Paint _ring = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  static const Rect _arcRect = Rect.fromLTWH(
    dialCenter - dialArcRadius,
    dialCenter - dialArcRadius,
    dialArcRadius * 2,
    dialArcRadius * 2,
  );
  bool _shadersReady = false;

  void _prepareShaders() {
    _arc.shader = ui.Gradient.linear(
      const Offset(0, dialDesignSize),
      const Offset(dialDesignSize, 0),
      theme.arc,
      const [0, 0.54, 1],
    );
    _glow.color = theme.touch.withValues(alpha: theme.isDark ? 0.16 : 0.14);
    _ring.color = theme.touch;
    _shadersReady = true;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!_shadersReady) _prepareShaders();
    final fraction = progress.value.clamp(0.0, 1.0);
    canvas.save();
    canvas.scale(size.width / dialDesignSize);
    final sweep = dialSweepAngle * fraction * math.pi / 180;
    if (fraction > 0) {
      final start = _canvasRadians(dialStartAngle);
      canvas.drawArc(_arcRect, start, sweep, false, _glow);
      canvas.drawArc(_arcRect, start, sweep, false, _arc);
    }
    if (showThumb) {
      _paintThumb(canvas, dialPoint(dialAngleFor(fraction), dialArcRadius));
    }
    canvas.restore();
  }

  void _paintThumb(Canvas canvas, Offset center) {
    _fill.shader = ui.Gradient.radial(center, 39, [
      theme.touch.withValues(alpha: 0.43),
      theme.touch.withValues(alpha: 0),
    ]);
    canvas.drawCircle(center, 39, _fill);
    _fill
      ..shader = null
      ..color = theme.knob;
    canvas.drawCircle(center, 14, _fill);
    canvas.drawCircle(center, 14, _ring);
    _fill.color = theme.core;
    canvas.drawCircle(center, 9, _fill);
  }

  @override
  bool shouldRepaint(DialArcPainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish ||
      oldDelegate.showThumb != showThumb ||
      oldDelegate.progress != progress;
}

double _canvasRadians(double dialDegrees) => (dialDegrees - 90) * math.pi / 180;

List<double> _evenStops(int count) => count < 2
    ? const [0, 1]
    : [for (var i = 0; i < count; i++) i / (count - 1)];
