import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/plugins/plugin_manager.dart';
import 'package:reaprime/src/settings/common.dart';
import 'package:reaprime/src/settings/feature_flags.dart';
import 'package:reaprime/src/settings/firmware_release_check_section.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_service.dart';
import 'package:reaprime/src/debug_feature/debug_item_list_view.dart';
import 'package:reaprime/src/services/foreground_service.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/settings/github_token_section.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'dart:io';

import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/gateway_mode_info_dialog.dart';
import 'package:reaprime/src/skin_feature/simulated_webview_device.dart';

class AdvancedPage extends StatelessWidget {
  const AdvancedPage({
    super.key,
    required this.controller,
    this.pluginManager,
    this.credentials,
    this.firmwareReleaseCheck,
    this.requestBatteryOptimizationExemption =
        ForegroundTaskService.requestBatteryOptimizationExemption,
  });

  static const routeName = '/advanced';

  final SettingsController controller;
  final PluginManager? pluginManager;
  final GithubCredentialProvider? credentials;
  final FirmwareReleaseCheckRequest? firmwareReleaseCheck;
  final Future<void> Function() requestBatteryOptimizationExemption;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.advanced)),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return ListView(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Expanded(child: Text(context.l10n.logLevel)),
                    DropdownButton<String>(
                      value: controller.logLevel,
                      onChanged: controller.updateLogLevel,
                      items: [
                        DropdownMenuItem(
                          value: 'WARNING',
                          child: Text(context.l10n.warning),
                        ),
                        DropdownMenuItem(
                          value: 'INFO',
                          child: Text(context.l10n.info),
                        ),
                        DropdownMenuItem(
                          value: 'FINE',
                          child: Text(context.l10n.fine),
                        ),
                        DropdownMenuItem(
                          value: 'FINEST',
                          child: Text(context.l10n.finest),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (pluginManager case final manager?)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: StatefulBuilder(
                    builder: (context, setState) => ShadSwitch(
                      value: manager.dispatchMetricsEnabled,
                      onChanged: (enabled) => setState(() {
                        manager.dispatchMetricsEnabled = enabled;
                      }),
                      label: Text(context.l10n.pluginDispatchTiming),
                      sublabel: Text(
                        context.l10n.sharesTimingStatisticsViaTheLocalApi,
                      ),
                    ),
                  ),
                ),
              const SettingsDivider(),
              SettingsTile(
                icon: Icons.settings_remote_outlined,
                label: context.l10n.gatewayMode,
                trailing: Text(
                  context.l10n.message(
                    _gatewayModeLabel(controller.gatewayMode),
                  ),
                ),
                onTap: () => _showGatewayModePicker(context),
              ),
              const SettingsDivider(),

              if (defaultTargetPlatform == TargetPlatform.android) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: context.l10n.skinCompositionDiagnostic,
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<bool>(
                        value: controller.isFeatureFlagEnabled(
                          FeatureFlag.androidTextureLayerComposition,
                        ),
                        isExpanded: true,
                        isDense: true,
                        items: [
                          DropdownMenuItem(
                            value: false,
                            child: Text(context.l10n.hcDefault),
                          ),
                          DropdownMenuItem(
                            value: true,
                            child: Text(context.l10n.tlhcHcFallback),
                          ),
                        ],
                        onChanged: (value) async {
                          if (value == null) return;
                          try {
                            await controller.setFeatureFlag(
                              FeatureFlag.androidTextureLayerComposition,
                              value,
                            );
                          } catch (_) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    context
                                        .l10n
                                        .compositionSettingCouldNotBeSaved,
                                  ),
                                ),
                              );
                            }
                          }
                        },
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: ShadSwitch(
                    value: controller.keepServiceRunning,
                    onChanged: (v) async {
                      try {
                        await controller.setKeepServiceRunning(v);
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                context.l10n.failedToSaveSettings(error),
                              ),
                            ),
                          );
                        }
                        return;
                      }
                      if (!v) return;
                      var prompt = false;
                      try {
                        prompt = await controller
                            .claimKeepServiceRunningBatteryExemptionPrompt();
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                context.l10n.failedToSaveSettings(error),
                              ),
                            ),
                          );
                        }
                        prompt = true;
                      }
                      if (prompt) await requestBatteryOptimizationExemption();
                    },
                    label: Text(context.l10n.keepServiceRunning),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    context.l10n.keepServiceRunningDescription,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SettingsDivider(),
              ],

              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  context.l10n.experimentalFeatures,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: ShadSwitch(
                  value: controller.isFeatureFlagEnabled(
                    FeatureFlag.stepExitArbiter,
                  ),
                  onChanged: (v) async {
                    await controller.setFeatureFlag(
                      FeatureFlag.stepExitArbiter,
                      v,
                    );
                  },
                  label: Text(context.l10n.smartStepAdvance),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  context.l10n.whenAProfileStepHasBothA,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SettingsDivider(),
              if (Platform.isIOS || Platform.isMacOS || Platform.isWindows) ...{
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: ShadSwitch(
                    value: controller.isFeatureFlagEnabled(
                      .largeBleMtuNonAndroid,
                    ),
                    onChanged: (v) async {
                      await controller.setFeatureFlag(
                        FeatureFlag.largeBleMtuNonAndroid,
                        v,
                      );
                    },
                    label: Text(context.l10n.useMtuValueOf517),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    context.l10n.willTryToNegotiateALargerMtu,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SettingsDivider(),
              },

              if (firmwareReleaseCheck case final check?) ...[
                const SettingsDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Text(
                    context.l10n.firmware2,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                FirmwareReleaseCheckSection(check: check),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  context.l10n.simulatedDevices,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              for (final type in SimulatedDevicesTypes.values)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: ShadSwitch(
                    value: controller.simulatedDevices.contains(type),
                    onChanged: (v) async {
                      final current = Set<SimulatedDevicesTypes>.from(
                        controller.simulatedDevices,
                      );
                      if (v) {
                        current.add(type);
                      } else {
                        current.remove(type);
                      }
                      await controller.setSimulatedDevices(current);
                    },
                    label: Text(
                      context.l10n.message(
                        type.name[0].toUpperCase() + type.name.substring(1),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: ShadSwitch(
                  value: controller.mockDe1GhcPresent,
                  onChanged: controller.setMockDe1GhcPresent,
                  label: Text(context.l10n.mockDe1GhcOn),
                ),
              ),
              if (Platform.isMacOS ||
                  Platform.isWindows ||
                  Platform.isLinux) ...[
                const SettingsDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: ShadSwitch(
                    value: controller.enableSimulatedWebViews,
                    onChanged: (v) async {
                      await controller.setEnableSimulatedWebViews(v);
                      if (!v) {
                        await setSimulatedWebViewDevice(null);
                      }
                    },
                    label: Text(context.l10n.simulatedWebviews),
                  ),
                ),
                if (controller.enableSimulatedWebViews)
                  ValueListenableBuilder<SimulatedWebViewDevice?>(
                    valueListenable: simulatedWebViewDevice,
                    builder: (context, selected, _) {
                      return SettingsTile(
                        icon: Icons.devices_outlined,
                        label: context.l10n.simulatedDevice,
                        trailing: Text(
                          selected?.name ?? context.l10n.nativeWebview,
                        ),
                        onTap: () =>
                            _showSimulatedWebViewPicker(context, selected),
                      );
                    },
                  ),
              ],
              const SettingsDivider(),

              ListTile(
                leading: const Icon(LucideIcons.bug),
                title: Text(context.l10n.debugView),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () =>
                    Navigator.pushNamed(context, DebugItemListView.routeName),
              ),
              const SettingsDivider(),

              if (!BuildInfo.appStore)
                ListTile(
                  leading: Icon(
                    LucideIcons.logOut,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: Text(
                    context.l10n.exitDecaid,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  onTap: () async {
                    if (Platform.isWindows ||
                        Platform.isMacOS ||
                        Platform.isLinux) {
                      await ServicesBinding.instance.exitApplication(
                        AppExitType.cancelable,
                      );
                      return;
                    }
                    if (Platform.isAndroid) {
                      await ForegroundTaskService.stop();
                    }
                    exit(0);
                  },
                ),
              const SettingsDivider(),
              ListTile(
                key: const Key('advanced-reset-onboarding'),
                leading: const Icon(Icons.restart_alt),
                title: Text(context.l10n.resetOnboarding),
                subtitle: Text(context.l10n.runTheSetupScreensAgainOnThe),
                onTap: () => _confirmOnboardingReset(context),
              ),
              if (credentials != null) ...[
                const SettingsDivider(),
                GithubTokenSection(credentials: credentials!),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmOnboardingReset(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.resetOnboarding2),
        content: Text(dialogContext.l10n.setupScreensWillRunOnTheNext),
        actions: [
          TextButton(
            key: const Key('advanced-reset-onboarding-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.cancel),
          ),
          TextButton(
            key: const Key('advanced-reset-onboarding-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.resetOnboarding),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await controller.requestOnboardingReplay();
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.couldNotSaveTheOnboardingResetTry)),
      );
      return;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.setupScreensWillRunOnTheNext2)),
    );
  }

  void _showSimulatedWebViewPicker(
    BuildContext context,
    SimulatedWebViewDevice? selected,
  ) {
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(dialogContext.l10n.simulatedDevice),
          description: Text(
            dialogContext.l10n.resizeTheWindowAndSpoofViewportTouch,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(dialogContext.l10n.nativeWebview),
                  subtitle: Text(
                    dialogContext.l10n.useThisMachinesRealWebviewNoSpoofing,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  trailing: selected == null ? const Icon(Icons.check) : null,
                  onTap: () {
                    setSimulatedWebViewDevice(null);
                    Navigator.of(dialogContext).pop();
                  },
                ),
                ...simulatedWebViewDevices.map((device) {
                  return ListTile(
                    title: Text(device.name),
                    subtitle: Text(
                      '${device.viewportSize.width.toInt()}'
                      '×${device.viewportSize.height.toInt()} @ '
                      '${device.devicePixelRatio.toStringAsFixed(2)}x',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    trailing: selected?.id == device.id
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () {
                      setSimulatedWebViewDevice(device);
                      Navigator.of(dialogContext).pop();
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _gatewayModeLabel(GatewayMode mode) {
    switch (mode) {
      case GatewayMode.full:
        return 'Full';
      case GatewayMode.tracking:
        return 'Tracking';
      case GatewayMode.disabled:
        return 'Disabled';
    }
  }

  void _showGatewayModePicker(BuildContext context) {
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(dialogContext.l10n.gatewayMode),
          description: Text(
            dialogContext.l10n.controlHowExternalSkinsInteractWithThe,
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                showGatewayModeInfoDialog(context);
              },
              icon: const Icon(Icons.info_outline, size: 16),
              label: Text(dialogContext.l10n.learnMore),
            ),
          ],
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...const [
                  GatewayMode.tracking,
                  GatewayMode.full,
                  GatewayMode.disabled,
                ].map((mode) {
                  String subtitle;
                  switch (mode) {
                    case GatewayMode.tracking:
                      subtitle = dialogContext
                          .l10n
                          .externalSkinsControlTheMachineThisApp;
                    case GatewayMode.full:
                      subtitle = dialogContext
                          .l10n
                          .externalSkinsFullyControlTheMachineIncluding;
                    case GatewayMode.disabled:
                      subtitle = dialogContext
                          .l10n
                          .thisAppControlsTheMachineDirectlyExternal;
                  }
                  return ListTile(
                    title: Text(
                      mode.name[0].toUpperCase() + mode.name.substring(1),
                    ),
                    subtitle: Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    trailing: controller.gatewayMode == mode
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () {
                      controller.updateGatewayMode(mode);
                      Navigator.of(dialogContext).pop();
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }
}
