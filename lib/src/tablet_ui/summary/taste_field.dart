import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:reaprime/src/models/data/taste_point.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart'
    show formatRating;
import 'package:reaprime/src/tablet_ui/summary/taste_motion.dart';
import 'package:reaprime/src/tablet_ui/summary/taste_swells.dart';

typedef PastTaste = ({TastePoint taste, double? rating});

const double tasteMarkerRadius = 22;
const double tasteMarkerPressedRadius = 30;
const double tasteCornerRadius = 24;
const double _pastRadius = 13;

@immutable
class TasteFrame {
  static const double inset = 30;

  final Size size;

  const TasteFrame(this.size);

  double get _reachX => size.width / 2 - inset;

  double get _reachY => size.height / 2 - inset;

  Offset place(Offset unit) => Offset(
    size.width / 2 + unit.dx * _reachX,
    size.height / 2 - unit.dy * _reachY,
  );

  Offset unitAt(Offset local) => Offset(
    ((local.dx - size.width / 2) / _reachX).clamp(-1.0, 1.0),
    ((size.height / 2 - local.dy) / _reachY).clamp(-1.0, 1.0),
  );

  @override
  bool operator ==(Object other) => other is TasteFrame && other.size == size;

  @override
  int get hashCode => size.hashCode;
}

@immutable
class TasteColors {
  static const ink = Color(0xFF11151D);
  static const _dark = TasteColors._(
    sour: Color(0xFFE4DC5C),
    bitter: Color(0xFFB993F5),
    strong: Color(0xFFFF9A5C),
    watery: Color(0xFF6DB1FF),
  );
  static const _light = TasteColors._(
    sour: Color(0xFFC9B400),
    bitter: Color(0xFF8E5FD9),
    strong: Color(0xFFE2702A),
    watery: Color(0xFF3D86E0),
  );

  final Color sour;
  final Color bitter;
  final Color strong;
  final Color watery;

  const TasteColors._({
    required this.sour,
    required this.bitter,
    required this.strong,
    required this.watery,
  });

  static TasteColors of(DialTheme theme) => theme.isDark ? _dark : _light;
}

class TasteLettering {
  static const int _fadeSteps = 8;

  final Map<(String, double, int, FontWeight), TextPainter> _laidOut = {};

  void paint(
    Canvas canvas,
    String text,
    Offset center, {
    required double fontSize,
    required Color color,
    FontWeight weight = FontWeight.w700,
    double opacity = 1,
  }) {
    final step = (opacity * _fadeSteps).round();
    if (step == 0) return;
    final shade = color.withValues(alpha: color.a * step / _fadeSteps);
    final painter = _laidOut.putIfAbsent(
      (text, fontSize, shade.toARGB32(), weight),
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: shade,
            fontFamily: dialFontFamily,
            fontSize: fontSize,
            height: 1,
            fontWeight: weight,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(),
    );
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
  }

  void clear() {
    for (final painter in _laidOut.values) {
      painter.dispose();
    }
    _laidOut.clear();
  }
}

class TasteSurfacePainter extends CustomPainter {
  final DialTheme theme;

  TasteSurfacePainter({required this.theme});

  @override
  void paint(Canvas canvas, Size size) {
    final surface = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(tasteCornerRadius),
    );
    canvas.drawRRect(surface, Paint()..color = theme.soft);
    canvas.drawRRect(
      surface,
      Paint()
        ..color = theme.border
        ..style = PaintingStyle.stroke,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: size.center(Offset.zero),
        width: 0.4 * (size.width / 2 - TasteFrame.inset) + 28,
        height: 0.4 * (size.height / 2 - TasteFrame.inset) + 28,
      ),
      Paint()..color = theme.active.withValues(alpha: 0.16),
    );
  }

  @override
  bool shouldRepaint(TasteSurfacePainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish;
}

class TasteFieldPainter extends CustomPainter {
  static const double _litFrom = 0.2;
  static const double _wordSize = 18;
  static const double _wordGrowth = 12;
  static const double _readoutSize = 32;
  static const double _readoutLine = 38;

  final TasteMotion motion;
  final DialTheme theme;
  final List<PastTaste> past;
  final TasteSwells swells;
  final TasteLettering lettering;

  TasteFieldPainter({
    required this.motion,
    required this.theme,
    required this.past,
    required this.swells,
    required this.lettering,
  }) : super(repaint: motion);

  @override
  void paint(Canvas canvas, Size size) {
    final frame = TasteFrame(size);
    final colors = TasteColors.of(theme);
    final puck = frame.place(motion.position);
    final shown = motion.position * motion.presence;
    final strong = shown.dy > 0;
    final sour = shown.dx < 0;
    swells.paint(
      canvas,
      top: strong,
      horizontal: _swell(
        amount: shown.dy.abs(),
        base: 58,
        rise: 88 + 54 * motion.press,
        at: puck.dx,
        color: strong ? colors.strong : colors.watery,
      ),
      left: sour,
      vertical: _swell(
        amount: shown.dx.abs(),
        base: 88,
        rise: 66 + 58 * motion.press,
        at: puck.dy,
        color: sour ? colors.sour : colors.bitter,
      ),
    );
    _paintPast(canvas, frame);
    _paintWord(canvas, 'Strong', Offset(size.width / 2, 34), shown.dy);
    _paintWord(
      canvas,
      'Watery',
      Offset(size.width / 2, size.height - 34),
      -shown.dy,
    );
    _paintWord(canvas, 'Sour', Offset(48, size.height / 2), -shown.dx);
    _paintWord(
      canvas,
      'Bitter',
      Offset(size.width - 48, size.height / 2),
      shown.dx,
    );
    _paintReadout(canvas, size);
  }

  static TasteSwell _swell({
    required double amount,
    required double base,
    required double rise,
    required double at,
    required Color color,
  }) => (
    amount: amount,
    base: math.min(1, amount / _litFrom) * base,
    rise: amount * rise,
    spread: 70 + amount * 44,
    at: at,
    color: color,
  );

  void _paintWord(Canvas canvas, String word, Offset center, double toward) {
    final amount = math.max(0.0, toward);
    lettering.paint(
      canvas,
      word,
      center,
      fontSize: ((_wordSize + amount * _wordGrowth) * 2).round() / 2,
      color: amount > _litFrom ? TasteColors.ink : theme.foreground,
    );
  }

  void _paintReadout(Canvas canvas, Size size) {
    if (motion.press == 0) return;
    final position = motion.position;
    final taste = TastePoint(balance: position.dx, strength: position.dy);
    final parts = taste.descriptionParts;
    final lines = [
      for (final part in parts.isEmpty ? const ['just right'] : parts)
        part[0].toUpperCase() + part.substring(1),
    ];
    final middle = Offset(
      size.width * (0.5 + 0.2 * motion.aside.dx),
      size.height * (0.5 - 0.2 * motion.aside.dy),
    );
    for (final (index, line) in lines.indexed) {
      lettering.paint(
        canvas,
        line,
        middle.translate(0, (index - (lines.length - 1) / 2) * _readoutLine),
        fontSize: _readoutSize,
        color: theme.foreground,
        opacity: motion.press,
      );
    }
  }

  void _paintPast(Canvas canvas, TasteFrame frame) {
    final opacity = motion.presence * (1 - motion.press);
    if (past.isEmpty || opacity < 0.01) return;
    final fill = Paint()
      ..color = theme.backdrop[1].withValues(alpha: 0.78 * opacity);
    final ring = Paint()
      ..color = theme.accent.withValues(alpha: 0.7 * opacity)
      ..style = PaintingStyle.stroke;
    for (final (:taste, :rating) in past) {
      final center = frame.place(taste.asOffset);
      canvas.drawCircle(center, _pastRadius, fill);
      canvas.drawCircle(center, _pastRadius, ring);
      if (rating == null || opacity < 0.5) continue;
      lettering.paint(
        canvas,
        formatRating(rating),
        center,
        fontSize: 13,
        color: theme.foreground,
        weight: FontWeight.w400,
      );
    }
  }

  @override
  bool shouldRepaint(TasteFieldPainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish ||
      !identical(oldDelegate.past, past) ||
      !identical(oldDelegate.swells, swells) ||
      !identical(oldDelegate.motion, motion);
}

extension TasteOffset on TastePoint {
  Offset get asOffset => Offset(balance, strength);
}

class TasteMarkerFlow extends FlowDelegate {
  final TasteMotion motion;

  TasteMarkerFlow(this.motion) : super(repaint: motion);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      const BoxConstraints.tightFor(
        width: tasteMarkerPressedRadius * 2,
        height: tasteMarkerPressedRadius * 2,
      );

  @override
  void paintChildren(FlowPaintingContext context) {
    final center = TasteFrame(context.size).place(motion.position);
    const rest = tasteMarkerRadius / tasteMarkerPressedRadius;
    final scale = rest + (1 - rest) * motion.press;
    final corner =
        center - const Offset(1, 1) * (tasteMarkerPressedRadius * scale);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(corner.dx, corner.dy, 0)
        ..scaleByDouble(scale, scale, 1, 1),
    );
  }

  @override
  bool shouldRepaint(TasteMarkerFlow oldDelegate) =>
      !identical(oldDelegate.motion, motion);
}
