import 'package:reaprime/src/localization/l10n.dart';
import 'package:flutter/material.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_controller.dart';
import '../onboarding_presentation.dart';
import '../widgets/guided_onboarding_shell.dart';
import '../widgets/onboarding_hero.dart';
import '../widgets/onboarding_progress_header.dart';

OnboardingStep createWelcomeStep() {
  return OnboardingStep(
    id: 'welcome',
    shouldShow: () async => true,
    builder: (controller) => _WelcomeStepView(
      controller: controller,
      visit: controller.currentVisit,
    ),
  );
}

class _WelcomeStepView extends StatelessWidget {
  const _WelcomeStepView({required this.controller, required this.visit});

  final OnboardingController controller;
  final StepVisit visit;

  Future<void> _advance() async {
    await controller.advance(visit: visit);
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final presentation = onboardingPresentationFor('welcome')!;
    final primaryLabel = context.l10n.message(presentation.primaryActionLabel!);

    return Scaffold(
      backgroundColor: theme.colorScheme.background,
      resizeToAvoidBottomInset: false,
      body: GuidedOnboardingShell(
        semanticsLabel: context.l10n.message(presentation.semanticsLabel!),
        header: OnboardingProgressHeader(controller: controller),
        reserveBackButtonSpace: controller.canGoBack,
        heroBuilder: (context, variant) =>
            OnboardingHero(variant: variant, art: presentation.art),
        title: context.l10n.message(presentation.title!),
        supportingCopy: [
          Text(
            context.l10n.message(presentation.body!),
            style: theme.textTheme.p,
          ),
          Text(
            context.l10n.message(presentation.support!),
            style: theme.textTheme.muted,
          ),
        ],
        primaryAction: AccessibleButton(
          label: primaryLabel,
          onTap: _advance,
          child: ShadButton(
            height: 0,
            onPressed: _advance,
            child: Text(primaryLabel),
          ),
        ),
      ),
    );
  }
}
