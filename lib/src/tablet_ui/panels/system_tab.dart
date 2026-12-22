import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;
import 'package:reaprime/src/launcher/launcher_view.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/settings/data_management_page.dart';
import 'package:reaprime/src/settings/plugins_settings_view.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/settings/settings_view.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_widgets.dart';

class SystemTab extends StatelessWidget {
  final SettingsController settings;
  final PluginLoaderService? plugins;
  final Future<void> Function(String route) onOpenRoute;

  const SystemTab({
    super.key,
    required this.settings,
    required this.plugins,
    required this.onOpenRoute,
  });

  @override
  Widget build(BuildContext context) {
    return SettingsTabBody(
      title: 'System',
      children: [
        DialSettingRow(
          title: 'Bare-Metal Lean Mode',
          subtitle:
              'Skip the skin web server, API docs and unselected plugins on boot. '
              'Changes take effect on next app restart.',
          trailing: DialSwitch(
            key: const Key('system-lean-mode'),
            value: settings.leanModeEnabled,
            onChanged: settings.setLeanModeEnabled,
          ),
        ),
        if (settings.leanModeEnabled && plugins != null)
          LeanModePlugins(
            settings: settings,
            plugins: plugins!,
            onOpenRoute: onOpenRoute,
          ),
        DialSettingRow(
          title: 'Native tablet UI',
          subtitle: 'Start on Dial instead of the launcher',
          trailing: DialSwitch(
            key: const Key('system-native-ui'),
            value: settings.tabletNativeUiEnabled,
            onChanged: settings.setTabletNativeUiEnabled,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            DialPillButton(
              key: const Key('system-open-launcher'),
              label: 'Open Legacy Launcher',
              icon: LucideIcons.monitor,
              onPressed: () => onOpenRoute(LauncherView.routeName),
            ),
            DialPillButton(
              key: const Key('system-all-settings'),
              label: 'All settings',
              icon: LucideIcons.settings,
              onPressed: () => onOpenRoute(SettingsView.routeName),
            ),
            DialPillButton(
              key: const Key('system-data'),
              label: 'Data management',
              icon: LucideIcons.history,
              onPressed: () => onOpenRoute(DataManagementPage.routeName),
            ),
          ],
        ),
      ],
    );
  }
}

enum LeanModePlugin {
  visualizer('visualizer.reaplugin', 'Visualizer upload'),
  shotUpload('shot-upload.reaplugin', 'Decent shot upload'),
  autoFlowCalibration('auto-flow-cal.reaplugin', 'Auto flow calibration');

  final String id;
  final String label;
  const LeanModePlugin(this.id, this.label);
}

class LeanModePlugins extends StatefulWidget {
  final SettingsController settings;
  final PluginLoaderService plugins;
  final Future<void> Function(String route) onOpenRoute;

  const LeanModePlugins({
    super.key,
    required this.settings,
    required this.plugins,
    required this.onOpenRoute,
  });

  @override
  State<LeanModePlugins> createState() => _LeanModePluginsState();
}

class _LeanModePluginsState extends State<LeanModePlugins> {
  static final Logger _log = Logger('LeanModePlugins');

  final Set<LeanModePlugin> _missingSecrets = {};
  final Set<LeanModePlugin> _changing = {};

  @override
  void initState() {
    super.initState();
    _checkSecrets();
  }

  Future<void> _checkSecrets() async {
    final missing = <LeanModePlugin>{};
    for (final plugin in LeanModePlugin.values) {
      if (!_isInstalled(plugin)) continue;
      try {
        final values = await widget.plugins.pluginSettings(plugin.id);
        if (values.values.any(_isUnsetSecret)) missing.add(plugin);
      } catch (error, stackTrace) {
        _log.warning('Could not read ${plugin.id} settings', error, stackTrace);
      }
    }
    if (!mounted) return;
    setState(() {
      _missingSecrets
        ..clear()
        ..addAll(missing);
    });
  }

  static bool _isUnsetSecret(Object? value) =>
      value is Map && value['isSet'] == false;

  bool _isInstalled(LeanModePlugin plugin) =>
      widget.plugins.getPluginManifest(plugin.id) != null;

  bool _isSelected(LeanModePlugin plugin) =>
      widget.settings.leanModePluginIds.contains(plugin.id);

  Future<void> _select(LeanModePlugin plugin, bool selected) async {
    if (!_changing.add(plugin)) return;
    setState(() {});
    final ids = {...widget.settings.leanModePluginIds};
    selected ? ids.add(plugin.id) : ids.remove(plugin.id);
    try {
      await widget.settings.setLeanModePluginIds(ids);
      await widget.plugins.applySelection(plugin.id, selected: selected);
    } catch (error, stackTrace) {
      _log.warning('Could not switch ${plugin.id}', error, stackTrace);
    }
    _changing.remove(plugin);
    if (mounted) setState(() {});
  }

  Future<void> _setUp() async {
    try {
      await widget.plugins.initializeSelected(
        widget.settings.leanModePluginIds,
      );
    } catch (error, stackTrace) {
      _log.warning('Selected plugins did not start', error, stackTrace);
      return;
    }
    await widget.onOpenRoute(PluginsSettingsView.routeName);
    if (mounted) await _checkSecrets();
  }

  String _status(LeanModePlugin plugin) {
    if (!_isInstalled(plugin)) return 'Not installed';
    if (_changing.contains(plugin)) return 'One moment';
    if (_missingSecrets.contains(plugin)) return 'Needs sign-in';
    if (!_isSelected(plugin)) return 'Ready';
    return widget.plugins.isPluginLoaded(plugin.id) ? 'Running' : 'Not running';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('lean-plugins'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 14, bottom: 2),
          child: DialCaption('Still run in the background'),
        ),
        for (final plugin in LeanModePlugin.values) _buildRow(plugin),
      ],
    );
  }

  Widget _buildRow(LeanModePlugin plugin) {
    final installed = _isInstalled(plugin);
    return DialSettingRow(
      key: Key('lean-plugin-${plugin.name}'),
      title: plugin.label,
      subtitle: _status(plugin),
      trailing: installed
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                DialPillButton(
                  key: Key('lean-plugin-${plugin.name}-setup'),
                  label: 'Set up',
                  fontSize: 15,
                  onPressed: _setUp,
                ),
                const SizedBox(width: 10),
                DialSwitch(
                  key: Key('lean-plugin-${plugin.name}-switch'),
                  value: _isSelected(plugin),
                  onChanged: (selected) => _select(plugin, selected),
                ),
              ],
            )
          : const SizedBox.shrink(),
    );
  }
}
