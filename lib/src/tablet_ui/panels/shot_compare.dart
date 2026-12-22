import 'package:flutter/material.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/charts/shot_curves_chart.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart'
    show formatRating;

const double _tableHeight = 104;
const double _rowLabelWidth = 96;

@immutable
class ShotFigures {
  final double? seconds;
  final double? dose;
  final double? yieldGrams;
  final String? grind;
  final double? rating;

  const ShotFigures({
    this.seconds,
    this.dose,
    this.yieldGrams,
    this.grind,
    this.rating,
  });

  factory ShotFigures.of(domain.ShotRecord shot) {
    final annotations = shot.annotations;
    final context = shot.workflow.context;
    final duration = extractionDuration(shot.measurements);
    final grind = context?.grinderSetting?.trim() ?? '';
    return ShotFigures(
      seconds: duration == null ? null : duration.inMilliseconds / 1000,
      dose: annotations?.actualDoseWeight ?? context?.targetDoseWeight,
      yieldGrams:
          annotations?.actualYield ??
          ShotAnnotations.finalScaleWeight(shot.measurements),
      grind: grind.isEmpty ? null : grind,
      rating: annotations?.enjoyment,
    );
  }

  double? get ratio {
    final dose = this.dose;
    final grams = yieldGrams;
    return dose == null || dose <= 0 || grams == null ? null : grams / dose;
  }
}

String _orDash(double? value, String Function(double value) format) =>
    value == null ? '-' : format(value);

String formatSeconds(double? seconds) =>
    _orDash(seconds, (value) => '${value.toStringAsFixed(1)} s');

String formatWeight(double? grams) =>
    _orDash(grams, (value) => '${formatGrams(value)} g');

String formatRatio(double? ratio) =>
    _orDash(ratio, (value) => '1 : ${value.toStringAsFixed(1)}');

String formatDifference(double? value, double? reference, [String unit = '']) {
  if (value == null || reference == null) return '-';
  final tenths = (value * 10).round() - (reference * 10).round();
  if (tenths == 0) return 'same';
  return '${tenths > 0 ? '+' : '-'}${formatGrams(tenths.abs() / 10)}$unit';
}

String _grindDifference(String? grind, String? reference) {
  if (grind == null || reference == null) return '-';
  if (grind == reference) return 'same';
  final value = double.tryParse(grind);
  final other = double.tryParse(reference);
  if (value == null || other == null) return 'changed';
  final difference = value - other;
  if (difference == 0) return 'same';
  final digits = difference
      .abs()
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'\.?0+$'), '');
  return '${difference > 0 ? '+' : '-'}$digits';
}

class ShotCompareView extends StatefulWidget {
  final domain.ShotRecord shot;
  final domain.ShotRecord reference;
  final DateTime now;
  final VoidCallback onBack;
  final VoidCallback onChange;

  const ShotCompareView({
    super.key,
    required this.shot,
    required this.reference,
    required this.now,
    required this.onBack,
    required this.onChange,
  });

  @override
  State<ShotCompareView> createState() => _ShotCompareViewState();
}

class _ShotCompareViewState extends State<ShotCompareView> {
  final ValueNotifier<double?> _moment = ValueNotifier(null);
  late CurveSamples _shot = _samplesOf(widget.shot);
  late CurveSamples _reference = _samplesOf(widget.reference);

  static CurveSamples _samplesOf(domain.ShotRecord shot) =>
      CurveSamples.fromMeasurements(shot.measurements);

  @override
  void didUpdateWidget(ShotCompareView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.shot, widget.shot)) {
      _shot.dispose();
      _shot = _samplesOf(widget.shot);
    }
    if (!identical(oldWidget.reference, widget.reference)) {
      _reference.dispose();
      _reference = _samplesOf(widget.reference);
    }
  }

  @override
  void dispose() {
    _shot.dispose();
    _reference.dispose();
    _moment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DialPanelScaffold(
      key: const Key('shot-compare'),
      title: 'Compare shots',
      onBack: widget.onBack,
      trailing: DialPillButton(
        key: const Key('shot-compare-change'),
        label: 'Change',
        onPressed: widget.onChange,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _buildLegend(widget.shot, dashed: false)),
              const SizedBox(width: 24),
              Expanded(child: _buildLegend(widget.reference, dashed: true)),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(child: _buildChart()),
          const SizedBox(height: 12),
          SizedBox(
            height: _tableHeight,
            child: ValueListenableBuilder<double?>(
              valueListenable: _moment,
              builder: (context, moment, _) =>
                  moment == null ? _buildTotals() : _buildMomentTable(moment),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLegend(domain.ShotRecord shot, {required bool dashed}) {
    final theme = DialThemeScope.of(context);
    return Row(
      key: Key(dashed ? 'shot-compare-reference' : 'shot-compare-shot'),
      children: [
        CustomPaint(
          size: const Size(34, 12),
          painter: _LegendLinePainter(color: theme.foreground, dashed: dashed),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                shot.workflow.profile.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.foreground,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '${dashed ? 'Other shot' : 'This shot'}  ·  '
                '${formatRelativeDay(shot.timestamp, widget.now, use24Hour: use24HourClock(context))}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.muted, fontSize: 14),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildChart() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final axes = curveAxesFor(_shot, _reference);
        void scrub(Offset position) =>
            _moment.value = chartSecondsAt(position.dx, width, axes);
        return GestureDetector(
          key: const Key('shot-compare-scrub'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (details) => scrub(details.localPosition),
          onHorizontalDragUpdate: (details) => scrub(details.localPosition),
          onHorizontalDragEnd: (_) => _moment.value = null,
          onHorizontalDragCancel: () => _moment.value = null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ShotCurvesChart(
                key: const Key('shot-compare-chart'),
                samples: _shot,
                reference: _reference,
                strips: comparisonStrips,
                semanticsLabel:
                    'Two shots of ${widget.shot.workflow.profile.title} and '
                    '${widget.reference.workflow.profile.title}, lined up at '
                    'first flow',
              ),
              RepaintBoundary(
                child: CustomPaint(
                  painter: _MomentPainter(
                    moment: _moment,
                    axes: axes,
                    color: DialThemeScope.of(context).foreground,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTotals() {
    final shot = ShotFigures.of(widget.shot);
    final other = ShotFigures.of(widget.reference);
    List<String> figures(ShotFigures figures) => [
      formatSeconds(figures.seconds),
      formatWeight(figures.dose),
      formatWeight(figures.yieldGrams),
      formatRatio(figures.ratio),
      figures.grind ?? '-',
      _orDash(figures.rating, formatRating),
    ];
    return _FigureTable(
      key: const Key('shot-compare-table'),
      headings: const ['Time', 'Dose', 'Yield', 'Ratio', 'Grind', 'Rating'],
      shot: figures(shot),
      reference: figures(other),
      difference: [
        formatDifference(shot.seconds, other.seconds, ' s'),
        formatDifference(shot.dose, other.dose, ' g'),
        formatDifference(shot.yieldGrams, other.yieldGrams, ' g'),
        formatDifference(shot.ratio, other.ratio),
        _grindDifference(shot.grind, other.grind),
        formatDifference(shot.rating, other.rating),
      ],
    );
  }

  Widget _buildMomentTable(double moment) {
    final shot = _valuesAt(_shot, moment);
    final other = _valuesAt(_reference, moment);
    List<String> values(List<double?> values) => [
      for (final value in values)
        _orDash(value, (value) => value.toStringAsFixed(1)),
    ];
    return _FigureTable(
      key: const Key('shot-compare-moment'),
      corner: 'At ${moment.toStringAsFixed(1)} s',
      headings: const ['Pressure, bar', 'Flow, ml/s', 'Weight, g', 'Temp, °C'],
      shot: values(shot),
      reference: values(other),
      difference: [
        for (var i = 0; i < shot.length; i++)
          formatDifference(shot[i], other[i]),
      ],
    );
  }

  static List<double?> _valuesAt(CurveSamples samples, double moment) {
    final index = samples.indexAt(moment);
    if (index == null) return const [null, null, null, null];
    final weight = samples.weight[index];
    return [
      samples.hasPressureOrFlow ? samples.pressure[index] : null,
      samples.hasPressureOrFlow ? samples.flow[index] : null,
      weight.isNaN ? null : weight,
      samples.hasTemperature ? samples.temperature[index] : null,
    ];
  }
}

class _FigureTable extends StatelessWidget {
  final String corner;
  final List<String> headings;
  final List<String> shot;
  final List<String> reference;
  final List<String> difference;

  const _FigureTable({
    super.key,
    this.corner = '',
    required this.headings,
    required this.shot,
    required this.reference,
    required this.difference,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    Widget row(
      String label,
      List<String> cells,
      Color color, {
      FontWeight weight = FontWeight.w600,
      double size = 17,
    }) => Expanded(
      child: Row(
        children: [
          SizedBox(
            width: _rowLabelWidth,
            child: _cell(label, theme.muted, FontWeight.w400, 14),
          ),
          for (final cell in cells)
            Expanded(child: _cell(cell, color, weight, size)),
        ],
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.border)),
      ),
      child: Column(
        children: [
          row(corner, headings, theme.muted, weight: FontWeight.w400, size: 14),
          row('This shot', shot, theme.foreground),
          row('Other shot', reference, theme.muted),
          row('Difference', difference, theme.foreground),
        ],
      ),
    );
  }

  Widget _cell(String text, Color color, FontWeight weight, double size) =>
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: weight,
            fontFeatures: tabularFigures,
          ),
        ),
      );
}

class _LegendLinePainter extends CustomPainter {
  final Color color;
  final bool dashed;

  const _LegendLinePainter({required this.color, required this.dashed});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.4;
    final y = size.height / 2;
    if (!dashed) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      return;
    }
    for (var x = 0.0; x < size.width; x += 10) {
      canvas.drawLine(Offset(x, y), Offset(x + 6, y), paint);
    }
  }

  @override
  bool shouldRepaint(_LegendLinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.dashed != dashed;
}

class _MomentPainter extends CustomPainter {
  final ValueNotifier<double?> moment;
  final CurveAxes axes;
  final Color color;

  _MomentPainter({
    required this.moment,
    required this.axes,
    required this.color,
  }) : super(repaint: moment);

  @override
  void paint(Canvas canvas, Size size) {
    final seconds = moment.value;
    if (seconds == null) return;
    final x = chartOffsetAt(seconds, size.width, axes);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height - chartTimeAxisHeight),
      Paint()
        ..color = color
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_MomentPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.axes != axes;
}
