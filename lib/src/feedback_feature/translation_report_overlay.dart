import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:reaprime/src/localization/l10n.dart';

class TranslationReportOverlay extends StatefulWidget {
  const TranslationReportOverlay({
    super.key,
    required this.enabled,
    required this.onTextPicked,
    required this.child,
  });

  final bool enabled;
  final Future<bool> Function(String text) onTextPicked;
  final Widget child;

  @override
  State<TranslationReportOverlay> createState() =>
      _TranslationReportOverlayState();
}

class _TranslationReportOverlayState extends State<TranslationReportOverlay> {
  final _childKey = GlobalKey();
  bool _picking = false;
  bool _missed = false;
  Offset? _buttonPosition;

  @override
  void didUpdateWidget(TranslationReportOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _picking = _missed = false;
  }

  Future<void> _pick(TapUpDetails details) async {
    final box = _childKey.currentContext!.findRenderObject()! as RenderBox;
    final text = visibleTextAt(box, details.globalPosition);
    setState(() => _picking = false);
    final reportable = text != null && await widget.onTextPicked(text);
    if (!mounted || reportable || !widget.enabled) return;
    setState(() => _missed = true);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final position =
        _buttonPosition ?? Offset(size.width * 0.7, padding.top + 8);
    return Stack(
      fit: StackFit.expand,
      children: [
        KeyedSubtree(key: _childKey, child: widget.child),
        if (_picking)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: _pick,
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.15)),
            ),
          ),
        if (_picking || _missed)
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(child: _buildHint(context)),
          ),
        if (widget.enabled && !_picking)
          Positioned(
            left: position.dx.clamp(0, size.width - _buttonSize),
            top: position.dy.clamp(0, size.height - _buttonSize),
            child: _buildButton(context, position),
          ),
      ],
    );
  }

  Widget _buildButton(BuildContext context, Offset position) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: context.l10n.suggestATranslation,
      child: GestureDetector(
        onPanUpdate: (details) =>
            setState(() => _buttonPosition = position + details.delta),
        onTap: () => setState(() {
          _picking = true;
          _missed = false;
        }),
        child: Material(
          color: colors.primary,
          elevation: 4,
          shape: const CircleBorder(),
          child: SizedBox.square(
            dimension: _buttonSize,
            child: Icon(Icons.flag_outlined, color: colors.onPrimary),
          ),
        ),
      ),
    );
  }

  Widget _buildHint(BuildContext context) {
    final l10n = context.l10n;
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _missed ? l10n.thatTextCantBeSelected : l10n.tapTheWrongText,
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _picking = _missed = false),
              child: Text(_missed ? l10n.close : l10n.cancel),
            ),
          ],
        ),
      ),
    );
  }
}

const _buttonSize = 48.0;

final _iconGlyphs = RegExp(
  r'[\u{E000}-\u{F8FF}\u{FFFC}\u{F0000}-\u{10FFFF}]',
  unicode: true,
);

String? visibleTextAt(RenderBox root, Offset globalPosition) {
  final result = BoxHitTestResult();
  root.hitTest(result, position: root.globalToLocal(globalPosition));
  for (final entry in result.path) {
    if (entry.target case final RenderBox target) {
      return _textWithin(target, globalPosition);
    }
  }
  return null;
}

String? _textWithin(RenderObject object, Offset globalPosition) {
  if (object is RenderParagraph) {
    final inside = object.size.contains(object.globalToLocal(globalPosition));
    final text = object.text
        .toPlainText(includeSemanticsLabels: false)
        .replaceAll(_iconGlyphs, '')
        .trim();
    return inside && text.isNotEmpty ? text : null;
  }
  String? found;
  object.visitChildrenForSemantics((child) {
    found ??= _textWithin(child, globalPosition);
  });
  return found;
}
