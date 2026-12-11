import 'package:flutter/material.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/scan_state_guardian.dart';
import 'package:reaprime/src/device_discovery_feature/scan_flow_view.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../onboarding_controller.dart';

OnboardingStep createScanStep({
  required ConnectionManager connectionManager,
  required DeviceController deviceController,
  required SettingsController settingsController,
  required ScanStateGuardian scanStateGuardian,
  bool directConnect = false,
  VoidCallback? onSkipToDashboard,
}) {
  return OnboardingStep(
    id: 'scan',
    shouldShow: () async => true,
    builder: (controller) => ScanStepView(
      onboardingController: controller,
      connectionManager: connectionManager,
      deviceController: deviceController,
      settingsController: settingsController,
      scanStateGuardian: scanStateGuardian,
      directConnect: directConnect,
      onSkipToDashboard: onSkipToDashboard,
    ),
  );
}

@visibleForTesting
class ScanStepView extends StatelessWidget {
  final OnboardingController onboardingController;
  final ConnectionManager connectionManager;
  final DeviceController deviceController;
  final SettingsController settingsController;
  final ScanStateGuardian scanStateGuardian;
  final bool directConnect;
  final VoidCallback? onSkipToDashboard;

  @visibleForTesting
  static const scanTooLongThreshold = ScanFlowView.scanTooLongThreshold;

  static const skipExitLabel = 'Skip device setup';

  static const skipExitHelp =
      'You can connect your machine later from the dashboard.';

  const ScanStepView({
    super.key,
    required this.onboardingController,
    required this.connectionManager,
    required this.deviceController,
    required this.settingsController,
    required this.scanStateGuardian,
    this.directConnect = false,
    this.onSkipToDashboard,
  });

  @override
  Widget build(BuildContext context) {
    final visit = onboardingController.currentVisit;
    return ScanFlowView(
      connectionManager: connectionManager,
      deviceController: deviceController,
      settingsController: settingsController,
      scanStateGuardian: scanStateGuardian,
      directConnect: directConnect,
      ownsSystemBack: !onboardingController.canGoBack,
      onConnected: () => onboardingController.advance(visit: visit),
      onExit: () => onboardingController.skipCurrent(
        visit: visit,
        onAccepted: onSkipToDashboard,
      ),
      exitLabel: skipExitLabel,
      exitHelp: skipExitHelp,
    );
  }
}
