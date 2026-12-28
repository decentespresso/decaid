import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reaprime/src/controllers/feedback_controller.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/localization/translation_catalog.dart';
import 'package:reaprime/src/models/feedback/feedback_request.dart';
import 'package:reaprime/src/services/feedback_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Future<void> showTranslationReportDialog(
  BuildContext context, {
  required String shownText,
  required FeedbackService service,
}) async {
  final localeName = context.l10n.localeName;
  final catalog = await TranslationCatalog.load(rootBundle, localeName);
  if (!context.mounted) return;
  await showShadDialog<void>(
    context: context,
    builder: (_) => TranslationReportDialog(
      localeName: localeName,
      shownText: shownText,
      entry: catalog.find(shownText),
      service: service,
    ),
  );
}

FeedbackRequest translationFeedbackRequest({
  required String localeName,
  required String current,
  required String suggestion,
  TranslationEntry? entry,
}) => FeedbackRequest(
  type: FeedbackType.translation,
  includeLogs: false,
  includeSystemInfo: false,
  description: [
    '$localeName: ${entry?.english ?? current}'.replaceAll('\n', ' '),
    '',
    '- Key: ${entry?.keys.join(', ') ?? 'not in the translation catalog'}',
    if (entry != null) '- English: ${entry.english}',
    '- Current: $current',
    '- Suggested: $suggestion',
  ].join('\n'),
);

class TranslationReportDialog extends StatefulWidget {
  const TranslationReportDialog({
    super.key,
    required this.localeName,
    required this.shownText,
    required this.entry,
    required this.service,
  });

  final String localeName;
  final String shownText;
  final TranslationEntry? entry;
  final FeedbackService service;

  @override
  State<TranslationReportDialog> createState() =>
      _TranslationReportDialogState();
}

class _TranslationReportDialogState extends State<TranslationReportDialog> {
  late final _current = widget.entry?.current ?? widget.shownText;
  late final _suggestion = TextEditingController(text: _current);
  late final _controller = FeedbackController(service: widget.service);
  String? _problem;

  @override
  void dispose() {
    _controller.dispose();
    _suggestion.dispose();
    super.dispose();
  }

  List<String> get _placeholders => widget.entry == null
      ? const []
      : TranslationCatalog.placeholders(_current);

  Future<void> _submit() async {
    final l10n = context.l10n;
    final suggestion = _suggestion.text.trim();
    final keepsPlaceholders = _placeholders.every(suggestion.contains);
    setState(() {
      _problem = suggestion.isEmpty || suggestion == _current.trim()
          ? l10n.enterADifferentTranslation
          : keepsPlaceholders
          ? null
          : l10n.keepThesePartsUnchanged(_placeholders.join(' '));
    });
    if (_problem != null) return;
    await _controller.submitFeedback(
      translationFeedbackRequest(
        localeName: widget.localeName,
        current: _current,
        suggestion: suggestion,
        entry: widget.entry,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final l10n = context.l10n;
      final sent = _controller.state == FeedbackState.success;
      return ShadDialog(
        title: Text(sent ? l10n.feedbackSubmitted : l10n.suggestATranslation),
        description: sent ? null : Text(l10n.suggestATranslationNotice),
        actions: [
          if (!sent)
            ShadButton.outline(
              onPressed: _controller.isSubmitting
                  ? null
                  : () => Navigator.of(context).pop(),
              child: Text(l10n.cancel),
            ),
          ShadButton(
            onPressed: _controller.isSubmitting
                ? null
                : sent
                ? () => Navigator.of(context).pop()
                : _submit,
            child: _controller.isSubmitting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(sent ? l10n.done : l10n.submit),
          ),
        ],
        child: sent ? _buildSent(context) : _buildForm(context),
      );
    },
  );

  Widget _buildSent(BuildContext context) {
    final result = _controller.lastResult!;
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.issue(result.issueNumber ?? '--')),
        if (result.warning case final warning?) Text(l10n.message(warning)),
      ],
    );
  }

  Widget _buildForm(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final error = _controller.state == FeedbackState.error
        ? _controller.lastResult?.errorMessage
        : null;
    final problem = _problem ?? (error == null ? null : l10n.message(error));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        if (widget.entry case final entry?) ...[
          Text(l10n.englishText, style: theme.textTheme.labelMedium),
          Text(entry.english),
          const SizedBox(height: 8),
        ],
        Text(l10n.currentTranslation, style: theme.textTheme.labelMedium),
        Text(_current),
        const SizedBox(height: 8),
        Text(l10n.betterTranslation, style: theme.textTheme.labelMedium),
        ShadInput(
          controller: _suggestion,
          autofocus: true,
          minLines: 1,
          maxLines: 5,
          enabled: !_controller.isSubmitting,
        ),
        if (_placeholders.isNotEmpty)
          Text(
            l10n.keepThesePartsUnchanged(_placeholders.join(' ')),
            style: theme.textTheme.bodySmall,
          ),
        if (problem != null)
          Text(problem, style: TextStyle(color: theme.colorScheme.error)),
      ],
    );
  }
}
