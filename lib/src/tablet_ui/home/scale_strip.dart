import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

const double tareToleranceGrams = 0.5;
const Duration tareTimeout = Duration(seconds: 2);
const Duration _tareConfirmation = Duration(seconds: 2);

class ScaleStrip extends StatefulWidget {
  final ValueListenable<double?> weight;
  final Future<void> Function() onTare;
  final VoidCallback onTareFailed;
  final VoidCallback onWeightTap;

  const ScaleStrip({
    super.key,
    required this.weight,
    required this.onTare,
    required this.onTareFailed,
    required this.onWeightTap,
  });

  @override
  State<ScaleStrip> createState() => _ScaleStripState();
}

enum _TarePhase { ready, waiting, confirmed }

class _ScaleStripState extends State<ScaleStrip> {
  _TarePhase _phase = _TarePhase.ready;
  bool _commandAccepted = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.weight.addListener(_checkZero);
  }

  @override
  void didUpdateWidget(ScaleStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.weight, widget.weight)) return;
    oldWidget.weight.removeListener(_checkZero);
    widget.weight.addListener(_checkZero);
  }

  @override
  void dispose() {
    widget.weight.removeListener(_checkZero);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _tare() async {
    if (_phase == _TarePhase.waiting) return;
    _commandAccepted = false;
    setState(() => _phase = _TarePhase.waiting);
    _timer?.cancel();
    _timer = Timer(tareTimeout, _fail);
    try {
      await widget.onTare();
    } catch (_) {
      if (mounted) _fail();
      return;
    }
    if (!mounted) return;
    _commandAccepted = true;
    _checkZero();
  }

  void _checkZero() {
    final weight = widget.weight.value;
    if (_phase != _TarePhase.waiting || !_commandAccepted || weight == null) {
      return;
    }
    if (weight.abs() > tareToleranceGrams) return;
    _timer?.cancel();
    setState(() => _phase = _TarePhase.confirmed);
    _timer = Timer(_tareConfirmation, () {
      setState(() => _phase = _TarePhase.ready);
    });
  }

  void _fail() {
    if (_phase != _TarePhase.waiting) return;
    _timer?.cancel();
    setState(() => _phase = _TarePhase.ready);
    widget.onTareFailed();
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final confirmed = _phase == _TarePhase.confirmed;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: const Key('home-scale-weight'),
          borderRadius: BorderRadius.circular(22),
          onTap: widget.onWeightTap,
          child: SizedBox(
            width: 112,
            height: 50,
            child: Center(
              child: RepaintBoundary(
                child: ValueListenableBuilder<double?>(
                  valueListenable: widget.weight,
                  builder: (context, weight, _) => Text(
                    weight == null ? '- g' : '${formatScaleWeight(weight)} g',
                    key: const Key('home-scale-weight-value'),
                    maxLines: 1,
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.4,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: 82,
          child: Material(
            color: theme.buttonFill,
            shape: StadiumBorder(side: BorderSide(color: theme.buttonLine)),
            child: InkWell(
              key: const Key('home-tare'),
              customBorder: const StadiumBorder(),
              onTap: _tare,
              child: SizedBox(
                height: 48,
                child: Center(
                  child: confirmed
                      ? Icon(
                          LucideIcons.check,
                          key: const Key('home-tare-done'),
                          size: 22,
                          color: theme.active,
                        )
                      : Text(
                          'Tare',
                          style: TextStyle(
                            color: _phase == _TarePhase.waiting
                                ? theme.muted
                                : theme.foreground,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
  }
}

String formatScaleWeight(double grams) {
  final text = grams.toStringAsFixed(1);
  return text == '-0.0' ? '0.0' : text;
}
