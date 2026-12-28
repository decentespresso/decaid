import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_controller.dart';
import '../onboarding_presentation.dart';

class OnboardingProgressHeader extends StatefulWidget {
  const OnboardingProgressHeader({
    super.key,
    required this.controller,
    this.showStepList = false,
  });

  static const Key progressKey = Key('onboarding-progress');

  static const double minTargetHeight = 48;

  static Key stepRowKey(String stepId) => ValueKey('onboarding-step-$stepId');

  final OnboardingController controller;
  final bool showStepList;

  @override
  State<OnboardingProgressHeader> createState() =>
      _OnboardingProgressHeaderState();
}

class _OnboardingProgressHeaderState extends State<OnboardingProgressHeader> {
  List<StreamSubscription<dynamic>> _subscriptions =
      const <StreamSubscription<dynamic>>[];

  @override
  void initState() {
    super.initState();
    _listen(widget.controller);
  }

  @override
  void didUpdateWidget(OnboardingProgressHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _cancelSubscriptions();
      _listen(widget.controller);
    }
  }

  @override
  void dispose() {
    _cancelSubscriptions();
    super.dispose();
  }

  void _listen(OnboardingController controller) {
    _subscriptions = [
      controller.currentStepStream.listen((_) => _refresh()),
      controller.stateStream.listen((_) => _refresh()),
    ];
  }

  void _cancelSubscriptions() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions = const <StreamSubscription<dynamic>>[];
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final controller = widget.controller;
    final steps = controller.activeSteps;
    if (steps.isEmpty) return const SizedBox.shrink();

    final index = steps.indexWhere(
      (step) => step.id == controller.currentStepId,
    );
    final label = index < 0
        ? context.l10n.steps(steps.length)
        : context.l10n.stepOf(index + 1, steps.length);
    final value = steps.length <= 1 || index < 0
        ? 0.0
        : index / (steps.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(label, style: theme.textTheme.muted),
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: ShadProgress(
            key: OnboardingProgressHeader.progressKey,
            value: value,
            minHeight: 8,
            semanticsLabel: context.l10n.setupProgress,
            semanticsValue: label,
          ),
        ),
        if (widget.showStepList)
          for (final step in steps)
            _StepRow(
              key: OnboardingProgressHeader.stepRowKey(step.id),
              controller: controller,
              step: step,
              isCurrent: step.id == controller.currentStepId,
            ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    super.key,
    required this.controller,
    required this.step,
    required this.isCurrent,
  });

  final OnboardingController controller;
  final OnboardingStep step;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final canJump = controller.canGoToStepId(step.id);
    final status = context.l10n.message(
      onboardingStepStatusLabel(controller.statusOf(step.id).name),
    );
    const padding = EdgeInsets.symmetric(horizontal: 8, vertical: 12);
    Widget label(Color? color) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(
          context.l10n.message(onboardingStepLabel(step.id)),
          style: theme.textTheme.small.copyWith(color: color),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              status,
              style: theme.textTheme.small.copyWith(
                color: theme.colorScheme.mutedForeground,
              ),
            ),
            if (isCurrent)
              Text(
                context.l10n.current,
                style: theme.textTheme.small.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
          ],
        ),
      ],
    );
    final row = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: OnboardingProgressHeader.minTargetHeight,
      ),
      child: canJump
          ? ShadButton.ghost(
              onPressed: () => controller.goToStepId(step.id),
              expands: true,
              height: 0,
              padding: padding,
              child: label(null),
            )
          : Padding(
              padding: padding,
              child: label(theme.colorScheme.foreground),
            ),
    );
    return canJump
        ? row
        : Semantics(container: true, enabled: false, child: row);
  }
}
