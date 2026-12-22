import 'package:flutter/material.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';

const Duration holdToConfirmDuration = Duration(milliseconds: 1500);

class HoldToConfirmButton extends StatefulWidget {
  final String label;
  final VoidCallback? onConfirmed;

  const HoldToConfirmButton({
    super.key,
    required this.label,
    required this.onConfirmed,
  });

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton>
    with SingleTickerProviderStateMixin {
  static const double _height = 56;

  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: holdToConfirmDuration,
  )..addStatusListener(_onStatus);

  bool get _enabled => widget.onConfirmed != null;

  @override
  void didUpdateWidget(HoldToConfirmButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled) _hold.reset();
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _hold.reset();
    widget.onConfirmed?.call();
  }

  void _release() => _hold.reset();

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final radius = BorderRadius.circular(_height / 2);
    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.label,
      onLongPress: widget.onConfirmed,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _enabled ? (_) => _hold.forward(from: 0) : null,
        onTapUp: _enabled ? (_) => _release() : null,
        onTapCancel: _enabled ? _release : null,
        child: Container(
          width: 300,
          height: _height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: theme.soft,
            border: Border.all(
              color: _enabled ? theme.danger : theme.border,
              width: _enabled ? 2 : 1,
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedBuilder(
                animation: _hold,
                builder: (context, _) => FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: _hold.value,
                  child: ColoredBox(
                    color: theme.danger.withValues(alpha: 0.35),
                  ),
                ),
              ),
              Center(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    color: _enabled ? theme.foreground : theme.muted,
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
