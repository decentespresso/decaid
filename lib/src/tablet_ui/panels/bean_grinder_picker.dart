import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';
import 'package:reaprime/src/tablet_ui/panels/coffee_labels.dart';

final Logger _log = Logger('BeanGrinderPicker');

typedef CoffeePicked = void Function(Bean bean, BeanBatch? batch);

class CoffeePicker extends StatefulWidget {
  final BeanStorageService storage;
  final WorkflowContext selected;
  final DateTime now;
  final CoffeePicked onPicked;
  final VoidCallback onNone;
  final VoidCallback onClose;

  const CoffeePicker({
    super.key,
    required this.storage,
    required this.selected,
    required this.now,
    required this.onPicked,
    required this.onNone,
    required this.onClose,
  });

  @override
  State<CoffeePicker> createState() => _CoffeePickerState();
}

class _CoffeePickerState extends State<CoffeePicker> {
  StreamSubscription<List<Bean>>? _subscription;
  List<Bean>? _beans;
  List<BeanBatch> _batches = const [];
  bool _failed = false;
  bool _adding = false;
  int _reads = 0;

  @override
  void initState() {
    super.initState();
    _subscription = widget.storage.watchAllBeans().listen(
      _onBeans,
      onError: _onError,
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  Future<void> _onBeans(List<Bean> beans) async {
    final read = ++_reads;
    try {
      final batches = await widget.storage.getAllBatches();
      if (!mounted || read != _reads) return;
      setState(() {
        _beans = beans;
        _batches = newestFirst(batches);
        _failed = false;
      });
    } catch (error, stackTrace) {
      _onError(error, stackTrace);
    }
  }

  void _onError(Object error, StackTrace stackTrace) {
    _log.warning('Could not read beans', error, stackTrace);
    if (mounted) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_adding) {
      return QuickAddCoffee(
        storage: widget.storage,
        now: widget.now,
        onAdded: widget.onPicked,
        onClose: () => setState(() => _adding = false),
      );
    }
    final beans = _beans;
    return Column(
      key: const Key('coffee-picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PickerHeader(
          title: 'Coffee',
          onClose: widget.onClose,
          trailing: DialPillButton(
            key: const Key('coffee-quick-add'),
            label: 'Quick add',
            icon: LucideIcons.plus,
            height: 50,
            fontSize: 17,
            onPressed: () => setState(() => _adding = true),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: beans == null
              ? _PickerStatus(
                  failure: _failed ? 'Could not read your beans.' : null,
                )
              : _buildList(beans),
        ),
      ],
    );
  }

  Widget _buildList(List<Bean> beans) {
    final byId = {for (final bean in beans) bean.id: bean};
    final batches = [
      for (final batch in _batches)
        if (byId[batch.beanId] != null) batch,
    ];
    final entries = <Widget Function()>[
      () => _NoneTile(
        id: 'coffee',
        selected: coffeeLabel(widget.selected) == null,
        onTap: widget.onNone,
      ),
      if (batches.isNotEmpty) () => const _PickerCaption('Recent batches'),
      for (final batch in batches)
        () => _buildBatch(byId[batch.beanId]!, batch),
      if (beans.isNotEmpty) () => const _PickerCaption('All beans'),
      for (final bean in beans)
        () => _buildBean(
          bean,
          batches.where((batch) => batch.beanId == bean.id).firstOrNull,
        ),
      if (beans.isEmpty)
        () => const _PickerCaption('No beans yet. Use Quick add.'),
    ];
    return ListView.builder(
      key: const Key('coffee-list'),
      itemCount: entries.length,
      itemBuilder: (context, index) => entries[index](),
    );
  }

  Widget _buildBatch(Bean bean, BeanBatch batch) => DialSelectableTile(
    key: Key('coffee-batch-${batch.id}'),
    title: _beanLabel(bean),
    subtitle: batchState(batch, widget.now) ?? 'no roast date',
    selected: batch.id == widget.selected.beanBatchId,
    onTap: () => widget.onPicked(bean, batch),
  );

  Widget _buildBean(Bean bean, BeanBatch? newest) {
    final selected = widget.selected;
    return DialSelectableTile(
      key: Key('coffee-bean-${bean.id}'),
      title: _beanLabel(bean),
      subtitle: newest == null
          ? 'No batches'
          : 'Newest batch, '
                '${batchState(newest, widget.now) ?? 'no roast date'}',
      selected:
          selected.beanBatchId == null &&
          selected.coffeeName == bean.name &&
          selected.coffeeRoaster == bean.roaster,
      onTap: () => widget.onPicked(bean, newest),
    );
  }
}

String _beanLabel(Bean bean) =>
    coffeeLabel(
      WorkflowContext(coffeeName: bean.name, coffeeRoaster: bean.roaster),
    ) ??
    'Unnamed coffee';

class QuickAddCoffee extends StatefulWidget {
  final BeanStorageService storage;
  final DateTime now;
  final CoffeePicked onAdded;
  final VoidCallback onClose;

  const QuickAddCoffee({
    super.key,
    required this.storage,
    required this.now,
    required this.onAdded,
    required this.onClose,
  });

  @override
  State<QuickAddCoffee> createState() => _QuickAddCoffeeState();
}

class _QuickAddCoffeeState extends State<QuickAddCoffee> {
  final TextEditingController _roaster = TextEditingController();
  final TextEditingController _name = TextEditingController();
  DateTime? _roastDate;
  bool _saving = false;
  bool _failed = false;

  @override
  void dispose() {
    _roaster.dispose();
    _name.dispose();
    super.dispose();
  }

  DateTime get _today =>
      DateTime(widget.now.year, widget.now.month, widget.now.day);

  bool get _complete =>
      _roaster.text.trim().isNotEmpty && _name.text.trim().isNotEmpty;

  void _moveRoastDate(int days) => setState(() {
    final date = _roastDate;
    _roastDate = date == null
        ? _today
        : DateTime(date.year, date.month, date.day + days);
  });

  Future<void> _save() async {
    if (_saving || !_complete) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    final bean = Bean.create(
      roaster: _roaster.text.trim(),
      name: _name.text.trim(),
    );
    final batch = BeanBatch.create(beanId: bean.id, roastDate: _roastDate);
    try {
      await _store(bean, batch);
    } catch (error, stackTrace) {
      _log.warning('Could not save new coffee', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failed = true;
      });
      return;
    }
    if (mounted) widget.onAdded(bean, batch);
  }

  Future<void> _store(Bean bean, BeanBatch batch) async {
    await widget.storage.insertBean(bean);
    try {
      await widget.storage.insertBatch(batch);
    } catch (_) {
      await widget.storage.deleteBean(bean.id);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Column(
      key: const Key('coffee-quick-add-form'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PickerHeader(title: 'Quick add', onClose: widget.onClose),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: DialTextField(
                key: const Key('quick-add-roaster'),
                controller: _roaster,
                hint: 'Roaster',
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DialTextField(
                key: const Key('quick-add-name'),
                controller: _name,
                hint: 'Coffee name',
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildRoastDate(theme),
        const Spacer(),
        Row(
          children: [
            Expanded(
              child: Text(
                _failed ? 'Not saved. Try again.' : '',
                key: const Key('quick-add-status'),
                style: TextStyle(color: theme.muted, fontSize: 16),
              ),
            ),
            DialPillButton(
              key: const Key('quick-add-save'),
              label: 'Add coffee',
              icon: LucideIcons.check,
              gradient: [theme.accent, theme.accent],
              ink: theme.accentInk,
              onPressed: _complete && !_saving ? _save : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRoastDate(DialTheme theme) {
    final date = _roastDate;
    return SizedBox(
      height: 60,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Roast date',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  roastAge(date, widget.now) ?? 'Optional',
                  key: const Key('quick-add-roast-age'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.muted, fontSize: 15),
                ),
              ],
            ),
          ),
          if (date != null) ...[
            DialRoundButton(
              key: const Key('quick-add-roast-clear'),
              icon: LucideIcons.x,
              tooltip: 'Clear roast date',
              onPressed: () => setState(() => _roastDate = null),
            ),
            const SizedBox(width: 12),
          ],
          EditorStepControls(
            id: 'quick-add-roast',
            label: 'Roast date',
            value: date == null ? '-' : formatMonthDay(date),
            onDecrease: () => _moveRoastDate(-1),
            onIncrease: date == null || date.isBefore(_today)
                ? () => _moveRoastDate(1)
                : null,
          ),
        ],
      ),
    );
  }
}

class GrinderPicker extends StatefulWidget {
  final GrinderStorageService storage;
  final String? selectedId;
  final ValueChanged<Grinder> onPicked;
  final VoidCallback onNone;
  final VoidCallback onClose;

  const GrinderPicker({
    super.key,
    required this.storage,
    required this.selectedId,
    required this.onPicked,
    required this.onNone,
    required this.onClose,
  });

  @override
  State<GrinderPicker> createState() => _GrinderPickerState();
}

class _GrinderPickerState extends State<GrinderPicker> {
  late final Stream<List<Grinder>> _grinders = widget.storage
      .watchAllGrinders();

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('grinder-picker'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PickerHeader(title: 'Grinder', onClose: widget.onClose),
        const SizedBox(height: 10),
        Expanded(
          child: StreamBuilder<List<Grinder>>(
            stream: _grinders,
            builder: (context, snapshot) {
              final grinders = snapshot.data;
              return grinders == null
                  ? _PickerStatus(
                      failure: snapshot.hasError
                          ? 'Could not read your grinders.'
                          : null,
                    )
                  : _buildList(grinders);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildList(List<Grinder> grinders) => ListView.builder(
    key: const Key('grinder-list'),
    itemCount: grinders.isEmpty ? 2 : grinders.length + 1,
    itemBuilder: (context, index) {
      if (index == 0) {
        return _NoneTile(
          id: 'grinder',
          selected: widget.selectedId == null,
          onTap: widget.onNone,
        );
      }
      if (grinders.isEmpty) return const _PickerCaption('No grinders yet.');
      final grinder = grinders[index - 1];
      return DialSelectableTile(
        key: Key('grinder-${grinder.id}'),
        title: grinder.model,
        subtitle: grinder.burrs,
        selected: grinder.id == widget.selectedId,
        onTap: () => widget.onPicked(grinder),
      );
    },
  );
}

class _PickerHeader extends StatelessWidget {
  final String title;
  final VoidCallback onClose;
  final Widget? trailing;

  const _PickerHeader({
    required this.title,
    required this.onClose,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 50,
    child: Row(
      children: [
        DialRoundButton(
          key: const Key('picker-back'),
          icon: LucideIcons.chevronLeft,
          tooltip: 'Back to recipe',
          onPressed: onClose,
        ),
        const SizedBox(width: 14),
        Expanded(child: DialSectionTitle(title)),
        ?trailing,
      ],
    ),
  );
}

class _PickerStatus extends StatelessWidget {
  final String? failure;

  const _PickerStatus({required this.failure});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final text = failure;
    return Center(
      child: text == null
          ? CircularProgressIndicator(color: theme.mark)
          : Text(text, style: TextStyle(color: theme.muted, fontSize: 17)),
    );
  }
}

class _PickerCaption extends StatelessWidget {
  final String text;

  const _PickerCaption(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
    child: DialCaption(text, maxLines: 1),
  );
}

class _NoneTile extends StatelessWidget {
  final String id;
  final bool selected;
  final VoidCallback onTap;

  const _NoneTile({
    required this.id,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => DialSelectableTile(
    key: Key('$id-none'),
    title: 'None',
    selected: selected,
    onTap: onTap,
  );
}
