import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

enum CurveStrip { pressureFlow, flow, weight, temperature }

const double _leftGutter = 30;
const double _rightGutter = 66;
const double chartTimeAxisHeight = 18;
const double _stripGap = 8;
const double _weightStripHeight = 70;
const double _temperatureStripHeight = 56;
const double _labelHeight = 15;
const double _dashLength = 4;
const double _gapLength = 3;
const double _referenceAlpha = 0.55;

List<CurveStrip> espressoStrips({required bool hasWeight}) => [
  CurveStrip.pressureFlow,
  if (hasWeight) CurveStrip.weight,
  CurveStrip.temperature,
];

const List<CurveStrip> comparisonStrips = [
  CurveStrip.pressureFlow,
  CurveStrip.weight,
  CurveStrip.temperature,
];

CurveAxes curveAxesFor(CurveSamples samples, CurveSamples? reference) =>
    reference == null
    ? samples.axes.value
    : samples.axes.value.comparedWith(reference.axes.value);

double chartSecondsAt(double x, double width, CurveAxes axes) {
  final plot = width - _leftGutter - _rightGutter;
  return ((x - _leftGutter) / plot).clamp(0.0, 1.0) * axes.seconds;
}

double chartOffsetAt(double seconds, double width, CurveAxes axes) =>
    _leftGutter + (width - _leftGutter - _rightGutter) * seconds / axes.seconds;

bool _hasStrip(CurveSamples samples, CurveStrip strip) => switch (strip) {
  CurveStrip.pressureFlow || CurveStrip.flow => samples.hasPressureOrFlow,
  CurveStrip.weight => samples.hasWeight,
  CurveStrip.temperature => samples.hasTemperature,
};

class ShotCurvesChart extends StatefulWidget {
  final CurveSamples samples;
  final CurveSamples? reference;
  final List<CurveStrip> strips;
  final String semanticsLabel;

  const ShotCurvesChart({
    super.key,
    required this.samples,
    required this.strips,
    required this.semanticsLabel,
    this.reference,
  });

  @override
  State<ShotCurvesChart> createState() => _ShotCurvesChartState();
}

class _ShotCurvesChartState extends State<ShotCurvesChart> {
  _ChartLabels? _labels;
  _CurveScratch? _scratch;

  @override
  void dispose() {
    _labels?.dispose();
    super.dispose();
  }

  _ChartLabels _labelsFor(DialTheme theme) {
    final current = _labels;
    if (current != null && current.finish == theme.finish) return current;
    current?.dispose();
    return _labels = _ChartLabels(theme);
  }

  _CurveScratch _scratchFor(CurveSamples samples, CurveSamples? reference) {
    final capacity = math.max(samples.capacity, reference?.capacity ?? 0);
    final current = _scratch;
    if (current != null && current.capacity == capacity) return current;
    return _scratch = _CurveScratch(capacity);
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      label: widget.semanticsLabel,
      container: true,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              key: const Key('shot-curves-grid'),
              painter: ShotCurvesGridPainter(
                samples: widget.samples,
                reference: widget.reference,
                strips: widget.strips,
                theme: theme,
              ),
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              key: const Key('shot-curves-series'),
              painter: ShotCurvesSeriesPainter._(
                samples: widget.samples,
                reference: widget.reference,
                strips: widget.strips,
                theme: theme,
                labels: _labelsFor(theme),
                scratch: _scratchFor(widget.samples, widget.reference),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Rect _stripRect(Size size, List<CurveStrip> strips, int index) {
  var fixed = chartTimeAxisHeight + _stripGap * (strips.length - 1);
  var flexible = 0;
  for (final strip in strips) {
    final height = _fixedHeight(strip);
    if (height == null) {
      flexible++;
    } else {
      fixed += height;
    }
  }
  final share = flexible == 0
      ? 0.0
      : math.max(0.0, size.height - fixed) / flexible;
  var top = 0.0;
  for (var i = 0; i < index; i++) {
    top += (_fixedHeight(strips[i]) ?? share) + _stripGap;
  }
  return Rect.fromLTRB(
    _leftGutter,
    top,
    size.width - _rightGutter,
    top + (_fixedHeight(strips[index]) ?? share),
  );
}

double? _fixedHeight(CurveStrip strip) => switch (strip) {
  CurveStrip.pressureFlow || CurveStrip.flow => null,
  CurveStrip.weight => _weightStripHeight,
  CurveStrip.temperature => _temperatureStripHeight,
};

double _timeTickInterval(double span) => switch (span) {
  <= 30 => 10,
  <= 60 => 15,
  <= 120 => 30,
  _ => (span / 240).ceilToDouble() * 60,
};

Color _targetColor(DialTheme theme) => theme.muted.withValues(alpha: 0.7);

class ShotCurvesGridPainter extends CustomPainter {
  final CurveSamples samples;
  final CurveSamples? reference;
  final List<CurveStrip> strips;
  final DialTheme theme;

  ShotCurvesGridPainter({
    required this.samples,
    required this.strips,
    required this.theme,
    this.reference,
  }) : super(repaint: samples.axes);

  @override
  void paint(Canvas canvas, Size size) {
    final axes = curveAxesFor(samples, reference);
    final line = Paint()
      ..color = theme.border
      ..strokeWidth = 1;
    for (var i = 0; i < strips.length; i++) {
      final rect = _stripRect(size, strips, i);
      _paintTimeLines(canvas, rect, axes, line);
      switch (strips[i]) {
        case CurveStrip.pressureFlow:
          _paintFlowScale(canvas, rect, line, 'bar and ml/s');
        case CurveStrip.flow:
          _paintFlowScale(canvas, rect, line, 'ml/s');
        case CurveStrip.weight:
          _paintWeightScale(canvas, rect, axes, line);
        case CurveStrip.temperature:
          _paintTemperatureScale(canvas, rect, axes, line);
      }
      _paintMissing(canvas, rect, strips[i]);
    }
    _paintTimeLabels(canvas, size, axes);
  }

  void _paintMissing(Canvas canvas, Rect rect, CurveStrip strip) {
    final reference = this.reference;
    if (reference == null) return;
    final text = switch ((
      _hasStrip(samples, strip),
      _hasStrip(reference, strip),
    )) {
      (true, true) => null,
      (false, false) => 'No data',
      (false, true) => 'No data for this shot',
      (true, false) => 'No data for the other shot',
    };
    if (text == null) return;
    _paintText(
      canvas,
      text,
      (painter) => Offset(rect.center.dx - painter.width / 2, rect.top + 2),
      maxWidth: rect.width,
    );
  }

  void _paintTimeLines(Canvas canvas, Rect rect, CurveAxes axes, Paint line) {
    final step = _timeTickInterval(axes.seconds);
    for (var t = 0.0; t <= axes.seconds; t += step) {
      final x = rect.left + rect.width * t / axes.seconds;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), line);
    }
    canvas.drawLine(rect.bottomLeft, rect.bottomRight, line);
  }

  void _paintFlowScale(Canvas canvas, Rect rect, Paint line, String unit) {
    for (final value in const [0.0, 6.0, 12.0]) {
      final y = rect.bottom - rect.height * value / pressureFlowAxisMax;
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), line);
      _paintLeftLabel(canvas, rect, y, '${value.round()}');
    }
    _paintText(
      canvas,
      unit,
      (painter) => Offset(rect.left + 5, rect.top + 2),
      maxWidth: rect.width,
    );
  }

  void _paintWeightScale(Canvas canvas, Rect rect, CurveAxes axes, Paint line) {
    if (reference != null) {
      _paintLeftLabel(canvas, rect, rect.top, formatGrams(axes.weightMax));
      _paintLeftLabel(canvas, rect, rect.bottom, '0');
    }
    if (axes.weightTarget <= 0) return;
    final y = rect.bottom - rect.height * axes.weightTarget / axes.weightMax;
    _paintDashes(canvas, rect, y);
    _paintLeftLabel(canvas, rect, y, formatGrams(axes.weightTarget));
  }

  void _paintDashes(Canvas canvas, Rect rect, double y) {
    final paint = Paint()
      ..color = _targetColor(theme)
      ..strokeWidth = 1.2;
    for (var x = rect.left; x < rect.right; x += _dashLength + _gapLength) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + _dashLength, rect.right), y),
        paint,
      );
    }
  }

  void _paintTemperatureScale(
    Canvas canvas,
    Rect rect,
    CurveAxes axes,
    Paint line,
  ) {
    if (axes.temperatureMin.isNaN || axes.temperatureMax.isNaN) return;
    _paintLeftLabel(canvas, rect, rect.top, '${axes.temperatureMax.round()}');
    _paintLeftLabel(
      canvas,
      rect,
      rect.bottom,
      '${axes.temperatureMin.round()}',
    );
  }

  void _paintTimeLabels(Canvas canvas, Size size, CurveAxes axes) {
    final width = size.width - _leftGutter - _rightGutter;
    final step = _timeTickInterval(axes.seconds);
    for (var t = 0.0; t <= axes.seconds; t += step) {
      final x = _leftGutter + width * t / axes.seconds;
      final last = t + step > axes.seconds;
      _paintText(
        canvas,
        last ? '${t.round()} s' : '${t.round()}',
        (painter) =>
            Offset(x - painter.width / 2, size.height - painter.height),
      );
    }
  }

  void _paintLeftLabel(Canvas canvas, Rect rect, double y, String text) {
    _paintText(
      canvas,
      text,
      (painter) => Offset(
        rect.left - painter.width - 5,
        (y - painter.height / 2).clamp(
          rect.top,
          math.max(rect.top, rect.bottom - painter.height),
        ),
      ),
    );
  }

  void _paintText(
    Canvas canvas,
    String text,
    Offset Function(TextPainter painter) place, {
    double maxWidth = double.infinity,
  }) {
    final painter = _textPainter(text, theme)..layout(maxWidth: maxWidth);
    painter.paint(canvas, place(painter));
    painter.dispose();
  }

  @override
  bool shouldRepaint(ShotCurvesGridPainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish ||
      !identical(oldDelegate.samples, samples) ||
      !identical(oldDelegate.reference, reference) ||
      !_sameStrips(oldDelegate.strips, strips);
}

class ShotCurvesSeriesPainter extends CustomPainter {
  final CurveSamples samples;
  final CurveSamples? reference;
  final List<CurveStrip> strips;
  final DialTheme theme;
  final _ChartLabels _labels;
  final _CurveScratch _scratch;
  final Paint _line = Paint()
    ..isAntiAlias = true
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 2.4;
  final Paint _target = Paint()
    ..isAntiAlias = true
    ..strokeWidth = 1.2;
  final Paint _reference = Paint()
    ..isAntiAlias = true
    ..strokeWidth = 2;
  final Paint _mark = Paint()..isAntiAlias = true;
  double _span = 1;

  ShotCurvesSeriesPainter._({
    required this.samples,
    required this.reference,
    required this.strips,
    required this.theme,
    required this._labels,
    required this._scratch,
  }) : super(repaint: samples);

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty && reference == null) return;
    _span = _axes.seconds;
    _target.color = _targetColor(theme);
    for (var i = 0; i < strips.length; i++) {
      final rect = _stripRect(size, strips, i);
      if (rect.height <= 0 || rect.width <= 0) continue;
      canvas.save();
      canvas.clipRect(rect.inflate(1.5));
      _paintStrip(canvas, rect, strips[i]);
      canvas.restore();
      _paintLabels(canvas, rect, strips[i]);
    }
  }

  CurveAxes get _axes => curveAxesFor(samples, reference);

  void _paintStrip(Canvas canvas, Rect rect, CurveStrip strip) {
    final axes = _axes;
    final reference = this.reference;
    if (reference == null) {
      _paintTargets(canvas, rect, strip, axes);
    } else {
      _paintSeries(canvas, rect, strip, axes, reference, dashed: true);
    }
    _paintSeries(canvas, rect, strip, axes, samples);
  }

  void _paintTargets(
    Canvas canvas,
    Rect rect,
    CurveStrip strip,
    CurveAxes axes,
  ) {
    switch (strip) {
      case CurveStrip.pressureFlow:
        for (final target in [samples.targetPressure, samples.targetFlow]) {
          _dashed(
            canvas,
            rect,
            samples,
            target,
            0,
            pressureFlowAxisMax,
            _target,
          );
        }
      case CurveStrip.temperature:
        _dashed(
          canvas,
          rect,
          samples,
          samples.targetTemperature,
          axes.temperatureMin,
          axes.temperatureMax,
          _target,
        );
      case CurveStrip.flow || CurveStrip.weight:
    }
  }

  void _paintSeries(
    Canvas canvas,
    Rect rect,
    CurveStrip strip,
    CurveAxes axes,
    CurveSamples source, {
    bool dashed = false,
  }) {
    if (reference != null && !_hasStrip(source, strip)) return;
    void draw(Float32List values, double min, double max, Color color) {
      if (dashed) {
        _reference.color = color.withValues(alpha: _referenceAlpha);
        _dashed(canvas, rect, source, values, min, max, _reference);
      } else {
        _solid(canvas, rect, values, min, max, color);
      }
    }

    switch (strip) {
      case CurveStrip.pressureFlow:
        draw(source.flow, 0, pressureFlowAxisMax, theme.seriesFlow);
        draw(source.pressure, 0, pressureFlowAxisMax, theme.seriesPressure);
      case CurveStrip.flow:
        draw(source.flow, 0, pressureFlowAxisMax, theme.seriesFlow);
      case CurveStrip.weight:
        draw(source.weight, 0, axes.weightMax, theme.seriesWeight);
      case CurveStrip.temperature:
        draw(
          source.temperature,
          axes.temperatureMin,
          axes.temperatureMax,
          theme.seriesTemperature,
        );
    }
  }

  double _x(Rect rect, CurveSamples source, int index) =>
      rect.left + rect.width * source.seconds[index] / _span;

  double _y(Rect rect, double value, double min, double max) =>
      rect.bottom - rect.height * ((value - min) / (max - min)).clamp(0.0, 1.0);

  void _solid(
    Canvas canvas,
    Rect rect,
    Float32List values,
    double min,
    double max,
    Color color,
  ) {
    _line.color = color;
    final points = _scratch.points;
    var used = 0;
    for (var i = 0; i < samples.length; i++) {
      if (values[i].isNaN) {
        _drawRun(canvas, points, used);
        used = 0;
        continue;
      }
      points[used++] = _x(rect, samples, i);
      points[used++] = _y(rect, values[i], min, max);
    }
    _drawRun(canvas, points, used);
  }

  void _drawRun(Canvas canvas, Float32List points, int used) {
    if (used == 0) return;
    canvas.drawRawPoints(
      used == 2 ? ui.PointMode.points : ui.PointMode.polygon,
      Float32List.sublistView(points, 0, used),
      _line,
    );
  }

  void _dashed(
    Canvas canvas,
    Rect rect,
    CurveSamples source,
    Float32List values,
    double min,
    double max,
    Paint paint,
  ) {
    final dashes = _scratch.dashes;
    var used = 0;
    var travelled = 0.0;
    for (var i = 1; i < source.length; i++) {
      if (values[i - 1].isNaN || values[i].isNaN) {
        travelled = 0;
        continue;
      }
      final x0 = _x(rect, source, i - 1);
      final y0 = _y(rect, values[i - 1], min, max);
      final dx = _x(rect, source, i) - x0;
      final dy = _y(rect, values[i], min, max) - y0;
      final length = math.sqrt(dx * dx + dy * dy);
      var at = 0.0;
      while (at < length && used + 4 <= dashes.length) {
        final phase = travelled % (_dashLength + _gapLength);
        final drawing = phase < _dashLength;
        final remaining =
            (drawing ? _dashLength : _dashLength + _gapLength) - phase;
        final step = math.max(0.01, math.min(remaining, length - at));
        if (drawing) {
          dashes[used++] = x0 + dx * at / length;
          dashes[used++] = y0 + dy * at / length;
          final end = math.min(1.0, (at + step) / length);
          dashes[used++] = x0 + dx * end;
          dashes[used++] = y0 + dy * end;
        }
        at += step;
        travelled += step;
      }
    }
    if (used == 0) return;
    canvas.drawRawPoints(
      ui.PointMode.lines,
      Float32List.sublistView(dashes, 0, used),
      paint,
    );
  }

  void _paintLabels(Canvas canvas, Rect rect, CurveStrip strip) {
    if (reference != null && !_hasStrip(samples, strip)) return;
    final axes = _axes;
    switch (strip) {
      case CurveStrip.pressureFlow:
        _paintFlowLabels(canvas, rect);
      case CurveStrip.flow:
        _label(
          canvas,
          rect,
          _labels.flow,
          theme.seriesFlow,
          _labelTop(rect, samples.flow, 0, pressureFlowAxisMax),
        );
      case CurveStrip.weight:
        _label(
          canvas,
          rect,
          _labels.weight,
          theme.seriesWeight,
          _labelTop(rect, samples.weight, 0, axes.weightMax),
        );
      case CurveStrip.temperature:
        _label(
          canvas,
          rect,
          _labels.temperature,
          theme.seriesTemperature,
          _labelTop(
            rect,
            samples.temperature,
            axes.temperatureMin,
            axes.temperatureMax,
          ),
        );
    }
  }

  void _paintFlowLabels(Canvas canvas, Rect rect) {
    var pressure = _labelTop(rect, samples.pressure, 0, pressureFlowAxisMax);
    var flow = _labelTop(rect, samples.flow, 0, pressureFlowAxisMax);
    if (pressure.isNaN || flow.isNaN) return;
    final overlap = _labelHeight - (pressure - flow).abs();
    if (overlap > 0) {
      final pressureAbove = pressure <= flow;
      final double upper = (math.min(pressure, flow) - overlap / 2).clamp(
        rect.top,
        math.max(rect.top, rect.bottom - _labelHeight * 2),
      );
      pressure = pressureAbove ? upper : upper + _labelHeight;
      flow = pressureAbove ? upper + _labelHeight : upper;
    }
    _label(canvas, rect, _labels.pressure, theme.seriesPressure, pressure);
    _label(canvas, rect, _labels.flow, theme.seriesFlow, flow);
  }

  double _labelTop(Rect rect, Float32List values, double min, double max) {
    for (var i = samples.length - 1; i >= 0; i--) {
      if (values[i].isNaN) continue;
      return (_y(rect, values[i], min, max) - _labelHeight / 2).clamp(
        rect.top,
        math.max(rect.top, rect.bottom - _labelHeight),
      );
    }
    return double.nan;
  }

  void _label(
    Canvas canvas,
    Rect rect,
    TextPainter text,
    Color color,
    double top,
  ) {
    if (top.isNaN) return;
    final left = reference == null
        ? math.min(_x(rect, samples, samples.length - 1) + 6, rect.right + 6)
        : rect.right + 6;
    _mark.color = color;
    canvas.drawCircle(Offset(left + 3, top + _labelHeight / 2), 3, _mark);
    text.paint(
      canvas,
      Offset(left + 10, top + (_labelHeight - text.height) / 2),
    );
  }

  @override
  bool shouldRepaint(ShotCurvesSeriesPainter oldDelegate) =>
      oldDelegate.theme.finish != theme.finish ||
      !identical(oldDelegate.samples, samples) ||
      !identical(oldDelegate.reference, reference) ||
      !_sameStrips(oldDelegate.strips, strips);
}

class _CurveScratch {
  final int capacity;
  final Float32List points;
  final Float32List dashes;

  _CurveScratch(this.capacity)
    : points = Float32List(capacity * 2),
      dashes = Float32List(capacity * 4 + 4096);
}

class _ChartLabels {
  final DialFinish finish;
  final TextPainter pressure;
  final TextPainter flow;
  final TextPainter weight;
  final TextPainter temperature;

  _ChartLabels(DialTheme theme)
    : finish = theme.finish,
      pressure = _textPainter('pressure', theme)..layout(),
      flow = _textPainter('flow', theme)..layout(),
      weight = _textPainter('weight', theme)..layout(),
      temperature = _textPainter('temp', theme)..layout();

  void dispose() {
    pressure.dispose();
    flow.dispose();
    weight.dispose();
    temperature.dispose();
  }
}

TextPainter _textPainter(String text, DialTheme theme) => TextPainter(
  text: TextSpan(
    text: text,
    style: TextStyle(
      color: theme.muted,
      fontFamily: dialFontFamily,
      fontSize: 12,
      height: 1.2,
      fontFeatures: tabularFigures,
    ),
  ),
  maxLines: 1,
  textDirection: TextDirection.ltr,
);

bool _sameStrips(List<CurveStrip> a, List<CurveStrip> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
