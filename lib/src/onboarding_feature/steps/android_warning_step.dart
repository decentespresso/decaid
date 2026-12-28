import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_scaffold.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../onboarding_controller.dart';

const int _fullExperienceSdk = 31;

OnboardingStep createAndroidWarningStep({
  required SettingsController settingsController,
  Future<int?> Function()? sdkVersionProvider,
}) {
  final provider = sdkVersionProvider ?? _defaultSdkVersion;
  return OnboardingStep(
    id: 'androidWarning',
    shouldShow: () async {
      if (settingsController.androidWarningDismissed) return false;
      final sdk = await provider();
      return sdk != null && sdk < _fullExperienceSdk;
    },
    builder: (controller) => _AndroidWarningStepView(
      onboardingController: controller,
      settingsController: settingsController,
      visit: controller.currentVisit,
    ),
  );
}

Future<int?> _defaultSdkVersion() async {
  if (!Platform.isAndroid) return null;
  final info = await DeviceInfoPlugin().androidInfo;
  return info.version.sdkInt;
}

class _AndroidWarningStepView extends StatelessWidget {
  final OnboardingController onboardingController;
  final SettingsController settingsController;

  final StepVisit visit;

  const _AndroidWarningStepView({
    required this.onboardingController,
    required this.settingsController,
    required this.visit,
  });

  Future<void> _continue() async {
    if (!onboardingController.beginStepAction(visit)) return;
    try {
      await settingsController.setAndroidWarningDismissed(true);
      await onboardingController.advance(visit: visit);
    } catch (error) {
      onboardingController.failStepAction(visit, error, retry: _continue);
    } finally {
      onboardingController.endStepAction(visit);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);

    return OnboardingScaffold(
      title: context.l10n.headsUp,
      semanticsLabel: context.l10n.androidCompatibilityWarning,
      body: [
        Text(
          context.l10n.yourAndroidVersionMayHaveReducedPerformance,
          style: theme.textTheme.p,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        Text(
          context.l10n.youCanKeepGoingSomeScreensMay,
          style: theme.textTheme.muted,
          textAlign: TextAlign.center,
        ),
      ],
      primaryAction: AccessibleButton(
        label: context.l10n.continueLabel,
        onTap: _continue,
        child: ShadButton(
          onPressed: _continue,
          child: Text(context.l10n.continueLabel),
        ),
      ),
    );
  }
}

@Preview(name: 'Android Warning Step', group: 'Onboarding')
Widget androidWarningStepPreview() {
  return ShadApp(
    home: Builder(
      builder: (context) {
        final theme = ShadTheme.of(context);
        return OnboardingScaffold(
          title: context.l10n.headsUp,
          semanticsLabel: context.l10n.androidCompatibilityWarning,
          body: [
            Text(
              context.l10n.yourAndroidVersionMayHaveReducedPerformance,
              style: theme.textTheme.p,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.youCanKeepGoingSomeScreensMay,
              style: theme.textTheme.muted,
              textAlign: TextAlign.center,
            ),
          ],
          primaryAction: ShadButton(
            onPressed: () {},
            child: Text(context.l10n.continueLabel),
          ),
        );
      },
    ),
  );
}
