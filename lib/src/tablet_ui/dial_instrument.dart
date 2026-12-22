import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_painter.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/live/live_telemetry.dart';

enum DialInstrumentMode { idle, live }

class DialInstrument extends StatefulWidget {
  final DialInstrumentMode mode;
  final double targetYield;
  final double dose;
  final ValueChanged<double>? onTargetChanged;
  final Widget? center;
  final ValueListenable<double>? progress;
  final ValueListenable<LiveReadout>? readout;
  final String stageLabel;
  final bool largeValue;
  final VoidCallback? onStop;

  const DialInstrument.idle({
    super.key,
    required this.targetYield,
    required this.dose,
    required this.onTargetChanged,
    required this.center,
  }) : mode = DialInstrumentMode.idle,
       progress = null,
       readout = null,
       stageLabel = '',
       largeValue = true,
       onStop = null;

  const DialInstrument.live({
    super.key,
    required ValueListenable<double> this.progress,
    required ValueListenable<LiveReadout> this.readout,
    required this.stageLabel,
    required this.onStop,
    this.largeValue = true,
  }) : mode = DialInstrumentMode.live,
       targetYield = 0,
       dose = 0,
       onTargetChanged = null,
       center = null;

  @override
  State<DialInstrument> createState() => _DialInstrumentState();
}

class _DialInstrumentState extends State<DialInstrument> {
  final ValueNotifier<double> _fraction = ValueNotifier(0);
  DialArcPainter? _arcPainter;
  DialFacePainter? _facePainter;
  DialFinish? _paintersFinish;
  DialInstrumentMode? _paintersMode;
  ValueListenable<double>? _paintersProgress;
  bool _dragging = false;

  bool get _isIdle => widget.mode == DialInstrumentMode.idle;

  DialScale get _scale => _isIdle ? DialScale.yield : DialScale.percent;

  double get _targetFraction =>
      _isIdle ? DialScale.yield.fractionOf(widget.targetYield) : 0;

  @override
  void initState() {
    super.initState();
    _fraction.value = _targetFraction;
  }

  @override
  void didUpdateWidget(DialInstrument oldWidget) {
    super.didUpdateWidget(oldWidget);
    _fraction.value = _targetFraction;
  }

  @override
  void dispose() {
    _fraction.dispose();
    super.dispose();
  }

  void _ensurePainters(DialTheme theme) {
    final progress = widget.progress ?? _fraction;
    if (_paintersFinish == theme.finish &&
        _paintersMode == widget.mode &&
        identical(_paintersProgress, progress)) {
      return;
    }
    _paintersProgress = progress;
    _paintersFinish = theme.finish;
    _paintersMode = widget.mode;
    _facePainter = DialFacePainter(
      theme: theme,
      scale: _scale,
      compactLabels: !_isIdle,
    );
    _arcPainter = DialArcPainter(
      theme: theme,
      progress: progress,
      showThumb: _isIdle,
    );
  }

  ({double radius, double angle}) _polar(Offset local) {
    final dx = local.dx - dialCenter;
    final dy = local.dy - dialCenter;
    return (
      radius: math.sqrt(dx * dx + dy * dy),
      angle: math.atan2(dx, -dy) * 180 / math.pi,
    );
  }

  void _emitAngle(double angle) {
    final fraction = (angle - dialStartAngle) / dialSweepAngle;
    final grams = DialScale.yield
        .valueAt(fraction.clamp(0.0, 1.0))
        .roundToDouble();
    if (grams != widget.targetYield) widget.onTargetChanged?.call(grams);
  }

  void _onPanStart(DragStartDetails details) {
    final polar = _polar(details.localPosition);
    _dragging = polar.radius >= 155 && polar.angle.abs() <= 142;
    if (_dragging) {
      _emitAngle(polar.angle.clamp(dialStartAngle, -dialStartAngle));
    }
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final polar = _polar(details.localPosition);
    if (polar.radius < 55) return;
    var angle = polar.angle;
    if (angle.abs() > 140) {
      angle =
          widget.targetYield > (DialScale.yield.min + DialScale.yield.max) / 2
          ? -dialStartAngle
          : dialStartAngle;
    }
    _emitAngle(angle.clamp(dialStartAngle, -dialStartAngle));
  }

  void _onTapUp(TapUpDetails details) {
    final polar = _polar(details.localPosition);
    if (polar.radius < 155 || polar.angle.abs() > 142) return;
    _emitAngle(polar.angle.clamp(dialStartAngle, -dialStartAngle));
  }

  void _nudge(double delta) {
    final next = (widget.targetYield + delta).clamp(
      DialScale.yield.min,
      DialScale.yield.max,
    );
    if (next != widget.targetYield) widget.onTargetChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    _ensurePainters(theme);
    return SizedBox(
      width: dialDesignSize,
      height: dialDesignSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(painter: _facePainter, isComplex: true),
            ),
          ),
          Positioned.fill(
            child: RepaintBoundary(child: CustomPaint(painter: _arcPainter)),
          ),
          if (_isIdle) _buildRing(),
          _buildReadout(theme),
          if (_isIdle) ..._buildNudges(theme),
          _buildMainButton(theme),
        ],
      ),
    );
  }

  Widget _buildRing() {
    return Positioned.fill(
      child: Semantics(
        slider: true,
        label: 'Target yield in grams',
        value: '${widget.targetYield.round()}',
        child: GestureDetector(
          key: const Key('dial-ring'),
          behavior: HitTestBehavior.translucent,
          onPanStart: _onPanStart,
          onPanUpdate: _onPanUpdate,
          onPanEnd: (_) => _dragging = false,
          onTapUp: _onTapUp,
        ),
      ),
    );
  }

  Widget _buildReadout(DialTheme theme) {
    final topic = _isIdle ? 'Target yield' : widget.stageLabel;
    return Positioned(
      top: 124,
      left: 60,
      right: 60,
      child: IgnorePointer(
        child: Column(
          children: [
            Text(
              topic,
              key: const Key('dial-topic'),
              style: TextStyle(
                color: theme.mark,
                fontSize: 19,
                fontWeight: FontWeight.w500,
                letterSpacing: -0.25,
              ),
            ),
            if (_isIdle) ...[
              _buildTargetDigits(theme),
              const SizedBox(height: 4),
              _buildSubtitle(
                theme,
                '${formatGrams(widget.dose)} g in  ·  1 : ${_ratio()}',
              ),
            ] else
              _buildLiveReadout(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtitle(DialTheme theme, String text) => Text(
    text,
    key: const Key('dial-subtitle'),
    style: TextStyle(
      color: theme.muted,
      fontSize: _isIdle ? 18 : 24,
      fontWeight: _isIdle ? FontWeight.w400 : FontWeight.w500,
      letterSpacing: -0.2,
      fontFeatures: tabularFigures,
    ),
  );

  Widget _buildLiveReadout(DialTheme theme) => RepaintBoundary(
    child: ValueListenableBuilder<LiveReadout>(
      valueListenable: widget.readout!,
      builder: (context, readout, _) => Column(
        children: [
          _buildLiveValue(theme, readout.value),
          const SizedBox(height: 4),
          _buildSubtitle(theme, readout.elapsed),
        ],
      ),
    ),
  );

  String _ratio() {
    if (widget.dose <= 0) return '-';
    final ratio = widget.targetYield / widget.dose;
    final text = ratio.toStringAsFixed(2);
    return text.endsWith('0') ? ratio.toStringAsFixed(1) : text;
  }

  Widget _buildTargetDigits(DialTheme theme) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            '${widget.targetYield.round()}',
            key: const Key('dial-target-yield'),
            style: TextStyle(
              color: theme.foreground,
              fontSize: 111,
              height: 1.1,
              fontWeight: FontWeight.w400,
              letterSpacing: -6,
              fontFeatures: tabularFigures,
            ),
          ),
          const SizedBox(width: 11),
          Text(
            'g',
            style: TextStyle(
              color: theme.mark,
              fontSize: 33,
              letterSpacing: -1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveValue(DialTheme theme, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          key: const Key('dial-live-value'),
          maxLines: 1,
          style: TextStyle(
            color: theme.foreground,
            fontSize: widget.largeValue ? 79 : 58,
            height: 1.15,
            fontWeight: FontWeight.w400,
            letterSpacing: widget.largeValue ? -3 : -2,
            fontFeatures: tabularFigures,
          ),
        ),
      ),
    );
  }

  List<Widget> _buildNudges(DialTheme theme) {
    Widget nudge(Key key, IconData icon, String label, double delta) {
      final enabled = delta < 0
          ? widget.targetYield > DialScale.yield.min
          : widget.targetYield < DialScale.yield.max;
      return DialRoundButton(
        key: key,
        icon: icon,
        tooltip: label,
        size: 52,
        iconSize: 23,
        onPressed: enabled ? () => _nudge(delta) : null,
      );
    }

    return [
      Positioned(
        top: 213,
        left: 91,
        child: nudge(
          const Key('dial-yield-minus'),
          LucideIcons.minus,
          'Decrease yield',
          -1,
        ),
      ),
      Positioned(
        top: 213,
        right: 91,
        child: nudge(
          const Key('dial-yield-plus'),
          LucideIcons.plus,
          'Increase yield',
          1,
        ),
      ),
    ];
  }

  Widget _buildMainButton(DialTheme theme) {
    final idle = _isIdle;
    return Positioned(
      left: idle ? 154 : 160,
      width: idle ? 198 : 186,
      bottom: 52,
      height: 66,
      child: idle
          ? widget.center ?? const SizedBox.shrink()
          : DialPillButton(
              key: const Key('dial-stop'),
              label: 'Stop',
              icon: LucideIcons.square,
              height: 66,
              fontSize: 22,
              gradient: theme.stopGradient,
              ink: Colors.white,
              onPressed: widget.onStop,
            ),
    );
  }
}
