import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_record.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';
import 'package:reaprime/src/tablet_ui/panels/bean_grinder_picker.dart';
import 'package:reaprime/src/tablet_ui/panels/coffee_labels.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart' show stepGrind;

const double recipeRowHeight = 60;
const double _rowLabelWidth = 116;

enum RecipeFilter {
  all('All'),
  custom('Custom'),
  builtIn('Built-in');

  final String label;
  const RecipeFilter(this.label);

  bool accepts(ProfileRecord record) => switch (this) {
    RecipeFilter.all => true,
    RecipeFilter.custom => !record.isDefault,
    RecipeFilter.builtIn => record.isDefault,
  };
}

enum _RecipePicker { coffee, grinder }

typedef _ContextChange = WorkflowContext Function(WorkflowContext context);

class RecipesPanel extends StatefulWidget {
  final ProfileController? profileController;
  final WorkflowController workflowController;
  final BeanStorageService? beanStorage;
  final GrinderStorageService? grinderStorage;
  final DateTime now;
  final VoidCallback onBack;
  final ValueChanged<String> onApplied;

  const RecipesPanel({
    super.key,
    required this.profileController,
    required this.workflowController,
    required this.now,
    this.beanStorage,
    this.grinderStorage,
    required this.onBack,
    required this.onApplied,
  });

  @override
  State<RecipesPanel> createState() => _RecipesPanelState();
}

class _RecipesPanelState extends State<RecipesPanel> {
  final TextEditingController _search = TextEditingController();
  List<ProfileRecord> _records = const [];
  bool _loading = true;
  RecipeFilter _filter = RecipeFilter.all;
  Profile? _selectedProfile;
  late double _dose;
  late double _yield;
  late double _temperature;
  _RecipePicker? _picker;
  _ContextChange? _coffeeChange;
  _ContextChange? _grinderChange;
  String? _grind;
  BeanBatch? _batch;
  Grinder? _grinder;

  @override
  void initState() {
    super.initState();
    final workflow = widget.workflowController.currentWorkflow;
    _selectProfile(workflow.profile, workflow.context);
    _load();
    unawaited(_loadBatch());
    unawaited(_loadGrinder());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final controller = widget.profileController;
    if (controller == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      final records = await controller.getAll();
      if (!mounted) return;
      setState(() {
        _records = records;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadBatch() async {
    final id = _context.beanBatchId;
    if (id == null) return;
    try {
      final batch = await widget.beanStorage?.getBatchById(id);
      if (mounted && _batch == null) setState(() => _batch = batch);
    } catch (_) {
      return;
    }
  }

  Future<void> _loadGrinder() async {
    final id = _context.grinderId;
    if (id == null) return;
    try {
      final grinder = await widget.grinderStorage?.getGrinderById(id);
      if (mounted && _grinder == null) setState(() => _grinder = grinder);
    } catch (_) {
      return;
    }
  }

  WorkflowContext get _context {
    var context =
        widget.workflowController.currentWorkflow.context ??
        const WorkflowContext();
    context = _coffeeChange?.call(context) ?? context;
    context = _grinderChange?.call(context) ?? context;
    return _grind == null ? context : context.copyWith(grinderSetting: _grind);
  }

  bool get _hasUnsavedCoffeeOrGrind =>
      _coffeeChange != null || _grinderChange != null || _grind != null;

  void _pickCoffee(Bean bean, BeanBatch? batch) => setState(() {
    _picker = null;
    _batch = batch;
    _coffeeChange = (context) => context.clearBeanBatch().copyWith(
      beanBatchId: batch?.id,
      coffeeName: bean.name,
      coffeeRoaster: bean.roaster,
    );
  });

  void _clearCoffee() => setState(() {
    _picker = null;
    _batch = null;
    _coffeeChange = (context) => context.clearBeanBatch();
  });

  void _pickGrinder(Grinder grinder) => setState(() {
    _picker = null;
    _grinder = grinder;
    _grinderChange = (context) => context.clearGrinder().copyWith(
      grinderId: grinder.id,
      grinderModel: grinder.model,
      grinderBurrs: grinder.burrs,
    );
  });

  void _clearGrinder() => setState(() {
    _picker = null;
    _grinder = null;
    _grinderChange = (context) => context.clearGrinder();
  });

  void _selectProfile(Profile profile, WorkflowContext? context) {
    _selectedProfile = profile;
    _dose = context?.targetDoseWeight ?? 18;
    _yield = context?.targetYield ?? profile.targetWeight ?? _dose * 2;
    _temperature = profile.steps.isEmpty ? 93 : profile.steps.first.temperature;
  }

  void _pick(ProfileRecord record) {
    setState(() {
      final current = widget.workflowController.currentWorkflow.context;
      _selectedProfile = record.profile;
      _dose = current?.targetDoseWeight ?? 18;
      final profileTarget = record.profile.targetWeight;
      _yield = profileTarget != null && profileTarget > 0
          ? profileTarget
          : (current?.targetYield ?? _dose * 2);
      _temperature = record.profile.steps.isEmpty
          ? 93
          : record.profile.steps.first.temperature;
    });
  }

  void _apply() {
    final profile = _selectedProfile;
    if (profile == null) return;
    final baseTemperature = profile.steps.isEmpty
        ? _temperature
        : profile.steps.first.temperature;
    final adjusted = _temperature == baseTemperature
        ? profile
        : profile.adjustTemperature(_temperature - baseTemperature);
    widget.workflowController.updateWorkflow(
      profile: adjusted,
      context: _context.copyWith(targetDoseWeight: _dose, targetYield: _yield),
    );
    widget.onApplied(profile.title);
  }

  List<ProfileRecord> get _visible {
    final needle = _search.text.trim().toLowerCase();
    return _records
        .where(_filter.accepts)
        .where(
          (record) =>
              needle.isEmpty ||
              record.profile.title.toLowerCase().contains(needle),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return DialPanelScaffold(
      key: const Key('recipes-panel'),
      title: 'Recipes',
      onBack: _picker == null ? widget.onBack : _closePicker,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 340, child: _buildBrowser()),
          const SizedBox(width: 27),
          Expanded(
            child: switch (_picker) {
              null => _buildDetail(),
              _RecipePicker.coffee => _buildCoffeePicker(),
              _RecipePicker.grinder => _buildGrinderPicker(),
            },
          ),
        ],
      ),
    );
  }

  void _closePicker() => setState(() => _picker = null);

  Widget _buildCoffeePicker() {
    final context = _context;
    return CoffeePicker(
      storage: widget.beanStorage!,
      selected: context,
      now: widget.now,
      onPicked: _pickCoffee,
      onNone: _clearCoffee,
      onClose: _closePicker,
    );
  }

  Widget _buildGrinderPicker() => GrinderPicker(
    storage: widget.grinderStorage!,
    selectedId: _context.grinderId,
    onPicked: _pickGrinder,
    onNone: _clearGrinder,
    onClose: _closePicker,
  );

  Widget _buildBrowser() {
    final theme = DialThemeScope.of(context);
    final visible = _visible;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialTextField(
          key: const Key('recipes-search'),
          controller: _search,
          hint: 'Filter recipes',
          icon: LucideIcons.search,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final filter in RecipeFilter.values)
              DialChoicePill(
                key: Key('recipes-filter-${filter.name}'),
                label: filter.label,
                selected: _filter == filter,
                onTap: () => setState(() => _filter = filter),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _loading
              ? Center(child: CircularProgressIndicator(color: theme.mark))
              : visible.isEmpty
              ? Center(
                  child: Text(
                    widget.profileController == null
                        ? 'Recipe library is not available.'
                        : 'No recipes match.',
                    style: TextStyle(color: theme.muted, fontSize: 16),
                  ),
                )
              : ListView.builder(
                  key: const Key('recipes-list'),
                  itemCount: visible.length,
                  itemBuilder: (context, index) {
                    final record = visible[index];
                    final selected =
                        record.profile.title == _selectedProfile?.title;
                    return DialSelectableTile(
                      title: record.profile.title,
                      subtitle:
                          '${record.isDefault ? 'Built-in' : 'Custom'} · ${record.profile.author}',
                      selected: selected,
                      trailing: selected
                          ? Icon(LucideIcons.check, color: theme.accentInk)
                          : null,
                      onTap: () => _pick(record),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildDetail() {
    final theme = DialThemeScope.of(context);
    final profile = _selectedProfile;
    final current = widget.workflowController.currentWorkflow;
    final active = profile?.title == current.profile.title;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          profile?.title ?? current.profile.title,
          key: const Key('recipes-detail-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.foreground,
            fontSize: 27,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.95,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          !active
              ? 'Tap "Use recipe" to make this active'
              : _hasUnsavedCoffeeOrGrind
              ? 'Tap "Use recipe" to keep your changes'
              : 'Active recipe · ${workflowTemperature(current).round()}°C',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.muted, fontSize: 15),
        ),
        const SizedBox(height: 10),
        _RecipeRow(
          label: 'Dose',
          trailing: [
            EditorStepControls(
              id: 'recipes-dose',
              label: 'Dose',
              value: '${formatGrams(_dose)} g',
              onDecrease: _dose > 8 ? () => setState(() => _dose -= 0.5) : null,
              onIncrease: _dose < 30
                  ? () => setState(() => _dose += 0.5)
                  : null,
            ),
          ],
        ),
        _RecipeRow(
          label: 'Yield',
          detail: _dose <= 0
              ? null
              : '1 : ${(_yield / _dose).toStringAsFixed(1)}',
          detailKey: const Key('recipes-ratio'),
          trailing: [
            EditorStepControls(
              id: 'recipes-yield',
              label: 'Yield',
              value: '${formatGrams(_yield)} g',
              onDecrease: _yield > 15
                  ? () => setState(() => _yield -= 1)
                  : null,
              onIncrease: _yield < 75
                  ? () => setState(() => _yield += 1)
                  : null,
            ),
          ],
        ),
        _RecipeRow(
          label: 'Temperature',
          trailing: [
            EditorStepControls(
              id: 'recipes-temp',
              label: 'Temperature',
              value: '${_temperature.round()}°C',
              onDecrease: _temperature > 80
                  ? () => setState(() => _temperature -= 1)
                  : null,
              onIncrease: _temperature < 99
                  ? () => setState(() => _temperature += 1)
                  : null,
            ),
          ],
        ),
        _buildCoffeeRow(),
        _buildGrindRow(),
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            DialPillButton(label: 'Cancel', onPressed: widget.onBack),
            const SizedBox(width: 12),
            DialPillButton(
              key: const Key('recipes-apply'),
              label: 'Use recipe',
              icon: LucideIcons.check,
              gradient: [theme.accent, theme.accent],
              ink: theme.accentInk,
              onPressed: profile == null ? null : _apply,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCoffeeRow() {
    final theme = DialThemeScope.of(context);
    final selected = _context;
    final batch = _batch?.id == selected.beanBatchId ? _batch : null;
    final name = coffeeLabel(selected);
    final state = batchState(batch, widget.now);
    return _RecipeRow(
      key: const Key('recipes-coffee'),
      label: 'Coffee',
      detail: name == null
          ? 'None'
          : state == null
          ? name
          : '$name, $state',
      detailKey: const Key('recipes-coffee-name'),
      onTap: widget.beanStorage == null
          ? null
          : () => setState(() => _picker = _RecipePicker.coffee),
      trailing: [
        if (widget.beanStorage != null)
          SizedBox(
            width: 48,
            child: Icon(LucideIcons.chevronRight, color: theme.muted),
          ),
      ],
    );
  }

  Widget _buildGrindRow() {
    final selected = _context;
    final grinder = _grinder?.id == selected.grinderId ? _grinder : null;
    final grind = selected.grinderSetting?.trim() ?? '';
    VoidCallback? stepper(int direction) {
      final next = stepGrind(grind.isEmpty ? null : grind, direction, grinder);
      return next == null ? null : () => setState(() => _grind = next);
    }

    return _RecipeRow(
      label: 'Grind',
      detail: selected.grinderModel ?? '',
      detailKey: const Key('recipes-grinder-name'),
      trailing: [
        EditorStepControls(
          id: 'recipes-grind',
          label: 'Grind',
          value: grind.isEmpty ? '-' : grind,
          onDecrease: stepper(-1),
          onIncrease: stepper(1),
        ),
        if (widget.grinderStorage != null)
          DialRoundButton(
            key: const Key('recipes-grinder'),
            icon: LucideIcons.chevronRight,
            tooltip: 'Choose grinder',
            size: 48,
            onPressed: () => setState(() => _picker = _RecipePicker.grinder),
          ),
      ],
    );
  }
}

class _RecipeRow extends StatelessWidget {
  final String label;
  final String? detail;
  final Key? detailKey;
  final List<Widget> trailing;
  final VoidCallback? onTap;

  const _RecipeRow({
    super.key,
    required this.label,
    required this.trailing,
    this.detail,
    this.detailKey,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: recipeRowHeight,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: theme.border)),
          ),
          child: Row(
            spacing: 8,
            children: [
              SizedBox(
                width: _rowLabelWidth,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  detail ?? '',
                  key: detailKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.muted,
                    fontSize: 17,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ),
              ...trailing,
            ],
          ),
        ),
      ),
    );
  }
}
