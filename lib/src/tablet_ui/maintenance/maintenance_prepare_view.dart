import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/maintenance/hold_button.dart';
import 'package:reaprime/src/tablet_ui/maintenance/maintenance_copy.dart';

class MaintenancePrepareView extends StatefulWidget {
  final MaintenanceAction action;
  final MaintenanceBlock? block;
  final StartPolicy startPolicy;
  final VoidCallback onStart;
  final VoidCallback onBack;

  const MaintenancePrepareView({
    super.key,
    required this.action,
    required this.block,
    required this.startPolicy,
    required this.onStart,
    required this.onBack,
  });

  @override
  State<MaintenancePrepareView> createState() => _MaintenancePrepareViewState();
}

class _MaintenancePrepareViewState extends State<MaintenancePrepareView> {
  final Set<int> _ticked = {};

  MaintenanceCopy get _copy => MaintenanceCopy.of(widget.action);

  bool get _startsAtGroupHead =>
      widget.action == MaintenanceAction.backflush &&
      widget.startPolicy == StartPolicy.groupHead;

  bool get _isPrepared =>
      !_copy.needsConfirmation || _ticked.length == _copy.steps.length;

  VoidCallback? get _onStart =>
      widget.block == null && _isPrepared ? widget.onStart : null;

  String? get _hint {
    final block = widget.block;
    if (block != null) return maintenanceBlockText(block);
    if (!_isPrepared) return 'Tick every step to continue';
    if (_startsAtGroupHead) {
      return 'Next you press Espresso on the group head';
    }
    return null;
  }

  void _toggle(int index) => setState(() {
    if (!_ticked.remove(index)) _ticked.add(index);
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final steps = _copy.steps;
    return DialPanelScaffold(
      key: const Key('maintenance-prepare'),
      title: _copy.title,
      onBack: widget.onBack,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DialCaption('Before you start'),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (var i = 0; i < steps.length; i++)
                  _StepRow(
                    key: Key('maintenance-step-$i'),
                    number: i + 1,
                    text: steps[i],
                    ticked: _ticked.contains(i),
                    onTap: _copy.needsConfirmation ? () => _toggle(i) : null,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  _hint ?? '',
                  key: const Key('maintenance-hint'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.muted, fontSize: 17),
                ),
              ),
              const SizedBox(width: 16),
              _buildStart(theme),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStart(DialTheme theme) {
    if (_copy.needsConfirmation) {
      return HoldToConfirmButton(
        key: const Key('maintenance-start'),
        label: 'Press and hold to start',
        onConfirmed: _onStart,
      );
    }
    return DialPillButton(
      key: const Key('maintenance-start'),
      label: _startsAtGroupHead ? 'Continue' : 'Start',
      height: 56,
      gradient: [theme.accent, theme.accent],
      ink: theme.accentInk,
      onPressed: _onStart,
    );
  }
}

class _StepRow extends StatelessWidget {
  final int number;
  final String text;
  final bool ticked;
  final VoidCallback? onTap;

  const _StepRow({
    super.key,
    required this.number,
    required this.text,
    required this.ticked,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      checked: onTap == null ? null : ticked,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 58),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ticked ? theme.accent : theme.soft,
                    border: Border.all(
                      color: ticked ? theme.accent : theme.border,
                    ),
                  ),
                  child: ticked
                      ? Icon(
                          LucideIcons.check,
                          size: 19,
                          color: theme.accentInk,
                        )
                      : Text(
                          '$number',
                          style: TextStyle(
                            color: theme.foreground,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    text,
                    style: TextStyle(color: theme.foreground, fontSize: 19),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
