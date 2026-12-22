import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/charts/shot_curves_chart.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_compare.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_history_query.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart';

const Duration shotSearchDelay = Duration(milliseconds: 300);

class ShotHistoryPanel extends StatefulWidget {
  final StorageService? storage;
  final ShotEditor? editor;
  final WorkflowController workflowController;
  final DateTime now;
  final VoidCallback onBack;
  final ValueChanged<String> onRepeated;
  final ValueChanged<String>? onUseGrind;
  final VoidCallback? onEditNotSaved;
  final String? compareShotId;

  const ShotHistoryPanel({
    super.key,
    required this.storage,
    required this.workflowController,
    required this.now,
    required this.onBack,
    required this.onRepeated,
    this.editor,
    this.onUseGrind,
    this.onEditNotSaved,
    this.compareShotId,
  });

  @override
  State<ShotHistoryPanel> createState() => _ShotHistoryPanelState();
}

class _ShotHistoryPanelState extends State<ShotHistoryPanel> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _search = TextEditingController();
  ShotFilter _filter = ShotFilter.all;
  ShotQuery _query = everyShot;
  Timer? _searchTimer;
  StreamSubscription<void>? _shotsSubscription;
  final List<domain.ShotRecord> _shots = [];
  bool _loading = false;
  bool _exhausted = false;
  bool _queryChanged = false;
  String? _error;
  int _offset = 0;
  domain.ShotRecord? _detail;
  String? _detailId;
  CurveSamples? _curves;
  ShotReviewSession? _review;
  ReviewTextField? _editingText;
  bool _confirmingDelete = false;
  bool _deleting = false;
  String? _savingId;
  String? _actionError;
  int _listGeneration = 0;
  bool _choosingReference = false;
  domain.ShotRecord? _reference;
  int _compareRequest = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _shotsSubscription = widget.editor?.persistence.shotsChanged.listen(
      (_) => _onShotsChanged(),
    );
    final compareShotId = widget.compareShotId;
    if (compareShotId != null) unawaited(_openComparison(compareShotId));
    _loadMore();
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    unawaited(_shotsSubscription?.cancel());
    _finishReview();
    _curves?.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 400) _loadMore();
  }

  void _onSearchChanged(String _) {
    _searchTimer?.cancel();
    _searchTimer = Timer(shotSearchDelay, _applyQuery);
  }

  void _chooseFilter(ShotFilter filter) {
    setState(() => _filter = filter);
    _applyQuery();
  }

  void _applyQuery() {
    _searchTimer?.cancel();
    final query = shotQuery(
      search: _search.text,
      filter: _filter,
      workflow: widget.workflowController.currentWorkflow,
    );
    if (query == _query) return;
    _query = query;
    _queryChanged = true;
    unawaited(_reload());
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _onShotsChanged() {
    if (!mounted || _review != null || _deleting) return;
    unawaited(_reload());
    unawaited(_refreshDetail());
  }

  Future<void> _loadMore() async {
    if (_loading || _exhausted) return;
    await _fetch(offset: _offset, limit: shotHistoryPageSize);
  }

  Future<void> _reload() => _fetch(
    offset: 0,
    limit: _queryChanged || _offset < shotHistoryPageSize
        ? shotHistoryPageSize
        : _offset,
  );

  Future<void> _fetch({required int offset, required int limit}) async {
    final storage = widget.storage;
    if (storage == null) return;
    final generation = ++_listGeneration;
    setState(() => _loading = true);
    final List<domain.ShotRecord> page;
    try {
      page = await loadShotPage(
        storage,
        offset: offset,
        limit: limit,
        query: _query,
      );
    } catch (_) {
      if (!mounted || generation != _listGeneration) return;
      setState(() {
        _loading = false;
        _exhausted = true;
        _error = 'Could not read shot history.';
        if (_queryChanged) _shots.clear();
        _queryChanged = false;
      });
      return;
    }
    if (!mounted || generation != _listGeneration) return;
    setState(() {
      if (offset == 0) _shots.clear();
      final listed = {for (final shot in _shots) shot.id};
      _shots.addAll(page.where((shot) => listed.add(shot.id)));
      if (offset == 0 || page.isNotEmpty) _offset = offset + limit;
      _exhausted = page.isEmpty;
      _loading = false;
      _error = null;
    });
    _syncDetail();
    if (page.isNotEmpty && page.length < limit) await _loadMore();
  }

  void _syncDetail() {
    final id = _detailId;
    final queryChanged = _queryChanged;
    _queryChanged = false;
    if (_choosingReference || _reference != null) return;
    if (id != null && (!queryChanged || _shots.any((shot) => shot.id == id))) {
      return;
    }
    if (_shots.isNotEmpty) {
      unawaited(_loadDetail(_shots.first));
      return;
    }
    _finishReview();
    setState(() {
      _confirmingDelete = false;
      _detailId = null;
      _showDetail(null);
    });
  }

  Future<void> _loadDetail(domain.ShotRecord listed) async {
    final storage = widget.storage;
    if (storage == null) return;
    final id = listed.id;
    _compareRequest++;
    _finishReview();
    setState(() {
      _detailId = id;
      _confirmingDelete = false;
      _actionError = null;
    });
    try {
      final full = await storage.getShot(id);
      if (!mounted || _detailId != id) return;
      setState(() => _showDetail(full ?? listed));
    } catch (_) {
      if (mounted && _detailId == id) setState(() => _showDetail(listed));
    }
  }

  Future<void> _refreshDetail() async {
    final id = _detail?.id;
    if (id == null || id != _detailId) return;
    try {
      final full = await widget.storage?.getShot(id);
      if (!mounted || full == null || _detail?.id != id || _review != null) {
        return;
      }
      setState(() => _detail = full);
    } catch (_) {
      return;
    }
  }

  Future<void> _openComparison(String shotId) async {
    final storage = widget.storage;
    if (storage == null) return;
    _detailId = shotId;
    domain.ShotRecord? shot;
    try {
      shot = await storage.getShot(shotId);
    } catch (_) {
      shot = null;
    }
    if (!mounted || _detailId != shotId) return;
    if (shot == null) {
      _detailId = null;
      _syncDetail();
      return;
    }
    setState(() => _showDetail(shot));
    await _startComparison();
  }

  Future<void> _startComparison() async {
    final storage = widget.storage;
    final shot = _detail;
    if (storage == null || shot == null || shot.id != _detailId) return;
    final request = ++_compareRequest;
    setState(() => _actionError = null);
    try {
      final previous = await previousShotWithSameRecipe(storage, shot);
      final full = previous == null ? null : await storage.getShot(previous.id);
      if (!mounted || request != _compareRequest) return;
      setState(() {
        _reference = full;
        _choosingReference = full == null;
      });
    } catch (_) {
      _reportComparisonFailure(request);
    }
  }

  Future<void> _compareWith(domain.ShotRecord listed) async {
    final storage = widget.storage;
    if (storage == null || listed.id == _detailId) return;
    final request = ++_compareRequest;
    try {
      final full = await storage.getShot(listed.id);
      if (!mounted || request != _compareRequest) return;
      if (full == null) return _reportComparisonFailure(request);
      setState(() {
        _reference = full;
        _choosingReference = false;
        _actionError = null;
      });
    } catch (_) {
      _reportComparisonFailure(request);
    }
  }

  void _reportComparisonFailure(int request) {
    if (!mounted || request != _compareRequest) return;
    setState(() => _actionError = 'Could not open that shot. Try again.');
  }

  void _chooseReference() => setState(() {
    _compareRequest++;
    _reference = null;
    _choosingReference = true;
  });

  void _closeComparison() => setState(() {
    _compareRequest++;
    _reference = null;
    _choosingReference = false;
    _actionError = null;
  });

  void _showDetail(domain.ShotRecord? shot) {
    _detail = shot;
    _curves?.dispose();
    _curves = shot == null
        ? null
        : CurveSamples.fromMeasurements(
            shot.measurements,
            weightTarget: shot.workflow.context?.targetYield ?? 0,
          );
  }

  bool get _detailIsCurrent {
    final shot = _detail;
    return shot != null && shot.id == _detailId && shot.id != _savingId;
  }

  void _startReview() {
    final shot = _detail;
    final editor = widget.editor;
    if (shot == null || editor == null || !_detailIsCurrent) return;
    setState(() {
      _actionError = null;
      _review = ShotReviewSession.stored(record: shot, editor: editor);
    });
  }

  void _finishReview() {
    final session = _review;
    if (session == null) return;
    _review = null;
    _editingText = null;
    _savingId = session.shotId;
    final onNotSaved = widget.onEditNotSaved;
    unawaited(
      session.finish().then((saved) {
        if (!saved) onNotSaved?.call();
        if (!mounted) return;
        _adopt(session.record);
        unawaited(_reload());
      }),
    );
  }

  void _adopt(domain.ShotRecord? record) {
    if (record == null) return;
    final index = _shots.indexWhere((shot) => shot.id == record.id);
    setState(() {
      if (_savingId == record.id) _savingId = null;
      if (index >= 0) _shots[index] = record.copyWith(measurements: const []);
      if (_detail?.id == record.id) _detail = record;
    });
  }

  Future<void> _delete() async {
    final shot = _detail;
    final editor = widget.editor;
    if (shot == null || editor == null || _deleting) return;
    setState(() {
      _deleting = true;
      _actionError = null;
    });
    try {
      await editor.delete(shot.id);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _confirmingDelete = false;
        _actionError = 'Could not delete this shot. Try again.';
      });
      return;
    }
    if (!mounted) return;
    _removeFromList(shot.id);
  }

  void _removeFromList(String id) {
    final index = _shots.indexWhere((shot) => shot.id == id);
    setState(() {
      _deleting = false;
      _confirmingDelete = false;
      if (index >= 0) _shots.removeAt(index);
      if (_detail?.id == id) {
        _showDetail(null);
        _detailId = null;
      }
    });
    if (_detailId == null && _shots.isNotEmpty) {
      unawaited(_loadDetail(_shots[index.clamp(0, _shots.length - 1)]));
    }
    unawaited(_reload());
  }

  void _repeat(domain.ShotRecord shot) {
    final workflow = shot.workflow;
    widget.workflowController.updateWorkflow(
      profile: workflow.profile,
      context: workflow.context,
    );
    widget.onRepeated(workflow.profile.title);
  }

  @override
  Widget build(BuildContext context) {
    final review = _review;
    final editingText = _editingText;
    if (review != null && editingText != null) {
      return ReviewTextEditor(
        field: editingText,
        session: review,
        onClose: () => setState(() => _editingText = null),
      );
    }
    final shot = _detail;
    final reference = _reference;
    if (shot != null && reference != null) {
      return ShotCompareView(
        shot: shot,
        reference: reference,
        now: widget.now,
        onBack: _closeComparison,
        onChange: _chooseReference,
      );
    }
    return DialPanelScaffold(
      key: const Key('shot-history-panel'),
      title: _choosingReference ? 'Compare with' : 'Shot history',
      onBack: _choosingReference ? _closeComparison : widget.onBack,
      child: widget.storage == null
          ? _message('Shot history is not available.')
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 340, child: _buildBrowser()),
                const SizedBox(width: 27),
                Expanded(child: _buildDetail()),
              ],
            ),
    );
  }

  Widget _message(String text) {
    final theme = DialThemeScope.of(context);
    return Center(
      child: Text(text, style: TextStyle(color: theme.muted, fontSize: 17)),
    );
  }

  Widget _buildBrowser() {
    final workflow = widget.workflowController.currentWorkflow;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialTextField(
          key: const Key('shot-search'),
          controller: _search,
          hint: 'Search shots',
          icon: LucideIcons.search,
          onChanged: _onSearchChanged,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final filter in ShotFilter.values)
              if (filter != ShotFilter.coffee || hasCoffee(workflow))
                DialChoicePill(
                  key: Key('shot-filter-${filter.name}'),
                  label: filter.label,
                  selected: _filter == filter,
                  onTap: () => _chooseFilter(filter),
                ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(child: _buildList()),
      ],
    );
  }

  Widget _buildList() {
    final theme = DialThemeScope.of(context);
    if (_shots.isEmpty) {
      if (_loading) {
        return Center(child: CircularProgressIndicator(color: theme.mark));
      }
      return _message(
        _error ?? (_query == everyShot ? 'No shots yet.' : 'No shots match.'),
      );
    }
    return ListView.builder(
      key: const Key('shot-history-list'),
      controller: _scroll,
      itemCount: _shots.length + (_exhausted ? 0 : 1),
      itemBuilder: (context, index) {
        if (index >= _shots.length) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: theme.mark,
              ),
            ),
          );
        }
        final shot = _shots[index];
        final selected = shot.id == _detailId;
        final rating = shot.annotations?.enjoyment;
        final grams = shot.annotations?.actualYield;
        return DialSelectableTile(
          title: shot.workflow.profile.title,
          subtitle: [
            _when(shot),
            if (grams != null && grams > 0) '${formatGrams(grams)} g',
          ].join(' · '),
          selected: selected,
          trailing: rating == null
              ? Icon(
                  LucideIcons.chevronRight,
                  color: selected ? theme.accentInk : theme.muted,
                )
              : Text(
                  formatRating(rating),
                  style: TextStyle(
                    color: selected ? theme.accentInk : theme.foreground,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    fontFeatures: tabularFigures,
                  ),
                ),
          onTap: () =>
              _choosingReference ? _compareWith(shot) : _loadDetail(shot),
        );
      },
    );
  }

  Widget _buildDetail() {
    final shot = _detail;
    if (shot == null) return _message('Choose a shot to see the details.');
    if (_choosingReference) return _buildReferencePrompt(shot);
    final review = _review;
    if (review != null) return _buildReview(shot, review);
    return _confirmingDelete ? _buildDeletePrompt(shot) : _buildShot(shot);
  }

  Widget _buildTitle(
    domain.ShotRecord shot, {
    List<Widget> actions = const [],
  }) {
    final theme = DialThemeScope.of(context);
    return SizedBox(
      height: 50,
      child: Row(
        children: [
          Expanded(
            child: Text(
              shot.workflow.profile.title,
              key: const Key('shot-detail-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.foreground,
                fontSize: 27,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.95,
              ),
            ),
          ),
          for (final action in actions) ...[const SizedBox(width: 10), action],
        ],
      ),
    );
  }

  Widget _buildReview(domain.ShotRecord shot, ShotReviewSession review) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTitle(
          shot,
          actions: [
            DialPillButton(
              key: const Key('shot-edit-done'),
              label: 'Done',
              height: 50,
              onPressed: () => setState(_finishReview),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Expanded(
          child: ShotReviewPanel(
            session: review,
            onEditText: (field) => setState(() => _editingText = field),
            onUseGrind: widget.onUseGrind,
          ),
        ),
      ],
    );
  }

  String _when(domain.ShotRecord shot) => formatRelativeDay(
    shot.timestamp,
    widget.now,
    use24Hour: use24HourClock(context),
  );

  Widget _buildReferencePrompt(domain.ShotRecord shot) {
    final theme = DialThemeScope.of(context);
    return Column(
      key: const Key('shot-compare-prompt'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        const DialSectionTitle('Choose the other shot'),
        const SizedBox(height: 12),
        Text(
          'Comparing ${shot.workflow.profile.title}\n${_when(shot)}',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.foreground, fontSize: 18, height: 1.4),
        ),
        const SizedBox(height: 12),
        Text(
          _actionError ?? 'Tap a shot in the list to compare it.',
          style: TextStyle(color: theme.muted, fontSize: 16),
        ),
        const SizedBox(height: 24),
        DialPillButton(
          key: const Key('shot-compare-cancel'),
          label: 'Cancel',
          onPressed: _closeComparison,
        ),
      ],
    );
  }

  Widget _buildDeletePrompt(domain.ShotRecord shot) {
    final theme = DialThemeScope.of(context);
    return Column(
      key: const Key('shot-delete-prompt'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        const DialSectionTitle('Delete this shot?'),
        const SizedBox(height: 12),
        Text(
          '${shot.workflow.profile.title}\n${_when(shot)}',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.foreground, fontSize: 18, height: 1.4),
        ),
        const SizedBox(height: 12),
        Text(
          'Its curve, rating and notes are removed. This cannot be undone.',
          style: TextStyle(color: theme.muted, fontSize: 16),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            DialPillButton(
              key: const Key('shot-delete-cancel'),
              label: 'Keep shot',
              onPressed: () => setState(() => _confirmingDelete = false),
            ),
            const SizedBox(width: 14),
            DialPillButton(
              key: const Key('shot-delete-confirm'),
              label: 'Delete shot',
              icon: LucideIcons.trash2,
              gradient: theme.stopGradient,
              ink: Colors.white,
              onPressed: _deleting ? null : _delete,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildShot(domain.ShotRecord shot) {
    final theme = DialThemeScope.of(context);
    final figures = ShotFigures.of(shot);
    final rating = figures.rating;
    final notes = shot.annotations?.espressoNotes ?? '';
    final error = _actionError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTitle(
          shot,
          actions: [
            if (widget.editor != null && _detailIsCurrent) ...[
              DialRoundButton(
                key: const Key('shot-edit'),
                icon: LucideIcons.pencil,
                tooltip: 'Edit shot',
                onPressed: _startReview,
              ),
              DialRoundButton(
                key: const Key('shot-delete'),
                icon: LucideIcons.trash2,
                tooltip: 'Delete shot',
                onPressed: () => setState(() {
                  _confirmingDelete = true;
                  _actionError = null;
                }),
              ),
            ],
          ],
        ),
        Text(
          error ??
              '${_when(shot)}  ·  ${workflowTemperature(shot.workflow).round()}°C',
          key: const Key('shot-detail-subtitle'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.muted, fontSize: 15),
        ),
        const SizedBox(height: 12),
        Expanded(child: _buildChart(shot)),
        const SizedBox(height: 10),
        Row(
          children: [
            ShotFigure(label: 'Time', value: formatSeconds(figures.seconds)),
            ShotFigure(label: 'Dose', value: formatWeight(figures.dose)),
            ShotFigure(label: 'Yield', value: formatWeight(figures.yieldGrams)),
            ShotFigure(
              label: 'Rating',
              value: rating == null ? '-' : '${formatRating(rating)}/10',
            ),
          ],
        ),
        if (notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              notes,
              key: const Key('shot-detail-notes'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.muted, fontSize: 15),
            ),
          ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            DialPillButton(
              key: const Key('shot-compare-open'),
              label: 'Compare',
              fontSize: 17,
              onPressed: _detailIsCurrent ? _startComparison : null,
            ),
            DialPillButton(
              key: const Key('shot-repeat'),
              label: 'Repeat this shot',
              fontSize: 17,
              icon: LucideIcons.refreshCw,
              gradient: [theme.accent, theme.accent],
              ink: theme.accentInk,
              onPressed: () => _repeat(shot),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildChart(domain.ShotRecord shot) {
    final curves = _curves;
    if (curves == null || curves.isEmpty) {
      return _message('No curve was recorded for this shot.');
    }
    return ShotCurvesChart(
      key: const Key('shot-detail-chart'),
      samples: curves,
      strips: espressoStrips(hasWeight: curves.hasWeight),
      semanticsLabel: 'Shot chart for ${shot.workflow.profile.title}',
    );
  }
}
