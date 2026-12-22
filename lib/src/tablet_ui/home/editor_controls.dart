import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

const Duration stepperRepeatInterval = Duration(milliseconds: 125);

class QuickEditorFrame extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  final String? hint;
  final VoidCallback onClose;

  const QuickEditorFrame({
    super.key,
    required this.title,
    required this.children,
    required this.onClose,
    this.trailing,
    this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 52,
            child: Row(
              children: [
                DialRoundButton(
                  key: const Key('editor-back'),
                  icon: LucideIcons.chevronLeft,
                  tooltip: 'Back',
                  size: 48,
                  onPressed: onClose,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    title,
                    key: const Key('editor-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.8,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, thickness: 1, color: theme.border),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                hint!,
                key: const Key('editor-hint'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.muted, fontSize: 16),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: DialPillButton(
              key: const Key('editor-done'),
              label: 'Done',
              onPressed: onClose,
            ),
          ),
        ],
      ),
    );
  }
}

class EditorRow extends StatelessWidget {
  final String label;
  final Widget trailing;
  final double height;

  const EditorRow({
    super.key,
    required this.label,
    required this.trailing,
    this.height = 68,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Container(
      height: height,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 18,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}

class EditorStepper extends StatelessWidget {
  final String id;
  final String label;
  final double value;
  final double min;
  final double max;
  final double step;
  final String Function(double value) format;
  final ValueChanged<double> onChanged;

  const EditorStepper({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.format,
    required this.onChanged,
  });

  void _move(double delta) {
    final next = (((value + delta) * 10).round() / 10).clamp(min, max);
    if (next != value) onChanged(next);
  }

  @override
  Widget build(BuildContext context) => EditorStepRow(
    id: id,
    label: label,
    value: format(value),
    onDecrease: value > min ? () => _move(-step) : null,
    onIncrease: value < max ? () => _move(step) : null,
  );
}

class EditorStepRow extends StatelessWidget {
  final String id;
  final String label;
  final String value;
  final double height;
  final VoidCallback? onDecrease;
  final VoidCallback? onIncrease;
  final VoidCallback? onTapValue;

  const EditorStepRow({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.onDecrease,
    required this.onIncrease,
    this.height = 68,
    this.onTapValue,
  });

  @override
  Widget build(BuildContext context) {
    return EditorRow(
      label: label,
      height: height,
      trailing: EditorStepControls(
        id: id,
        label: label,
        value: value,
        onDecrease: onDecrease,
        onIncrease: onIncrease,
        onTapValue: onTapValue,
      ),
    );
  }
}

class EditorStepControls extends StatelessWidget {
  final String id;
  final String label;
  final String value;
  final VoidCallback? onDecrease;
  final VoidCallback? onIncrease;
  final VoidCallback? onTapValue;

  const EditorStepControls({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.onDecrease,
    required this.onIncrease,
    this.onTapValue,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _RepeatingButton(
          key: Key('$id-minus'),
          icon: LucideIcons.minus,
          tooltip: 'Decrease ${label.toLowerCase()}',
          onStep: onDecrease,
        ),
        _buildValue(DialThemeScope.of(context)),
        _RepeatingButton(
          key: Key('$id-plus'),
          icon: LucideIcons.plus,
          tooltip: 'Increase ${label.toLowerCase()}',
          onStep: onIncrease,
        ),
      ],
    );
  }

  Widget _buildValue(DialTheme theme) {
    final text = Text(
      value,
      key: Key('$id-value'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: theme.foreground,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        fontFeatures: tabularFigures,
      ),
    );
    final onTap = onTapValue;
    if (onTap == null) return SizedBox(width: 92, child: text);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: Key('$id-edit'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(width: 92, height: 52, child: Center(child: text)),
      ),
    );
  }
}

class _RepeatingButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onStep;

  const _RepeatingButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onStep,
  });

  @override
  State<_RepeatingButton> createState() => _RepeatingButtonState();
}

class _RepeatingButtonState extends State<_RepeatingButton> {
  Timer? _repeat;

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  void _start() {
    widget.onStep?.call();
    _repeat?.cancel();
    _repeat = Timer.periodic(stepperRepeatInterval, (_) {
      final step = widget.onStep;
      if (step == null) {
        _stop();
      } else {
        step();
      }
    });
  }

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: DialRoundButton(
        icon: widget.icon,
        tooltip: widget.tooltip,
        size: 52,
        onPressed: widget.onStep,
      ),
    );
  }
}
