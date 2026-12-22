import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/controllers/shot_editor.dart';
import 'package:reaprime/src/controllers/shot_review_session.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/home/editor_controls.dart';

const double shotReviewPanelWidth = 490;
const int _ratingMax = 10;
const double _doseStep = 0.1;
const double _doseMin = 1;
const double _doseMax = 60;
const double _defaultDose = 18;
const double _defaultGrindStep = 0.1;
const List<String> tasteWords = [
  'Sour',
  'Bitter',
  'Balanced',
  'Sweet',
  'Fast',
  'Slow',
  'Channelled',
];

enum ReviewTextField { notes, grind }

bool hasNoteWord(String notes, String word) => notes
    .split('\n')
    .any((line) => line.split(',').any((part) => part.trim() == word));

String addNoteWord(String notes, String word) {
  if (notes.trim().isEmpty) return word;
  return notes.endsWith('\n') ? '$notes$word' : '${notes.trimRight()}, $word';
}

String removeNoteWord(String notes, String word) {
  final lines = notes.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final parts = lines[i].split(',');
    final index = parts.indexWhere((part) => part.trim() == word);
    if (index < 0) continue;
    parts.removeAt(index);
    if (parts.isEmpty) {
      lines.removeAt(i);
    } else {
      lines[i] = index == 0 ? parts.join(',').trimLeft() : parts.join(',');
    }
    return lines.join('\n');
  }
  return notes;
}

String? stepGrind(String? current, int direction, Grinder? grinder) {
  final presets = grinder?.settingValues;
  if (grinder?.settingType == GrinderSettingType.preset &&
      presets != null &&
      presets.isNotEmpty) {
    final index = current == null ? -1 : presets.indexOf(current);
    if (index < 0) return direction > 0 ? presets.first : null;
    final next = index + direction;
    return next < 0 || next >= presets.length ? null : presets[next];
  }
  final text = current?.trim() ?? '';
  final value = text.isEmpty ? 0.0 : double.tryParse(text);
  if (value == null || !value.isFinite) return null;
  final configured = grinder?.settingSmallStep;
  final step = configured != null && configured > 0
      ? configured
      : _defaultGrindStep;
  final next = value + step * direction;
  if (next < -1e-9) return null;
  final decimals = _decimals(text) > _decimals('$step')
      ? _decimals(text)
      : _decimals('$step');
  return next.abs().toStringAsFixed(decimals);
}

int _decimals(String number) {
  final dot = number.indexOf('.');
  if (dot < 0) return 0;
  final digits = number.substring(dot + 1);
  return digits == '0' ? 0 : digits.length.clamp(0, 6);
}

class ShotReviewPanel extends StatefulWidget {
  final ShotReviewSession session;
  final ValueChanged<ReviewTextField> onEditText;
  final ValueChanged<String>? onUseGrind;

  const ShotReviewPanel({
    super.key,
    required this.session,
    required this.onEditText,
    this.onUseGrind,
  });

  @override
  State<ShotReviewPanel> createState() => _ShotReviewPanelState();
}

class _ShotReviewPanelState extends State<ShotReviewPanel> {
  Grinder? _grinder;
  String? _grinderId;
  String? _usedGrind;

  ShotReviewSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _session.addListener(_loadGrinder);
    _loadGrinder();
  }

  @override
  void didUpdateWidget(ShotReviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.session, widget.session)) return;
    oldWidget.session.removeListener(_loadGrinder);
    _session.addListener(_loadGrinder);
    _usedGrind = null;
    _loadGrinder();
  }

  @override
  void dispose() {
    _session.removeListener(_loadGrinder);
    super.dispose();
  }

  void _loadGrinder() {
    final id = _session.grinderId;
    if (id == _grinderId) return;
    _grinderId = id;
    _grinder = null;
    final grinders = _session.editor.persistence.grinderStorageService;
    if (id == null || grinders == null) return;
    unawaited(
      grinders
          .getGrinderById(id)
          .then<void>((grinder) {
            if (mounted && _grinderId == id) {
              setState(() => _grinder = grinder);
            }
          })
          .catchError((Object _) {}),
    );
  }

  void _rate(int value) => _session.edit(
    _session.enjoyment == value
        ? const ShotEdit(clearEnjoyment: true)
        : ShotEdit(enjoyment: value.toDouble()),
  );

  void _toggleWord(String word) {
    final notes = _session.notes;
    _session.edit(
      ShotEdit(
        espressoNotes: hasNoteWord(notes, word)
            ? removeNoteWord(notes, word)
            : addNoteWord(notes, word),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      key: const Key('shot-review'),
      listenable: _session,
      builder: (context, _) {
        final enabled = _session.acceptsEdits;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _RatingHeader(enjoyment: _session.enjoyment),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var value = 1; value <= _ratingMax; value++)
                  Expanded(
                    child: _RatingSegment(
                      value: value,
                      filled: value <= (_session.enjoyment ?? 0),
                      onTap: enabled ? () => _rate(value) : null,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            _buildDose(enabled),
            _buildGrind(enabled),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final word in tasteWords)
                  _WordChip(
                    word: word,
                    selected: hasNoteWord(_session.notes, word),
                    onTap: enabled ? () => _toggleWord(word) : null,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _NoteButton(
              notes: _session.notes,
              onTap: enabled
                  ? () => widget.onEditText(ReviewTextField.notes)
                  : null,
            ),
            const Spacer(),
            SizedBox(height: 50, child: _buildFooter()),
          ],
        );
      },
    );
  }

  Widget _buildDose(bool enabled) {
    final dose = _session.dose;
    void move(double delta) {
      final next = dose == null
          ? _defaultDose
          : (((dose + delta) * 10).round() / 10).clamp(_doseMin, _doseMax);
      _session.edit(ShotEdit(actualDoseWeight: next));
    }

    return EditorStepRow(
      id: 'review-dose',
      label: 'Dose',
      height: 54,
      value: dose == null ? '-' : '${dose.toStringAsFixed(1)} g',
      onDecrease: enabled && (dose ?? _defaultDose) > _doseMin
          ? () => move(-_doseStep)
          : null,
      onIncrease: enabled && (dose ?? _defaultDose) < _doseMax
          ? () => move(_doseStep)
          : null,
    );
  }

  Widget _buildGrind(bool enabled) {
    final grind = _session.grinderSetting;
    VoidCallback? stepper(int direction) {
      final next = enabled ? stepGrind(grind, direction, _grinder) : null;
      return next == null
          ? null
          : () => _session.edit(ShotEdit(grinderSetting: next));
    }

    return EditorStepRow(
      id: 'review-grind',
      label: 'Grind',
      height: 54,
      value: grind == null || grind.isEmpty ? '-' : grind,
      onDecrease: stepper(-1),
      onIncrease: stepper(1),
      onTapValue: enabled
          ? () => widget.onEditText(ReviewTextField.grind)
          : null,
    );
  }

  Widget _buildFooter() {
    final grind = _session.grinderSetting;
    final onUseGrind = widget.onUseGrind;
    return Row(
      children: [
        Expanded(child: _SaveStatus(session: _session)),
        if (onUseGrind != null &&
            _session.grindChanged &&
            grind != null &&
            grind != _usedGrind)
          DialPillButton(
            key: const Key('review-use-grind'),
            label: 'Use for next shot',
            height: 50,
            fontSize: 16,
            onPressed: () {
              onUseGrind(grind);
              setState(() => _usedGrind = grind);
            },
          ),
      ],
    );
  }
}

class _RatingHeader extends StatelessWidget {
  final double? enjoyment;

  const _RatingHeader({required this.enjoyment});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final rating = enjoyment;
    return Row(
      children: [
        Expanded(
          child: Text(
            'How was it?',
            style: TextStyle(
              color: theme.foreground,
              fontSize: 18,
              height: 1.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Text(
          rating == null ? 'Not rated' : '${formatRating(rating)} / 10',
          key: const Key('review-rating'),
          style: TextStyle(
            color: theme.muted,
            fontSize: 16,
            fontFeatures: tabularFigures,
          ),
        ),
      ],
    );
  }
}

String formatRating(double rating) => rating == rating.roundToDouble()
    ? '${rating.round()}'
    : rating.toStringAsFixed(1);

class _RatingSegment extends StatelessWidget {
  final int value;
  final bool filled;
  final VoidCallback? onTap;

  const _RatingSegment({
    required this.value,
    required this.filled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      selected: filled,
      label: 'Rate $value out of $_ratingMax',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: Key('review-rate-$value'),
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            height: 48,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: filled ? theme.accent : theme.soft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.border),
            ),
            child: Text(
              '$value',
              style: TextStyle(
                color: filled ? theme.accentInk : theme.foreground,
                fontSize: 18,
                fontWeight: FontWeight.w600,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WordChip extends StatelessWidget {
  final String word;
  final bool selected;
  final VoidCallback? onTap;

  const _WordChip({
    required this.word,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? theme.accent : theme.soft,
        shape: StadiumBorder(side: BorderSide(color: theme.border)),
        child: InkWell(
          key: Key('review-word-${word.toLowerCase()}'),
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Center(
              widthFactor: 1,
              child: Text(
                word,
                style: TextStyle(
                  color: selected ? theme.accentInk : theme.foreground,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoteButton extends StatelessWidget {
  final String notes;
  final VoidCallback? onTap;

  const _NoteButton({required this.notes, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final empty = notes.trim().isEmpty;
    return Material(
      color: theme.soft,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: const Key('review-note'),
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  empty ? 'Add a note...' : notes.replaceAll('\n', ' '),
                  key: const Key('review-note-text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: empty ? theme.muted : theme.foreground,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(LucideIcons.pencil, size: 18, color: theme.muted),
            ],
          ),
        ),
      ),
    );
  }
}

class _SaveStatus extends StatelessWidget {
  final ShotReviewSession session;

  const _SaveStatus({required this.session});

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    if (session.status == ShotReviewStatus.failed) {
      return Align(
        alignment: Alignment.centerLeft,
        child: DialPillButton(
          key: const Key('review-retry'),
          label: 'Not saved. Retry',
          icon: LucideIcons.triangleAlert,
          height: 50,
          fontSize: 16,
          onPressed: session.retry,
        ),
      );
    }
    return Text(
      switch (session.status) {
        ShotReviewStatus.saving => 'Saving',
        ShotReviewStatus.saved => 'Saved',
        ShotReviewStatus.notStored => 'This shot was not saved',
        ShotReviewStatus.idle || ShotReviewStatus.failed => '',
      },
      key: const Key('review-status'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: theme.muted, fontSize: 16),
    );
  }
}

class ReviewTextEditor extends StatefulWidget {
  final ReviewTextField field;
  final ShotReviewSession session;
  final VoidCallback onClose;

  const ReviewTextEditor({
    super.key,
    required this.field,
    required this.session,
    required this.onClose,
  });

  @override
  State<ReviewTextEditor> createState() => _ReviewTextEditorState();
}

class _ReviewTextEditorState extends State<ReviewTextEditor> {
  late final TextEditingController _text = TextEditingController(
    text: _isNotes ? widget.session.notes : widget.session.grinderSetting ?? '',
  );

  bool get _isNotes => widget.field == ReviewTextField.notes;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    if (_isNotes) {
      widget.session.edit(ShotEdit(espressoNotes: text));
    } else if (text.trim().isNotEmpty) {
      widget.session.edit(ShotEdit(grinderSetting: text.trim()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = DialThemeScope.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: theme.border),
    );
    return DialPanelScaffold(
      key: const Key('review-text-editor'),
      title: _isNotes ? 'Shot notes' : 'Grind setting',
      onBack: widget.onClose,
      trailing: DialPillButton(
        key: const Key('review-text-done'),
        label: 'Done',
        gradient: [theme.accent, theme.accent],
        ink: theme.accentInk,
        onPressed: widget.onClose,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: TextField(
          key: const Key('review-text-field'),
          controller: _text,
          autofocus: true,
          minLines: _isNotes ? 4 : 1,
          maxLines: _isNotes ? 4 : 1,
          textCapitalization: _isNotes
              ? TextCapitalization.sentences
              : TextCapitalization.none,
          onChanged: _onChanged,
          onSubmitted: _isNotes ? null : (_) => widget.onClose(),
          style: TextStyle(color: theme.foreground, fontSize: 18, height: 1.3),
          decoration: InputDecoration(
            hintText: _isNotes ? 'How did it taste?' : 'For example 2.4',
            hintStyle: TextStyle(color: theme.muted),
            filled: true,
            fillColor: theme.soft,
            border: border,
            enabledBorder: border,
          ),
        ),
      ),
    );
  }
}

class ShotFigure extends StatelessWidget {
  final String label;
  final String value;

  const ShotFigure({super.key, required this.label, required this.value});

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
