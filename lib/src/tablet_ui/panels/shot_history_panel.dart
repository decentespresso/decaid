import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';

const int shotHistoryPageSize = 40;

Future<List<domain.ShotRecord>> loadShotPage(
  StorageService storage, {
  required int offset,
  int limit = shotHistoryPageSize,
}) {
  final Object store = storage;
  if (store is PaginatedShotMetaStorage) {
    return store.getShotsPaginatedMeta(limit: limit, offset: offset);
  }
  return storage.getShotsPaginated(limit: limit, offset: offset);
}

class ShotHistoryPanel extends StatefulWidget {
  final StorageService? storage;
  final WorkflowController workflowController;
  final DateTime now;
  final VoidCallback onBack;
  final ValueChanged<String> onRepeated;

  const ShotHistoryPanel({
    super.key,
    required this.storage,
    required this.workflowController,
    required this.now,
    required this.onBack,
    required this.onRepeated,
  });

  @override
  State<ShotHistoryPanel> createState() => _ShotHistoryPanelState();
}

class _ShotHistoryPanelState extends State<ShotHistoryPanel> {
  final ScrollController _scroll = ScrollController();
  final List<domain.ShotRecord> _shots = [];
  bool _loading = false;
  bool _exhausted = false;
  String? _error;
  int _selected = 0;
  domain.ShotRecord? _detail;
  String? _detailId;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadMore();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 400) _loadMore();
  }

  Future<void> _loadMore() async {
    final storage = widget.storage;
    if (storage == null || _loading || _exhausted) return;
    setState(() => _loading = true);
    try {
      final page = await loadShotPage(storage, offset: _shots.length);
      if (!mounted) return;
      setState(() {
        _shots.addAll(page);
        _exhausted = page.length < shotHistoryPageSize;
        _loading = false;
      });
      if (_detail == null && _shots.isNotEmpty) _loadDetail(0);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not read shot history.';
      });
    }
  }

  Future<void> _loadDetail(int index) async {
    final storage = widget.storage;
    if (storage == null || index >= _shots.length) return;
    final id = _shots[index].id;
    setState(() {
      _selected = index;
      _detailId = id;
    });
    try {
      final full = await storage.getShot(id);
      if (!mounted || _detailId != id) return;
      setState(() => _detail = full ?? _shots[index]);
    } catch (_) {
      if (mounted && _detailId == id) setState(() => _detail = _shots[index]);
    }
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
    return DialPanelScaffold(
      key: const Key('shot-history-panel'),
      title: 'Shot history',
      onBack: widget.onBack,
      child: widget.storage == null
          ? _message('Shot history is not available.')
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 340, child: _buildList()),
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

  Widget _buildList() {
    final theme = DialThemeScope.of(context);
    if (_shots.isEmpty) {
      if (_loading) {
        return Center(child: CircularProgressIndicator(color: theme.mark));
      }
      return _message(_error ?? 'No shots yet.');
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
        final selected = index == _selected;
        return DialSelectableTile(
          title: shot.workflow.profile.title,
          subtitle: formatRelativeDay(
            shot.timestamp,
            widget.now,
            use24Hour: use24HourClock(context),
          ),
          selected: selected,
          trailing: Icon(
            LucideIcons.chevronRight,
            color: selected ? theme.accentInk : theme.muted,
          ),
          onTap: () => _loadDetail(index),
        );
      },
    );
  }

  Widget _buildDetail() {
    final theme = DialThemeScope.of(context);
    final shot = _detail;
    if (shot == null) return _message('Choose a shot to see the details.');
    final annotations = shot.annotations;
    final duration = _duration(shot);
    final yieldGrams =
        annotations?.actualYield ??
        ShotAnnotations.finalScaleWeight(shot.measurements);
    final dose =
        annotations?.actualDoseWeight ??
        shot.workflow.context?.targetDoseWeight;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            shot.workflow.profile.title,
            key: const Key('shot-detail-title'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.foreground,
              fontSize: 27,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.95,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${formatRelativeDay(shot.timestamp, widget.now, use24Hour: use24HourClock(context))}  ·  ${workflowTemperature(shot.workflow).round()}°C',
            style: TextStyle(color: theme.muted, fontSize: 15),
          ),
          const SizedBox(height: 14),
          Container(
            height: 120,
            decoration: BoxDecoration(
              color: theme.soft,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: theme.border),
            ),
            padding: const EdgeInsets.all(12),
            child: shot.measurements.isEmpty
                ? Center(
                    child: Text(
                      'Loading curve...',
                      style: TextStyle(color: theme.muted),
                    ),
                  )
                : RepaintBoundary(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: _ShotCurvePainter(shot, theme),
                    ),
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _Figure(
                label: 'Time',
                value: duration == null
                    ? '-'
                    : '${(duration.inMilliseconds / 1000).toStringAsFixed(1)} s',
              ),
              _Figure(
                label: 'Dose',
                value: dose == null ? '-' : '${formatGrams(dose)} g',
              ),
              _Figure(
                label: 'Yield',
                value: yieldGrams == null
                    ? '-'
                    : '${formatGrams(yieldGrams)} g',
              ),
              _Figure(
                label: 'Rating',
                value: annotations?.enjoyment == null
                    ? '-'
                    : '${annotations!.enjoyment!.round()}',
              ),
            ],
          ),
          if ((annotations?.espressoNotes ?? shot.shotNotes)?.isNotEmpty ??
              false)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                annotations?.espressoNotes ?? shot.shotNotes!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.muted, fontSize: 15),
              ),
            ),
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerRight,
            child: DialPillButton(
              key: const Key('shot-repeat'),
              label: 'Repeat this shot',
              icon: LucideIcons.refreshCw,
              gradient: [theme.accent, theme.accent],
              ink: theme.accentInk,
              onPressed: () => _repeat(shot),
            ),
          ),
        ],
      ),
    );
  }

  Duration? _duration(domain.ShotRecord shot) {
    final measurements = shot.measurements;
    if (measurements.length < 2) return null;
    return measurements.last.machine.timestamp.difference(
      measurements.first.machine.timestamp,
    );
  }
}

class _Figure extends StatelessWidget {
  final String label;
  final String value;

  const _Figure({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.foreground,
              fontSize: 22,
              fontWeight: FontWeight.w600,
              fontFeatures: tabularFigures,
            ),
          ),
          Text(label, style: TextStyle(color: theme.muted, fontSize: 14)),
        ],
      ),
    );
  }
}

class _ShotCurvePainter extends CustomPainter {
  final domain.ShotRecord shot;
  final DialTheme theme;

  _ShotCurvePainter(this.shot, this.theme);

  @override
  void paint(Canvas canvas, Size size) {
    final measurements = shot.measurements;
    final start = measurements.first.machine.timestamp;
    final total = measurements.last.machine.timestamp
        .difference(start)
        .inMilliseconds
        .clamp(1, 1 << 30)
        .toDouble();
    final grid = Paint()
      ..color = theme.border
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    _drawSeries(
      canvas,
      size,
      start,
      total,
      12,
      theme.arc.first,
      (s) => s.machine.pressure,
    );
    _drawSeries(
      canvas,
      size,
      start,
      total,
      8,
      theme.active,
      (s) => s.machine.flow,
    );
    _drawSeries(
      canvas,
      size,
      start,
      total,
      60,
      theme.mark,
      (s) => s.scale?.weight ?? 0,
    );
  }

  void _drawSeries(
    Canvas canvas,
    Size size,
    DateTime start,
    double total,
    double maxValue,
    Color color,
    double Function(ShotSnapshot sample) read,
  ) {
    final path = Path();
    var first = true;
    for (final sample in shot.measurements) {
      final x =
          sample.machine.timestamp.difference(start).inMilliseconds /
          total *
          size.width;
      final y =
          size.height - (read(sample) / maxValue).clamp(0.0, 1.0) * size.height;
      if (first) {
        path.moveTo(x, y);
        first = false;
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = ui.StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_ShotCurvePainter oldDelegate) =>
      oldDelegate.shot.id != shot.id ||
      oldDelegate.theme.finish != theme.finish;
}
