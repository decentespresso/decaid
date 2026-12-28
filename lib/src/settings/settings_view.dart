import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/macos_updater.dart';
import 'package:reaprime/src/services/update_check_service.dart';
import 'package:reaprime/src/settings/app_language.dart';
import 'package:reaprime/src/settings/battery_charging_settings_page.dart';
import 'package:reaprime/src/settings/common.dart';
import 'package:reaprime/src/settings/device_management_page.dart';
import 'package:reaprime/src/settings/presence_settings_page.dart';
import 'package:reaprime/src/settings/security_page.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/app_update_dialog.dart';
import 'package:reaprime/src/settings/update_dialog.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:reaprime/src/widgets/remote_error_snack_bar.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'settings_controller.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({
    super.key,
    required this.controller,
    this.updateCheckService,
    this.macosUpdater,
    required this.presenceController,
    this.webUIStorage,
    this.githubCredentials,
    this.updateVersion,
  });

  static const routeName = '/settings';

  final SettingsController controller;
  final PresenceController presenceController;
  final UpdateCheckService? updateCheckService;
  final MacOSUpdater? macosUpdater;
  final WebUIStorage? webUIStorage;
  final GithubCredentialProvider? githubCredentials;
  final String? updateVersion;

  static Future<void> openUpdate(
    NavigatorState navigator,
    String version,
  ) async {
    List<Future<dynamic>> removed = const [];
    navigator.popUntil((route) {
      if (route.settings.name == LauncherView.routeName || route.isFirst) {
        return true;
      }
      if (route is TransitionRoute) removed = [...removed, route.completed];
      return false;
    });
    await Future.wait(removed);
    if (!navigator.mounted) return;
    unawaited(navigator.pushNamed(routeName, arguments: version));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final view = Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final isMobile = Platform.isAndroid || Platform.isIOS;
          final managedContentOnly =
              updateCheckService?.externallyManaged ?? BuildInfo.appStore;
          return SafeArea(
            child: ListView(
              children: [
                SettingsSectionHeader(l10n.general),
                SettingsTile(
                  icon: Icons.devices_outlined,
                  label: l10n.devices,
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () =>
                      Navigator.of(context)
                          .pushNamed(DeviceManagementPage.routeName),
                ),
                const SettingsDivider(),
                SettingsTile(
                  icon: Icons.palette_outlined,
                  label: l10n.appearance,
                  trailing: Text(_themeModeLabel(l10n, controller.themeMode)),
                  onTap: () => _showThemePicker(context),
                ),
                const SettingsDivider(),
                SettingsTile(
                  icon: Icons.language_outlined,
                  label: l10n.language,
                  trailing: Text(
                    controller.language.nativeName ?? l10n.systemDefault,
                  ),
                  onTap: () => _showLanguagePicker(context),
                ),
                const SettingsDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: ShadSwitch(
                    value: controller.showSkinExitInstructions,
                    onChanged: (value) async {
                      await controller.setShowSkinExitInstructions(value);
                    },
                    label: Text(l10n.skinNavigationGuide),
                    sublabel: Text(l10n.skinNavigationGuideDescription),
                  ),
                ),

                SettingsSectionHeader(l10n.updates),
                if (!Platform.isIOS && !managedContentOnly) ...[
                  SettingsTile(
                    icon: Icons.science_outlined,
                    label: l10n.updateChannel,
                    trailing: Text(
                      _updateChannelLabel(l10n, controller.updateChannel),
                    ),
                    onTap: () => _showUpdateChannelPicker(context),
                  ),
                  const SettingsDivider(),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: ShadSwitch(
                    value: controller.automaticUpdateCheck,
                    onChanged: (v) async {
                      await controller.setAutomaticUpdateCheck(v);
                      if (v) {
                        await updateCheckService?.enableAutomaticChecks();
                      } else {
                        await updateCheckService?.disableAutomaticChecks();
                      }
                      if (!managedContentOnly &&
                          macosUpdater?.isAvailable == true) {
                        try {
                          await macosUpdater?.setAutomaticChecks(v);
                        } catch (e, st) {
                          Logger('Settings View').warning(
                            'Sparkle automatic-check toggle failed',
                            e,
                            st,
                          );
                        }
                      }
                    },
                    label: Text(
                      managedContentOnly
                          ? l10n.automaticContentUpdates
                          : l10n.automaticUpdateChecks,
                    ),
                    sublabel: Text(
                      managedContentOnly
                          ? l10n.automaticContentUpdatesDescription
                          : l10n.automaticUpdateChecksDescription,
                    ),
                  ),
                ),
                if (!managedContentOnly) ...[
                  const SettingsDivider(),
                  ListTile(
                    leading: const Icon(LucideIcons.refreshCcwDot),
                    title: Text(l10n.checkForUpdates),
                    trailing: updateCheckService?.hasAvailableUpdate == true
                        ? Chip(
                            label: Text(
                              updateCheckService?.availableUpdate?.version ??
                                  '',
                              style: const TextStyle(fontSize: 12),
                            ),
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .primary,
                          )
                        : null,
                    onTap: () => _checkForUpdates(context),
                  ),
                ],

                SettingsSectionHeader(l10n.power),
                if (isMobile) ...[
                  SettingsTile(
                    icon: Icons.battery_charging_full_outlined,
                    label: l10n.batteryAndCharging,
                    trailing: Text(
                      _chargingModeLabel(l10n, controller.chargingMode),
                    ),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => BatteryChargingSettingsPage(
                            controller: controller,
                          ),
                        ),
                      );
                    },
                  ),
                  const SettingsDivider(),
                ],
                SettingsTile(
                  icon: Icons.schedule_outlined,
                  label: l10n.sleepAndWake,
                  trailing: Text(_presenceSubtitle(l10n)),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => PresenceSettingsPage(
                          controller: controller,
                          keepAwakeUntil: presenceController.keepAwakeUntil,
                        ),
                      ),
                    );
                  },
                ),
                const SettingsDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: ShadSwitch(
                    value: controller.keepAwake,
                    onChanged: (value) async {
                      await controller.setKeepAwake(value);
                    },
                    label: Text(l10n.keepScreenAwake),
                    sublabel: Text(l10n.keepScreenAwakeDescription),
                  ),
                ),

                SettingsSectionHeader(l10n.security),
                SettingsTile(
                  icon: Icons.shield_outlined,
                  label: l10n.security,
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SecurityPage(controller: controller),
                      ),
                    );
                  },
                ),

                SettingsSectionHeader(l10n.about),
                SettingsTile(
                  icon: Icons.info_outline,
                  label: l10n.about,
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => _showAboutSection(context),
                ),
              ],
            ),
          );
        },
      ),
    );
    final service = updateCheckService;
    final version = updateVersion;
    return service != null && version != null
        ? AppUpdatePrompt(service: service, version: version, child: view)
        : view;
  }

  static String _themeModeLabel(AppLocalizations l10n, ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return l10n.themeSystem;
      case ThemeMode.light:
        return l10n.themeLight;
      case ThemeMode.dark:
        return l10n.themeDark;
    }
  }

  static String _updateChannelLabel(
    AppLocalizations l10n,
    UpdateChannel channel,
  ) {
    switch (channel) {
      case UpdateChannel.stable:
        return l10n.stable;
      case UpdateChannel.beta:
        return l10n.beta;
    }
  }

  String _chargingModeLabel(AppLocalizations l10n, ChargingMode mode) {
    switch (mode) {
      case ChargingMode.disabled:
        return l10n.chargingAlways;
      case ChargingMode.longevity:
        return l10n.chargingLifespan;
      case ChargingMode.balanced:
        return l10n.chargingBalanced;
      case ChargingMode.highAvailability:
        return l10n.chargingAlwaysReady;
    }
  }

  String _presenceSubtitle(AppLocalizations l10n) {
    final enabled = controller.userPresenceEnabled;
    final timeout = controller.sleepTimeoutMinutes;
    if (!enabled) return l10n.disabled;
    if (timeout > 0) return l10n.sleepAfterMinutes(timeout);
    return l10n.noSleepTimeout;
  }

  void _showThemePicker(BuildContext context) {
    final l10n = context.l10n;
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(l10n.appearance),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(l10n.systemTheme),
                  trailing: controller.themeMode == ThemeMode.system
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    controller.updateThemeMode(ThemeMode.system);
                    Navigator.of(dialogContext).pop();
                  },
                ),
                ListTile(
                  title: Text(l10n.lightTheme),
                  trailing: controller.themeMode == ThemeMode.light
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    controller.updateThemeMode(ThemeMode.light);
                    Navigator.of(dialogContext).pop();
                  },
                ),
                ListTile(
                  title: Text(l10n.darkTheme),
                  trailing: controller.themeMode == ThemeMode.dark
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    controller.updateThemeMode(ThemeMode.dark);
                    Navigator.of(dialogContext).pop();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showLanguagePicker(BuildContext context) {
    final l10n = context.l10n;
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(l10n.language),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final language in AppLanguage.values)
                  ListTile(
                    title: Text(language.nativeName ?? l10n.systemDefault),
                    trailing: controller.language == language
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () {
                      controller.updateLanguage(language);
                      Navigator.of(dialogContext).pop();
                    },
                  ),
                const Divider(),
                SwitchListTile(
                  title: Text(l10n.flagWrongTranslations),
                  subtitle: Text(l10n.flagWrongTranslationsHelp),
                  value: controller.flagTranslations,
                  onChanged: (enabled) {
                    controller.setFlagTranslations(enabled);
                    Navigator.of(dialogContext).pop();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showUpdateChannelPicker(BuildContext context) {
    final l10n = context.l10n;
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(l10n.updateChannel),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(l10n.stable),
                  subtitle: Text(l10n.stableDescription),
                  trailing: controller.updateChannel == UpdateChannel.stable
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () =>
                      _selectUpdateChannel(dialogContext, UpdateChannel.stable),
                ),
                ListTile(
                  title: Text(l10n.beta),
                  subtitle: Text(l10n.betaDescription),
                  trailing: controller.updateChannel == UpdateChannel.beta
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () =>
                      _selectUpdateChannel(dialogContext, UpdateChannel.beta),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _selectUpdateChannel(
    BuildContext dialogContext,
    UpdateChannel channel,
  ) async {
    await controller.setUpdateChannel(channel);
    if (dialogContext.mounted) Navigator.of(dialogContext).pop();
    if (macosUpdater?.isAvailable == true) {
      try {
        await macosUpdater?.setChannel(channel);
      } catch (e, st) {
        Logger('Settings View').warning('Sparkle channel change failed', e, st);
      }
    } else {
      await updateCheckService?.requestCheck();
    }
  }

  void _showAboutSection(BuildContext context) {
    final l10n = context.l10n;
    showShadDialog(
      context: context,
      builder: (dialogContext) {
        return ShadDialog(
          title: Text(l10n.about),
          actions: [
            ShadButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.close),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InfoRow(l10n.version, BuildInfo.version),
              const SizedBox(height: 8),
              InfoRow(l10n.build, BuildInfo.buildNumber),
              const SizedBox(height: 8),
              InfoRow(l10n.commit, BuildInfo.commitShort),
              const SizedBox(height: 8),
              InfoRow(l10n.branch, BuildInfo.branch),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 8),
              Text(
                l10n.license,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                dialogContext.l10n.copyright20252026DecentEspresso,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 2),
              Text(
                l10n.licensedUnderGpl,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              ShadButton.outline(
                onPressed: () async {
                  await launchUrl(
                    Uri.parse('https://www.gnu.org/licenses/gpl-3.0.html'),
                  );
                },
                child: Text(l10n.viewGplLicense),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _checkForUpdates(BuildContext context) async {
    if (!context.mounted) return;
    final l10n = context.l10n;
    ScaffoldMessenger.of(context).clearSnackBars();
    final updater = macosUpdater;
    if (updater != null && updater.isSupported) {
      if (updater.isAvailable) {
        try {
          await updater.checkForUpdates();
        } catch (e, st) {
          Logger('Settings View').warning('Sparkle manual check failed', e, st);
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            remoteErrorSnackBar(
              e,
              action: 'check for app updates',
              onRetry: () => _checkForUpdates(context),
            ),
          );
        }
        return;
      }
      if (!context.mounted) return;
      showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.autoUpdateUnavailable),
          content: Text(l10n.autoUpdateUnavailableDescription),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.later),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                await launchUrl(
                  Uri.parse(
                    'https://github.com/decentespresso/decaid/releases',
                  ),
                );
              },
              child: Text(l10n.openReleasesButton),
            ),
          ],
        ),
      );
      return;
    }
    final log = Logger('Settings View');
    try {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.checkingForUpdates)));

      final service = updateCheckService;
      await service?.checkForUpdate();

      if (!context.mounted) return;

      if (service != null && service.availableUpdate != null) {
        await showAppUpdateDialog(context, service);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.onLatestVersion)));
      }

      if (!context.mounted) return;
      await _downloadRemoteSkins(context);
    } catch (e, stackTrace) {
      log.severe('Error checking for updates', e, stackTrace);
      if (!context.mounted) return;
      final rateLimited = e is UpdateCheckException && e.rateLimited;
      final resetAt = e is UpdateCheckException ? e.resetAt?.toLocal() : null;
      final rateLimitMessage = resetAt == null
          ? l10n.rateLimitedTryLater
          : l10n.rateLimitedResumesAt(
              TimeOfDay.fromDateTime(resetAt).format(context),
            );
      ScaffoldMessenger.of(context).showSnackBar(
        rateLimited
            ? SnackBar(
                content: Text(rateLimitMessage),
                duration: const Duration(seconds: 10),
                action: SnackBarAction(
                  label: l10n.openReleases,
                  onPressed: () => launchUrl(
                    Uri.parse(updateCheckService!.getReleasesUrl()),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              )
            : remoteErrorSnackBar(
                e,
                action: 'check for app updates',
                onRetry: () => _checkForUpdates(context),
              ),
      );
    }
  }

  Future<void> _downloadRemoteSkins(BuildContext context) async {
    if (!context.mounted) return;
    try {
      await webUIStorage?.downloadRemoteSkins();
    } catch (e, st) {
      Logger('Settings View').warning('Remote skin download failed', e, st);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        remoteErrorSnackBar(
          e,
          action: 'download the skins',
          onRetry: () => _downloadRemoteSkins(context),
        ),
      );
    }
  }
}

Future<void> showAndroidUpdateDialog(
  BuildContext context, {
  required UpdateInfo updateInfo,
  required AndroidUpdater updater,
}) async {
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AndroidQuickUpdateDialog(
        updateInfo: updateInfo,
        onDownload: (info, onProgress) =>
            updater.downloadUpdate(info, onProgress: onProgress),
        onInstall: updater.installUpdate,
      ),
    );
  } finally {
    updater.dispose();
  }
}
