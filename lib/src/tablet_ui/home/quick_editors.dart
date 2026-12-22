import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/workflow_settings_committer.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/start_policy.dart';
import 'package:reaprime/src/models/device/water_tank.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';
import 'package:reaprime/src/tablet_ui/home/scale_strip.dart';
import 'package:reaprime/src/tablet_ui/home/tank_gauge.dart';

enum QuickEditor { steam, hotWater, flush, tank, dose }

const int minimumSteamTemperature = 135;
const double minimumScaleDose = 5;
const double maximumScaleDose = 30;

bool isSteamEnabled(SteamSettings settings) =>
    settings.targetTemperature >= minimumSteamTemperature;

typedef SaveWorkflowEdit = Future<bool> Function(WorkflowEdit edit);
typedef SaveMachineValue = Future<bool> Function(int value);

class QuickEditorView extends StatelessWidget {
  final QuickEditor editor;
  final Workflow workflow;
  final StartPolicy startPolicy;
  final De1WaterLevels? waterLevels;
  final ValueListenable<double?> scaleWeight;
  final SaveWorkflowEdit onEdit;
  final Future<int> Function()? loadSteamPurgeMode;
  final SaveMachineValue onSteamPurgeMode;
  final SaveMachineValue onRefillLevel;
  final ValueChanged<double> onUseDose;
  final VoidCallback onClose;

  const QuickEditorView({
    super.key,
    required this.editor,
    required this.workflow,
    required this.startPolicy,
    required this.waterLevels,
    required this.scaleWeight,
    required this.onEdit,
    required this.loadSteamPurgeMode,
    required this.onSteamPurgeMode,
    required this.onRefillLevel,
    required this.onUseDose,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: Key('quick-editor-${editor.name}'),
    child: switch (editor) {
      QuickEditor.steam => _WorkflowDraft(
        workflow: workflow,
        onEdit: onEdit,
        builder: (draft, change) => _SteamEditor(
          settings: draft.steamSettings,
          onChanged: (edit) => change(
            (current) =>
                current.copyWith(steamSettings: edit(current.steamSettings)),
          ),
          hint: _startHint('Steam'),
          loadPurgeMode: loadSteamPurgeMode,
          onPurgeMode: onSteamPurgeMode,
          onClose: onClose,
        ),
      ),
      QuickEditor.hotWater => _WorkflowDraft(
        workflow: workflow,
        onEdit: onEdit,
        builder: (draft, change) => _HotWaterEditor(
          settings: draft.hotWaterData,
          onChanged: (edit) => change(
            (current) =>
                current.copyWith(hotWaterData: edit(current.hotWaterData)),
          ),
          hint: _startHint('Hot Water'),
          onClose: onClose,
        ),
      ),
      QuickEditor.flush => _WorkflowDraft(
        workflow: workflow,
        onEdit: onEdit,
        builder: (draft, change) => _FlushEditor(
          settings: draft.rinseData,
          onChanged: (edit) => change(
            (current) => current.copyWith(rinseData: edit(current.rinseData)),
          ),
          hint: _startHint('Flush'),
          onClose: onClose,
        ),
      ),
      QuickEditor.tank => _TankEditor(
        levels: waterLevels,
        onRefillLevel: onRefillLevel,
        onClose: onClose,
      ),
      QuickEditor.dose => _DoseEditor(
        weight: scaleWeight,
        onUseDose: onUseDose,
        onClose: onClose,
      ),
    },
  );

  String? _startHint(String operation) => switch (startPolicy) {
    StartPolicy.groupHead => 'Press $operation on the group head',
    StartPolicy.tablet => 'Tap play on Home to start',
    StartPolicy.unknown => null,
  };
}

class _WorkflowDraft extends StatefulWidget {
  final Workflow workflow;
  final SaveWorkflowEdit onEdit;
  final Widget Function(Workflow draft, ValueChanged<WorkflowEdit> change)
  builder;

  const _WorkflowDraft({
    required this.workflow,
    required this.onEdit,
    required this.builder,
  });

  @override
  State<_WorkflowDraft> createState() => _WorkflowDraftState();
}

class _WorkflowDraftState extends State<_WorkflowDraft> {
  late Workflow _draft = widget.workflow;
  int _unsaved = 0;

  @override
  void didUpdateWidget(_WorkflowDraft oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_unsaved == 0) _draft = widget.workflow;
  }

  Future<void> _change(WorkflowEdit edit) async {
    setState(() {
      _draft = edit(_draft);
      _unsaved++;
    });
    await widget.onEdit(edit);
    if (!mounted) return;
    setState(() {
      _unsaved--;
      if (_unsaved == 0) _draft = widget.workflow;
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(_draft, _change);
}

String _celsius(double value) => '${value.round()}°C';
String _seconds(double value) => '${value.round()} s';
String _millilitersPerSecond(double value) =>
    '${value.toStringAsFixed(1)} ml/s';

class _SteamEditor extends StatefulWidget {
  final SteamSettings settings;
  final ValueChanged<SteamSettings Function(SteamSettings current)> onChanged;
  final String? hint;
  final Future<int> Function()? loadPurgeMode;
  final SaveMachineValue onPurgeMode;
  final VoidCallback onClose;

  const _SteamEditor({
    required this.settings,
    required this.onChanged,
    required this.hint,
    required this.loadPurgeMode,
    required this.onPurgeMode,
    required this.onClose,
  });

  @override
  State<_SteamEditor> createState() => _SteamEditorState();
}

class _SteamEditorState extends State<_SteamEditor> {
  late int _lastTemperature = isSteamEnabled(widget.settings)
      ? widget.settings.targetTemperature
      : SteamSettings.defaults().targetTemperature;
  bool? _twoTapStop;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPurgeMode());
  }

  Future<void> _loadPurgeMode() async {
    try {
      final mode = await widget.loadPurgeMode?.call();
      if (mounted && mode != null) setState(() => _twoTapStop = mode == 1);
    } catch (_) {
      if (mounted) setState(() => _twoTapStop = null);
    }
  }

  void _setEnabled(bool enabled) {
    if (!enabled) _lastTemperature = widget.settings.targetTemperature;
    final temperature = enabled ? _lastTemperature : 0;
    widget.onChanged(
      (current) => current.copyWith(targetTemperature: temperature),
    );
  }

  Future<void> _setTwoTapStop(bool enabled) async {
    setState(() => _twoTapStop = enabled);
    final saved = await widget.onPurgeMode(enabled ? 1 : 0);
    if (mounted && !saved) setState(() => _twoTapStop = !enabled);
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final enabled = isSteamEnabled(settings);
    return QuickEditorFrame(
      title: 'Steam',
      hint: enabled ? widget.hint : 'Steam is off',
      onClose: widget.onClose,
      trailing: Semantics(
        label: 'Steam heating',
        child: DialSwitch(
          key: const Key('steam-enabled'),
          value: enabled,
          onChanged: _setEnabled,
        ),
      ),
      children: [
        if (enabled) ...[
          EditorStepper(
            id: 'steam-temperature',
            label: 'Temperature',
            value: settings.targetTemperature.toDouble(),
            min: minimumSteamTemperature.toDouble(),
            max: 170,
            step: 1,
            format: _celsius,
            onChanged: (value) => widget.onChanged(
              (current) => current.copyWith(targetTemperature: value.round()),
            ),
          ),
          EditorStepper(
            id: 'steam-time',
            label: 'Time',
            value: settings.duration.toDouble(),
            min: 5,
            max: 255,
            step: 5,
            format: _seconds,
            onChanged: (value) => widget.onChanged(
              (current) => current.copyWith(duration: value.round()),
            ),
          ),
          EditorStepper(
            id: 'steam-flow',
            label: 'Flow',
            value: settings.flow,
            min: 0.4,
            max: 2.5,
            step: 0.1,
            format: _millilitersPerSecond,
            onChanged: (value) =>
                widget.onChanged((current) => current.copyWith(flow: value)),
          ),
        ],
        if (_twoTapStop case final twoTapStop?)
          EditorRow(
            label: 'Two-tap stop',
            trailing: DialSwitch(
              key: const Key('steam-two-tap'),
              value: twoTapStop,
              onChanged: _setTwoTapStop,
            ),
          ),
      ],
    );
  }
}

class _HotWaterEditor extends StatelessWidget {
  final HotWaterData settings;
  final ValueChanged<HotWaterData Function(HotWaterData current)> onChanged;
  final String? hint;
  final VoidCallback onClose;

  const _HotWaterEditor({
    required this.settings,
    required this.onChanged,
    required this.hint,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) => QuickEditorFrame(
    title: 'Hot Water',
    hint: hint,
    onClose: onClose,
    children: [
      EditorStepper(
        id: 'water-temperature',
        label: 'Temperature',
        value: settings.targetTemperature.toDouble(),
        min: 50,
        max: 95,
        step: 1,
        format: _celsius,
        onChanged: (value) => onChanged(
          (current) => current.copyWith(targetTemperature: value.round()),
        ),
      ),
      EditorStepper(
        id: 'water-volume',
        label: 'Volume',
        value: settings.volume.toDouble(),
        min: 0,
        max: 250,
        step: 5,
        format: (value) => '${value.round()} ml',
        onChanged: (value) =>
            onChanged((current) => current.copyWith(volume: value.round())),
      ),
      EditorStepper(
        id: 'water-time',
        label: 'Time limit',
        value: settings.duration.toDouble(),
        min: 5,
        max: 60,
        step: 5,
        format: _seconds,
        onChanged: (value) =>
            onChanged((current) => current.copyWith(duration: value.round())),
      ),
      EditorStepper(
        id: 'water-flow',
        label: 'Flow',
        value: settings.flow,
        min: 1,
        max: 10,
        step: 0.5,
        format: _millilitersPerSecond,
        onChanged: (value) =>
            onChanged((current) => current.copyWith(flow: value)),
      ),
    ],
  );
}

class _FlushEditor extends StatelessWidget {
  final RinseData settings;
  final ValueChanged<RinseData Function(RinseData current)> onChanged;
  final String? hint;
  final VoidCallback onClose;

  const _FlushEditor({
    required this.settings,
    required this.onChanged,
    required this.hint,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) => QuickEditorFrame(
    title: 'Flush',
    hint: hint,
    onClose: onClose,
    children: [
      EditorStepper(
        id: 'flush-temperature',
        label: 'Temperature',
        value: settings.targetTemperature.toDouble(),
        min: 5,
        max: 95,
        step: 5,
        format: _celsius,
        onChanged: (value) => onChanged(
          (current) => current.copyWith(targetTemperature: value.round()),
        ),
      ),
      EditorStepper(
        id: 'flush-time',
        label: 'Time',
        value: settings.duration.toDouble(),
        min: 3,
        max: 60,
        step: 1,
        format: _seconds,
        onChanged: (value) =>
            onChanged((current) => current.copyWith(duration: value.round())),
      ),
      EditorStepper(
        id: 'flush-flow',
        label: 'Flow',
        value: settings.flow,
        min: 1,
        max: 8,
        step: 0.5,
        format: _millilitersPerSecond,
        onChanged: (value) =>
            onChanged((current) => current.copyWith(flow: value)),
      ),
    ],
  );
}

class _TankEditor extends StatefulWidget {
  final De1WaterLevels? levels;
  final SaveMachineValue onRefillLevel;
  final VoidCallback onClose;

  const _TankEditor({
    required this.levels,
    required this.onRefillLevel,
    required this.onClose,
  });

  @override
  State<_TankEditor> createState() => _TankEditorState();
}

class _TankEditorState extends State<_TankEditor> {
  int? _refillDraft;
  int? _savedRefill;

  Future<void> _setRefillLevel(int millimeters) async {
    setState(() => _refillDraft = millimeters);
    final saved = await widget.onRefillLevel(millimeters);
    if (saved) {
      _savedRefill = millimeters;
    } else if (mounted) {
      setState(() => _refillDraft = _savedRefill);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final levels = widget.levels;
    final refill = _refillDraft?.toDouble() ?? levels?.refillLevel ?? 0;
    return QuickEditorFrame(
      title: 'Water tank',
      hint: levels == null ? 'Waiting for a tank reading' : null,
      onClose: widget.onClose,
      children: [
        if (levels != null) ...[
          const SizedBox(height: 22),
          Row(
            children: [
              TankGauge(
                levels: De1WaterLevels(
                  currentLevel: levels.currentLevel,
                  refillLevel: refill,
                ),
                size: const Size(104, 140),
                markerLevel: refill,
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'About ${(waterTankMilliliters(levels.currentLevel) / 1000).toStringAsFixed(1)} litres',
                      key: const Key('tank-litres'),
                      style: TextStyle(
                        color: theme.foreground,
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${levels.currentLevel.round()} mm',
                      style: TextStyle(color: theme.muted, fontSize: 17),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Divider(height: 1, thickness: 1, color: theme.border),
          EditorStepper(
            id: 'tank-refill',
            label: 'Refill warning at',
            value: refill.roundToDouble(),
            min: 0,
            max: 30,
            step: 1,
            format: (value) => '${value.round()} mm',
            onChanged: (value) => _setRefillLevel(value.round()),
          ),
        ],
      ],
    );
  }
}

class _DoseEditor extends StatelessWidget {
  final ValueListenable<double?> weight;
  final ValueChanged<double> onUseDose;
  final VoidCallback onClose;

  const _DoseEditor({
    required this.weight,
    required this.onUseDose,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return QuickEditorFrame(
      title: 'Dose',
      hint: 'Weigh 5 to 30 g of beans. The target yield stays the same.',
      onClose: onClose,
      children: [
        ValueListenableBuilder<double?>(
          valueListenable: weight,
          builder: (context, reading, _) {
            final dose = reading == null ? null : (reading * 10).round() / 10;
            final usable =
                dose != null &&
                dose >= minimumScaleDose &&
                dose <= maximumScaleDose;
            return Column(
              children: [
                const SizedBox(height: 48),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    dose == null ? '- g' : '${formatScaleWeight(dose)} g',
                    key: const Key('dose-weight'),
                    style: TextStyle(
                      color: theme.foreground,
                      fontSize: 64,
                      letterSpacing: -2,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ),
                const SizedBox(height: 32),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: DialPillButton(
                    key: const Key('dose-use'),
                    label: usable
                        ? 'Use ${formatScaleWeight(dose)} g as dose'
                        : 'Use as dose',
                    onPressed: usable ? () => onUseDose(dose) : null,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
