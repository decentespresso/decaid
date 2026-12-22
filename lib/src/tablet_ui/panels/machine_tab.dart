import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';
import 'package:reaprime/src/tablet_ui/maintenance/maintenance_copy.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';

class MachineTab extends StatelessWidget {
  final MaintenanceController maintenance;
  final String? machineName;
  final MachineInfo? machineInfo;
  final int? refillLevel;
  final ValueChanged<MaintenanceAction> onPrepare;
  final Future<bool> Function(int millimeters) onRefillLevel;

  const MachineTab({
    super.key,
    required this.maintenance,
    required this.machineName,
    required this.machineInfo,
    required this.refillLevel,
    required this.onPrepare,
    required this.onRefillLevel,
  });

  String get _identity {
    final name = machineName;
    final info = machineInfo;
    if (name == null || info == null) return 'Machine not connected';
    return [
      name,
      if (info.version != '0') 'firmware ${info.version}',
      if (info.groupHeadControllerPresent) 'group head controller',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: maintenance,
      builder: (context, _) {
        final block = maintenance.startBlock;
        final level = refillLevel;
        return SettingsTabBody(
          title: 'Machine',
          subtitle: _identity,
          children: [
            if (block != null)
              SettingsNote(
                maintenanceBlockText(block),
                key: const Key('maintenance-block'),
              ),
            for (final action in MaintenanceAction.values)
              _buildAction(action, enabled: block == null),
            if (level != null)
              _RefillRow(level: level, onRefillLevel: onRefillLevel),
          ],
        );
      },
    );
  }

  Widget _buildAction(MaintenanceAction action, {required bool enabled}) {
    final copy = MaintenanceCopy.of(action);
    return DialSettingRow(
      title: copy.title,
      subtitle: copy.detail,
      trailing: DialPillButton(
        key: Key('maintenance-${action.name}'),
        label: 'Start',
        fontSize: 16,
        onPressed: enabled ? () => onPrepare(action) : null,
      ),
    );
  }
}

class _RefillRow extends StatefulWidget {
  final int level;
  final Future<bool> Function(int millimeters) onRefillLevel;

  const _RefillRow({required this.level, required this.onRefillLevel});

  @override
  State<_RefillRow> createState() => _RefillRowState();
}

class _RefillRowState extends State<_RefillRow> {
  int? _draft;

  @override
  void didUpdateWidget(_RefillRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.level != oldWidget.level) _draft = null;
  }

  Future<void> _save(int millimeters) async {
    setState(() => _draft = millimeters);
    final saved = await widget.onRefillLevel(millimeters);
    if (mounted && !saved) setState(() => _draft = null);
  }

  @override
  Widget build(BuildContext context) => EditorStepper(
    id: 'machine-refill',
    label: 'Refill warning',
    value: (_draft ?? widget.level).toDouble(),
    min: 0,
    max: 30,
    step: 1,
    format: (value) => '${value.round()} mm',
    onChanged: (value) => _save(value.round()),
  );
}
