import 'package:flutter/material.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/water_tank.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';

const double tankLowMarginMillimeters = 5;

bool isTankLow(De1WaterLevels levels) =>
    levels.currentLevel <= levels.refillLevel + tankLowMarginMillimeters;

class TankGauge extends StatelessWidget {
  final De1WaterLevels? levels;
  final Size size;
  final double? markerLevel;

  const TankGauge({
    super.key,
    required this.levels,
    this.size = const Size(20, 26),
    this.markerLevel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final current = levels;
    final low = current != null && isTankLow(current);
    final marker = markerLevel;
    return CustomPaint(
      size: size,
      painter: _TankPainter(
        fraction: current == null ? 0 : waterTankFraction(current.currentLevel),
        marker: marker == null ? null : waterTankFraction(marker),
        color: low ? theme.danger : theme.muted,
        markerColor: theme.foreground,
      ),
    );
  }
}

class TankButton extends StatelessWidget {
  final De1WaterLevels? levels;
  final VoidCallback onPressed;

  const TankButton({super.key, required this.levels, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final current = levels;
    final low = current != null && isTankLow(current);
    return Semantics(
      button: true,
      label: low ? 'Water tank, low' : 'Water tank',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox.square(
          dimension: 48,
          child: Stack(
            alignment: Alignment.center,
            children: [
              TankGauge(levels: current),
              if (low)
                Text(
                  '!',
                  key: const Key('home-tank-low'),
                  style: TextStyle(
                    color: theme.danger,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TankPainter extends CustomPainter {
  final double fraction;
  final double? marker;
  final Color color;
  final Color markerColor;

  const _TankPainter({
    required this.fraction,
    required this.marker,
    required this.color,
    required this.markerColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = (Offset.zero & size).deflate(1);
    final radius = Radius.circular(size.width / 5);
    final inner = bounds.deflate(2.5);
    double levelY(double value) =>
        inner.bottom - inner.height * value.clamp(0.0, 1.0);
    if (fraction > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            inner.left,
            levelY(fraction),
            inner.right,
            inner.bottom,
          ),
          radius / 2,
        ),
        Paint()..color = color.withValues(alpha: color.a * 0.55),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(bounds, radius),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final line = marker;
    if (line == null) return;
    canvas.drawLine(
      Offset(inner.left, levelY(line)),
      Offset(inner.right, levelY(line)),
      Paint()
        ..color = markerColor
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_TankPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.marker != marker ||
      oldDelegate.color != color ||
      oldDelegate.markerColor != markerColor;
}
