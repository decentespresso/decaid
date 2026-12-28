import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/models/scan_report.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class ScanResultsSummary extends StatelessWidget {
  final ScanReport report;
  final VoidCallback onScanAgain;
  final VoidCallback onTroubleshoot;
  final VoidCallback onExportLogs;
  final VoidCallback onContinueToDashboard;
  final VoidCallback onTryDemoMode;
  final String exitLabel;

  const ScanResultsSummary({
    super.key,
    required this.report,
    required this.onScanAgain,
    required this.onTroubleshoot,
    required this.onExportLogs,
    required this.onContinueToDashboard,
    required this.onTryDemoMode,
    this.exitLabel = 'Continue to Dashboard',
  });

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final (icon, heading, message) = _deriveContent();

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 600),
      child: ShadCard(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: 24,
            children: [
              ExcludeSemantics(
                child: Icon(
                  icon,
                  size: 64,
                  color: theme.colorScheme.primary.withValues(alpha: 0.7),
                ),
              ),
              Column(
                spacing: 8,
                children: [
                  Text(
                    heading,
                    style: theme.textTheme.h3,
                    textAlign: TextAlign.center,
                  ),
                  Text(
                    message,
                    style: theme.textTheme.muted,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
              Column(
                spacing: 12,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AccessibleButton(
                    label: context.l10n.scanAgain,
                    onTap: onScanAgain,
                    child: ShadButton(
                      onPressed: onScanAgain,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          Icon(LucideIcons.refreshCw, size: 16),
                          Text(context.l10n.scanAgain),
                        ],
                      ),
                    ),
                  ),
                  AccessibleButton(
                    label: context.l10n.tryDemoMode,
                    onTap: onTryDemoMode,
                    child: ShadButton.outline(
                      onPressed: onTryDemoMode,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          Icon(LucideIcons.gamepad2, size: 16),
                          Text(context.l10n.tryDemoMode),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    spacing: 12,
                    children: [
                      Expanded(
                        child: AccessibleButton(
                          label: context.l10n.troubleshoot,
                          onTap: onTroubleshoot,
                          child: ShadButton.outline(
                            onPressed: onTroubleshoot,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                Icon(LucideIcons.wrench, size: 16),
                                Text(context.l10n.troubleshoot),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: AccessibleButton(
                          label: context.l10n.exportLogs2,
                          onTap: onExportLogs,
                          child: ShadButton.outline(
                            onPressed: onExportLogs,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                Icon(LucideIcons.fileText, size: 16),
                                Text(context.l10n.exportLogs2),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  AccessibleButton(
                    label: context.l10n.message(exitLabel),
                    onTap: onContinueToDashboard,
                    child: ShadButton.outline(
                      onPressed: onContinueToDashboard,
                      child: Text(context.l10n.message(exitLabel)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  (IconData, String, String) _deriveContent() {
    if (report.totalBleDevicesSeen == 0) {
      return (
        LucideIcons.bluetoothOff,
        'No Bluetooth Devices Found',
        'No Bluetooth devices were detected at all',
      );
    }

    final failedDevice = report.matchedDevices
        .where(
          (d) =>
              d.connectionAttempted &&
              d.connectionResult != null &&
              !d.connectionResult!.success &&
              d.connectionResult!.error != null,
        )
        .firstOrNull;

    if (failedDevice != null) {
      return (
        LucideIcons.unplug,
        'Connection Failed',
        'Found ${failedDevice.deviceName} but connection failed: ${failedDevice.connectionResult!.error}',
      );
    }

    if (report.preferredMachineId != null &&
        !report.matchedDevices.any(
          (d) => d.deviceId == report.preferredMachineId,
        )) {
      return (
        LucideIcons.searchX,
        'Preferred Machine Not Found',
        "Your preferred machine wasn't found during the scan",
      );
    }

    return (
      LucideIcons.searchX,
      'No Decent Machines Found',
      '${report.totalBleDevicesSeen} BLE devices found, but none matched a Decent machine',
    );
  }
}
