import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/models/data/taste_point.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/shot_review.dart'
    show formatRating;
import 'package:reaprime/src/tablet_ui/summary/taste_field.dart';
import 'package:reaprime/src/tablet_ui/summary/taste_motion.dart';
import 'package:reaprime/src/tablet_ui/summary/taste_swells.dart';

export 'package:reaprime/src/tablet_ui/summary/taste_field.dart' show PastTaste;

const double _dragSlop = 8;
const Size _labelSize = Size(104, 48);
const EdgeInsets _labelMargin = EdgeInsets.all(12);

enum _TasteEdge {
  strong('Strong', Alignment.topCenter, Offset(0, 0.75)),
  watery('Watery', Alignment.bottomCenter, Offset(0, -0.75)),
  sour('Sour', Alignment.centerLeft, Offset(-0.75, 0)),
  bitter('Bitter', Alignment.centerRight, Offset(0.75, 0));

  final String label;
  final Alignment alignment;
  final Offset unit;

  const _TasteEdge(this.label, this.alignment, this.unit);

  Rect within(Size size) => alignment.inscribe(
    _labelSize,
    _labelMargin.deflateRect(Offset.zero & size),
  );

  static _TasteEdge? at(Offset local, Size size) =>
      values.where((edge) => edge.within(size).contains(local)).firstOrNull;
}

TastePoint _tasteAt(Offset unit) =>
    TastePoint(balance: unit.dx, strength: unit.dy);

class TastePanel extends StatefulWidget {
  final ShotReviewSession session;
  final List<PastTaste> past;

  const TastePanel({super.key, required this.session, this.past = const []});

  @override
  State<TastePanel> createState() => _TastePanelState();
}

class _TastePanelState extends State<TastePanel> {
  final ValueNotifier<String?> _held = ValueNotifier(null);

  @override
  void dispose() {
    _held.dispose();
    super.dispose();
  }

  void _commit(TastePoint? taste) => widget.session.edit(
    taste == null ? const ShotEdit(clearTaste: true) : ShotEdit(taste: taste),
  );

  void _hold(TastePoint? taste) =>
      _held.value = taste == null ? null : _sentence(taste);

  static String _sentence(TastePoint taste) =>
      '${taste.description}. ${taste.advice}';

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final session = widget.session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 30,
            child: Text(
              'How did it taste?',
              style: TextStyle(
                color: theme.foreground,
                fontSize: 20,
                height: 1.2,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TasteMap(
              taste: session.taste,
              rating: session.enjoyment,
              past: widget.past,
              onHold: _hold,
              onCommit: session.acceptsEdits ? _commit : null,
            ),
          ),
          SizedBox(
            height: 42,
            child: RepaintBoundary(
              child: ValueListenableBuilder(
                valueListenable: _held,
                builder: (context, held, _) =>
                    _buildStatus(theme, held, session.taste),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatus(DialTheme theme, String? held, TastePoint? taste) {
    final sentence = held != null
        ? held[0].toUpperCase() + held.substring(1)
        : taste == null
        ? null
        : 'Logged: ${_sentence(taste)}';
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.bottomLeft,
      child: Text(
        sentence ?? 'Closer to an edge means more of it.',
        key: const Key('taste-status'),
        maxLines: 1,
        style: TextStyle(
          color: sentence == null ? theme.muted : theme.foreground,
          fontSize: 16,
        ),
      ),
    );
  }
}

class TasteMap extends StatefulWidget {
  final TastePoint? taste;
  final double? rating;
  final List<PastTaste> past;
  final ValueChanged<TastePoint?>? onHold;
  final ValueChanged<TastePoint?>? onCommit;

  const TasteMap({
    super.key,
    required this.taste,
    required this.rating,
    required this.past,
    this.onHold,
    required this.onCommit,
  });

  @override
  State<TasteMap> createState() => _TasteMapState();
}

class _TasteHold {
  final int pointer;
  final Offset start;
  final Offset grip;
  final bool onMarker;
  final _TasteEdge? edge;
  bool dragging;

  _TasteHold({
    required this.pointer,
    required this.start,
    required this.grip,
    required this.onMarker,
    required this.edge,
  }) : dragging = !onMarker && edge == null;
}

class _TasteMapState extends State<TasteMap>
    with SingleTickerProviderStateMixin {
  late final TasteMotion _motion = TasteMotion(this);
  final TasteLettering _lettering = TasteLettering();
  TasteSwells? _swells;
  DialTheme? _theme;
  _TasteHold? _hold;

  @override
  void initState() {
    super.initState();
    if (widget.taste case final taste?) _motion.glideTo(taste.asOffset);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.instant = MediaQuery.disableAnimationsOf(context);
    final theme = DialThemeScope.of(context);
    if (_theme?.finish != theme.finish) _lettering.clear();
    _theme = theme;
  }

  @override
  void didUpdateWidget(TasteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_hold != null) {
      if (widget.onCommit != null) return;
      _hold = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onHold?.call(null);
      });
      _rest(widget.taste);
    } else if (oldWidget.taste != widget.taste) {
      _rest(widget.taste);
    }
  }

  @override
  void dispose() {
    _hold = null;
    _motion.dispose();
    _lettering.clear();
    super.dispose();
  }

  void _rest(TastePoint? taste) {
    if (taste == null) {
      _motion.hide();
    } else {
      _motion.hold(false);
      _motion.glideTo(taste.asOffset);
    }
  }

  void _down(PointerDownEvent event, TasteFrame frame) {
    if (_hold != null) return;
    final local = event.localPosition;
    final marker = frame.place(_motion.position);
    final onMarker =
        widget.taste != null && (marker - local).distance <= tasteMarkerRadius;
    final edge = onMarker ? null : _TasteEdge.at(local, frame.size);
    setState(() {
      _hold = _TasteHold(
        pointer: event.pointer,
        start: local,
        grip: onMarker ? marker - local : Offset.zero,
        onMarker: onMarker,
        edge: edge,
      );
    });
    if (!onMarker) _motion.glideTo(edge?.unit ?? frame.unitAt(local));
    _motion.hold(true);
    _report();
  }

  void _move(PointerMoveEvent event, TasteFrame frame) {
    final hold = _hold;
    if (hold == null || hold.pointer != event.pointer) return;
    final unit = frame.unitAt(event.localPosition + hold.grip);
    if (hold.dragging) {
      _motion.follow(unit);
    } else if ((event.localPosition - hold.start).distance > _dragSlop) {
      hold.dragging = true;
      _motion.glideTo(unit);
    } else {
      return;
    }
    _report();
  }

  void _up(PointerUpEvent event) {
    final hold = _hold;
    if (hold == null || hold.pointer != event.pointer) return;
    final placed = _tasteAt(_motion.target);
    final clears =
        !hold.dragging &&
        (hold.onMarker || (hold.edge != null && placed == widget.taste));
    _release(clears ? null : placed);
    widget.onCommit?.call(clears ? null : placed);
  }

  void _cancel(PointerCancelEvent event) {
    if (_hold?.pointer == event.pointer) _release(widget.taste);
  }

  void _release(TastePoint? taste) {
    setState(() => _hold = null);
    _rest(taste);
    widget.onHold?.call(null);
  }

  void _report() => widget.onHold?.call(_tasteAt(_motion.target));

  void _toggle(_TasteEdge edge) {
    final taste = _tasteAt(edge.unit);
    widget.onCommit?.call(taste == widget.taste ? null : taste);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final frame = TasteFrame(constraints.biggest);
      final field = KeyedSubtree(
        key: const Key('taste-map'),
        child: _buildField(DialThemeScope.of(context), frame),
      );
      if (widget.onCommit == null) return field;
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => _down(event, frame),
        onPointerMove: (event) => _move(event, frame),
        onPointerUp: _up,
        onPointerCancel: _cancel,
        child: RawGestureDetector(
          gestures: {
            EagerGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                  EagerGestureRecognizer.new,
                  (_) {},
                ),
          },
          child: field,
        ),
      );
    },
  );

  Widget _buildField(DialTheme theme, TasteFrame frame) {
    final hasTaste = _hold != null || widget.taste != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            isComplex: true,
            painter: TasteSurfacePainter(theme: theme),
          ),
        ),
        if (!hasTaste) _buildPrompt(theme),
        RepaintBoundary(
          child: CustomPaint(
            willChange: true,
            painter: TasteFieldPainter(
              motion: _motion,
              theme: theme,
              past: widget.taste == null ? const [] : widget.past,
              swells: _swellsFor(frame.size),
              lettering: _lettering,
            ),
            child: hasTaste
                ? Flow(
                    delegate: TasteMarkerFlow(_motion),
                    children: [_buildMarker(theme)],
                  )
                : null,
          ),
        ),
        for (final edge in _TasteEdge.values)
          Positioned.fromRect(
            rect: edge.within(frame.size),
            child: Semantics(
              key: Key('taste-${edge.name}'),
              button: true,
              enabled: widget.onCommit != null,
              label: edge.label,
              onTap: widget.onCommit == null ? null : () => _toggle(edge),
              child: const MetaData(behavior: HitTestBehavior.opaque),
            ),
          ),
      ],
    );
  }

  TasteSwells _swellsFor(Size size) {
    final current = _swells;
    if (current != null && current.size == size) return current;
    return _swells = TasteSwells(size: size, cornerRadius: tasteCornerRadius);
  }

  Widget _buildPrompt(DialTheme theme) => Center(
    child: Column(
      key: const Key('taste-prompt'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Touch and drag',
          style: TextStyle(
            color: theme.foreground,
            fontSize: 19,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          'middle = just right',
          style: TextStyle(color: theme.muted, fontSize: 15),
        ),
      ],
    ),
  );

  Widget _buildMarker(DialTheme theme) {
    final rating = widget.rating;
    return DecoratedBox(
      key: const Key('taste-marker'),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: theme.foreground,
        border: Border.all(color: theme.backdrop.last, width: 4),
      ),
      child: Center(
        child: rating == null
            ? Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.backdrop.last,
                ),
              )
            : Text(
                formatRating(rating),
                style: TextStyle(
                  color: theme.backdrop.last,
                  fontSize: 23,
                  height: 1,
                  fontWeight: FontWeight.w700,
                ),
              ),
      ),
    );
  }
}
