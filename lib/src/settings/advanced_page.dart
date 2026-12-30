import 'dart:async';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reaprime/build_info.dart';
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
  });

  static const routeName = '/advanced';

  final SettingsController controller;
  final PluginManager? pluginManager;
  final GithubCredentialProvider? credentials;
  final FirmwareReleaseCheckRequest? firmwareReleaseCheck;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Advanced')),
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
                    const Expanded(child: Text('Log Level')),
                    DropdownButton<String>(
                      value: controller.logLevel,
                      onChanged: controller.updateLogLevel,
                      items: const [
                        DropdownMenuItem(
                          value: 'WARNING',
                          child: Text('Warning'),
                        ),
                        DropdownMenuItem(value: 'INFO', child: Text('Info')),
                        DropdownMenuItem(value: 'FINE', child: Text('Fine')),
                        DropdownMenuItem(
                          value: 'FINEST',
                          child: Text('Finest'),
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
                      label: const Text('Plugin dispatch timing'),
                      sublabel: const Text(
                        'Shares timing statistics via the local API until disabled or restarted.',
                      ),
                    ),
                  ),
                ),
              const SettingsDivider(),
              SettingsTile(
                icon: Icons.settings_remote_outlined,
                label: 'Gateway Mode',
                trailing: Text(_gatewayModeLabel(controller.gatewayMode)),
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
                    decoration: const InputDecoration(
                      labelText: 'Skin composition (diagnostic)',
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<bool>(
                        value: controller.isFeatureFlagEnabled(
                          FeatureFlag.androidTextureLayerComposition,
                        ),
                        isExpanded: true,
                        isDense: true,
                        items: const [
                          DropdownMenuItem(
                            value: false,
                            child: Text('HC (default)'),
                          ),
                          DropdownMenuItem(
                            value: true,
                            child: Text('TLHC (HC fallback)'),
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
                                const SnackBar(
                                  content: Text(
                                    'Composition setting could not be saved.',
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
                const SettingsDivider(),
              ],

              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  'Experimental Features',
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
                  label: const Text('Smart Step Advance'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'When a profile step has both a weight and firmware exit condition, '
                  'defer the weight-based advance to avoid racing the DE1 and skipping '
                  'a step. Disable if you experience unexpected step behavior.',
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
                    label: const Text('Use MTU value of 517'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Will try to negotiate a larger MTU value '
                    'for Bluetooth connections. ',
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
                    'Firmware',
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
                  'Simulated Devices',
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
                      type.name[0].toUpperCase() + type.name.substring(1),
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
                  label: const Text('Mock DE1: GHC on'),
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
                    label: const Text('Simulated WebViews'),
                  ),
                ),
                if (controller.enableSimulatedWebViews)
                  ValueListenableBuilder<SimulatedWebViewDevice?>(
                    valueListenable: simulatedWebViewDevice,
                    builder: (context, selected, _) {
                      return SettingsTile(
                        icon: Icons.devices_outlined,
                        label: 'Simulated Device',
                        trailing: Text(selected?.name ?? 'Native WebView'),
                        onTap: () =>
                            _showSimulatedWebViewPicker(context, selected),
                      );
                    },
                  ),
              ],
              const SettingsDivider(),

              ListTile(
                leading: const Icon(LucideIcons.bug),
                title: const Text('Debug view'),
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
                    'Exit Decaid',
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
                    try {
                      await WidgetsBinding.instance
                          .handleRequestAppExit()
                          .timeout(const Duration(seconds: 8));
                    } on TimeoutException {
                      debugPrint('App shutdown timed out, exiting anyway');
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
                title: const Text('Reset onboarding'),
                subtitle: const Text(
                  'Run the setup screens again on the next cold launch. Your '
                  'account, consent, plugins, devices, skins and data are kept.',
                ),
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
        title: const Text('Reset onboarding?'),
        content: const Text(
          'Setup screens will run on the next cold launch of Decaid. Your '
          'account, consent choices, plugins, devices, skins, profiles and data '
          'are kept, and this session keeps running until you close the app.',
        ),
        actions: [
          TextButton(
            key: const Key('advanced-reset-onboarding-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('advanced-reset-onboarding-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Reset onboarding'),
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
        const SnackBar(
          content: Text('Could not save the onboarding reset. Try again.'),
        ),
      );
      return;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Setup screens will run on the next cold launch.'),
      ),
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
          title: const Text('Simulated Device'),
          description: const Text(
            'Resize the window and spoof viewport/touch APIs to preview skins '
            'as they appear on Decent tablets.',
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: const Text('Native WebView'),
                  subtitle: Text(
                    'Use this machine\'s real WebView, no spoofing.',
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
          title: const Text('Gateway Mode'),
          description: const Text(
            'Control how external skins interact with the machine',
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                showGatewayModeInfoDialog(context);
              },
              icon: const Icon(Icons.info_outline, size: 16),
              label: const Text('Learn more'),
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
                      subtitle =
                          'External skins control the machine. This app adds '
                          'weight tracking and stops the shot at your target. '
                          '(Used by most skins.)';
                    case GatewayMode.full:
                      subtitle =
                          'External skins fully control the machine, including '
                          'stopping the shot. This app only displays status.';
                    case GatewayMode.disabled:
                      subtitle =
                          'This app controls the machine directly. External '
                          'skins can\'t. (Legacy.)';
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
