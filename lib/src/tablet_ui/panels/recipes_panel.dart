import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_record.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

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

class RecipesPanel extends StatefulWidget {
  final ProfileController? profileController;
  final WorkflowController workflowController;
  final VoidCallback onBack;
  final ValueChanged<String> onApplied;

  const RecipesPanel({
    super.key,
    required this.profileController,
    required this.workflowController,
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

  @override
  void initState() {
    super.initState();
    final workflow = widget.workflowController.currentWorkflow;
    _selectProfile(workflow.profile, workflow.context);
    _load();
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
    final context =
        widget.workflowController.currentWorkflow.context ??
        const WorkflowContext();
    widget.workflowController.updateWorkflow(
      profile: adjusted,
      context: context.copyWith(targetDoseWeight: _dose, targetYield: _yield),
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
      onBack: widget.onBack,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 340, child: _buildBrowser()),
          const SizedBox(width: 27),
          Expanded(child: _buildDetail()),
        ],
      ),
    );
  }

  Widget _buildBrowser() {
    final theme = DialThemeScope.of(context);
    final visible = _visible;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('recipes-search'),
          controller: _search,
          onChanged: (_) => setState(() {}),
          style: TextStyle(color: theme.foreground, fontSize: 16),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Filter recipes',
            hintStyle: TextStyle(color: theme.muted),
            prefixIcon: Icon(LucideIcons.search, color: theme.muted, size: 18),
            filled: true,
            fillColor: theme.soft,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: theme.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: theme.border),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final filter in RecipeFilter.values)
              ChoiceChip(
                key: Key('recipes-filter-${filter.name}'),
                label: Text(filter.label),
                selected: _filter == filter,
                showCheckmark: false,
                selectedColor: theme.accent,
                backgroundColor: theme.soft,
                side: BorderSide(color: theme.border),
                labelStyle: TextStyle(
                  color: _filter == filter ? theme.accentInk : theme.foreground,
                  fontWeight: FontWeight.w600,
                ),
                onSelected: (_) => setState(() => _filter = filter),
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
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            profile?.title ?? current.profile.title,
            key: const Key('recipes-detail-title'),
            maxLines: 2,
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
            profile?.title == current.profile.title
                ? 'Active recipe · ${workflowTemperature(current).round()}°C'
                : 'Tap "Use recipe" to make this active',
            style: TextStyle(color: theme.muted, fontSize: 15),
          ),
          const SizedBox(height: 12),
          _Stepper(
            title: 'Coffee dose',
            value: '${formatGrams(_dose)} g',
            keyPrefix: 'dose',
            onMinus: _dose > 8 ? () => setState(() => _dose -= 0.5) : null,
            onPlus: _dose < 30 ? () => setState(() => _dose += 0.5) : null,
          ),
          _Stepper(
            title: 'Target yield',
            value: '${formatGrams(_yield)} g',
            keyPrefix: 'yield',
            onMinus: _yield > 15 ? () => setState(() => _yield -= 1) : null,
            onPlus: _yield < 75 ? () => setState(() => _yield += 1) : null,
          ),
          _Stepper(
            title: 'Brew temperature',
            value: '${_temperature.round()}°C',
            keyPrefix: 'temp',
            onMinus: _temperature > 80
                ? () => setState(() => _temperature -= 1)
                : null,
            onPlus: _temperature < 99
                ? () => setState(() => _temperature += 1)
                : null,
          ),
          DialSettingRow(
            title: 'Ratio',
            trailing: Text(
              _dose <= 0 ? '-' : '1 : ${(_yield / _dose).toStringAsFixed(2)}',
              style: TextStyle(
                color: theme.foreground,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 18),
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
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  final String title;
  final String value;
  final String keyPrefix;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  const _Stepper({
    required this.title,
    required this.value,
    required this.keyPrefix,
    required this.onMinus,
    required this.onPlus,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return DialSettingRow(
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DialRoundButton(
            key: Key('recipes-$keyPrefix-minus'),
            icon: LucideIcons.minus,
            tooltip: 'Decrease $title',
            size: 44,
            iconSize: 20,
            onPressed: onMinus,
          ),
          SizedBox(
            width: 92,
            child: Text(
              value,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 19,
                fontWeight: FontWeight.w600,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
          DialRoundButton(
            key: Key('recipes-$keyPrefix-plus'),
            icon: LucideIcons.plus,
            tooltip: 'Increase $title',
            size: 44,
            iconSize: 20,
            onPressed: onPlus,
          ),
        ],
      ),
    );
  }
}
